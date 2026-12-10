/**
 * Phase 27 (migration 230): read a pasted class schedule into course rows Stack can check before
 * they are saved as expected courses.
 *
 * Two shapes are read:
 *
 *  1. MySlice's class schedule list view (PeopleSoft Campus Solutions). A course heading line
 *     "IST 445 - Managing IT Projects", optionally a status line ("Enrolled 3.00 Graded"), then one
 *     line per section under a "Class Nbr  Section  Component  Days & Times  Room  Instructor
 *     Start/End Date" header: "12345  M001  Lecture  MoWe 9:30AM - 10:50AM  Hinds Hall 117  Jane Doe
 *     01/12/2027 - 04/27/2027". Columns may be separated by tabs or runs of spaces.
 *  2. One course a line: "IST 445 M001 Managing IT Projects", or "IST.445.M001 Managing IT Projects".
 *
 * Nothing here is trusted: every row is shown to Stack, editable, before provision_course is
 * called, and the database checks the shape again. The layout of (1) is PeopleSoft's documented
 * list view; it has not been checked against a paste of Stack's own schedule, so any line the parser
 * cannot read is returned in `unread` rather than dropped silently.
 */

export type CourseKind = 'lecture' | 'recitation' | 'lab' | 'seminar' | 'internship';

export interface ParsedCourse {
  subject: string;
  number: string;
  section: string;
  title: string;
  kind: CourseKind;
  credits: number | null;
  /** "MoWe 9:30AM - 10:50AM, Hinds Hall 117", at most 200 characters. */
  schedule: string | null;
  location: string | null;
}

export interface ParsedSchedule {
  courses: ParsedCourse[];
  /** The earliest section start and latest section end seen, as YYYY-MM-DD, for the term's dates. */
  firstDay: string | null;
  lastDay: string | null;
  /** Non-empty lines that looked like course data but could not be read. */
  unread: string[];
}

const HEADING = /^([A-Z]{2,4})\s+(\d{3}[A-Z]?)\s+-\s+(.+)$/;
const SIMPLE = /^([A-Z]{2,4})[\s.]+(\d{3}[A-Z]?)[\s.]+([A-Z]\d{2,5}|\d{3})(?:[\s.]+(.+))?$/i;
const COMPONENTS: Record<string, CourseKind> = {
  lecture: 'lecture',
  recitation: 'recitation',
  discussion: 'recitation',
  laboratory: 'lab',
  lab: 'lab',
  seminar: 'seminar',
  studio: 'lecture',
  internship: 'internship',
  'independent study': 'internship',
  'field work': 'internship',
};
const SECTION_LINE = new RegExp(
  '^(\\d{4,6})\\s+([A-Z0-9]{1,6})\\s+(' + Object.keys(COMPONENTS).map((c) => c.replace(' ', '\\s+')).join('|') + ')\\b\\s*(.*)$',
  'i',
);
const DAYS_TIMES = /^((?:Mo|Tu|We|Th|Fr|Sa|Su)+\s+\d{1,2}:\d{2}\s*[AP]M\s*-\s*\d{1,2}:\d{2}\s*[AP]M|TBA)\s*(.*)$/i;
const DATE_RANGE = /(\d{2})\/(\d{2})\/(\d{4})\s*-\s*(\d{2})\/(\d{2})\/(\d{4})\s*$/;
const UNITS = /\b(?:Enrolled|Waiting|Dropped)\b\s+(\d{1,2}\.\d{2})\b/i;
const HEADER_LINE = /^(class\s+nbr|status\s+units|section\s+component)/i;

function clean(line: string): string {
  return line.replace(/\t+/g, '  ').replace(/ /g, ' ').trim();
}

function isoDate(mm: string, dd: string, yyyy: string): string {
  return `${yyyy}-${mm}-${dd}`;
}

function clip(text: string, max: number): string {
  return text.length <= max ? text : text.slice(0, max);
}

/**
 * The rest of a section line after its component: "MoWe 9:30AM - 10:50AM  Hinds Hall 117  Jane Doe
 * 01/12/2027 - 04/27/2027". Columns are split on two or more spaces, which is how a paste of the
 * table arrives; a single-space paste keeps the time and leaves the rest as the room.
 */
function readSectionRest(rest: string): { schedule: string | null; location: string | null; start: string | null; end: string | null } {
  let start: string | null = null;
  let end: string | null = null;
  let body = rest;
  const dates = DATE_RANGE.exec(body);
  if (dates) {
    start = isoDate(dates[1]!, dates[2]!, dates[3]!);
    end = isoDate(dates[4]!, dates[5]!, dates[6]!);
    body = body.slice(0, dates.index).trim();
  }
  const dt = DAYS_TIMES.exec(body);
  if (!dt) return { schedule: body ? clip(body, 200) : null, location: null, start, end };
  const time = dt[1]!.replace(/\s+/g, ' ').trim();
  const columns = dt[2]!.split(/\s{2,}/).map((c) => c.trim()).filter(Boolean);
  const location = columns[0] ?? null;
  const schedule = clip([time, location].filter(Boolean).join(', '), 200);
  return { schedule, location, start, end };
}

export function parseSchedule(text: string): ParsedSchedule {
  const courses: ParsedCourse[] = [];
  const unread: string[] = [];
  let firstDay: string | null = null;
  let lastDay: string | null = null;
  let heading: { subject: string; number: string; title: string; credits: number | null; used: boolean } | null = null;

  const note = (start: string | null, end: string | null) => {
    if (start && (!firstDay || start < firstDay)) firstDay = start;
    if (end && (!lastDay || end > lastDay)) lastDay = end;
  };

  for (const raw of text.split(/\r?\n/)) {
    const line = clean(raw);
    if (!line || HEADER_LINE.test(line)) continue;

    const h = HEADING.exec(line);
    if (h) {
      if (heading && !heading.used) unread.push(`${heading.subject} ${heading.number} - ${heading.title}`);
      heading = { subject: h[1]!, number: h[2]!, title: h[3]!.trim(), credits: null, used: false };
      continue;
    }

    const units = UNITS.exec(line);
    if (units && heading) {
      heading.credits = Number(units[1]);
      continue;
    }

    const s = SECTION_LINE.exec(line);
    if (s && heading) {
      const kind = COMPONENTS[s[3]!.toLowerCase().replace(/\s+/g, ' ')] ?? 'lecture';
      const rest = readSectionRest(s[4] ?? '');
      note(rest.start, rest.end);
      courses.push({
        subject: heading.subject,
        number: heading.number,
        section: s[2]!.toUpperCase(),
        title: clip(heading.title, 120),
        kind,
        // A course's units belong to its first (credit-bearing) section; a recitation or lab adds none.
        credits: heading.used ? null : heading.credits,
        schedule: rest.schedule,
        location: rest.location,
      });
      heading.used = true;
      continue;
    }

    const simple = SIMPLE.exec(line);
    if (simple) {
      const subject = simple[1]!.toUpperCase();
      const number = simple[2]!.toUpperCase();
      courses.push({
        subject,
        number,
        section: simple[3]!.toUpperCase(),
        title: clip((simple[4] ?? '').trim() || `${subject} ${number}`, 120),
        kind: 'lecture',
        credits: null,
        schedule: null,
        location: null,
      });
      continue;
    }

    // Lines that carry a schedule's tell-tale parts but were not read are reported, not dropped.
    if (/\d{3}/.test(line) && /[A-Z]{2,4}/.test(line)) unread.push(line);
  }
  if (heading && !heading.used) unread.push(`${heading.subject} ${heading.number} - ${heading.title}`);

  // One row per section code: a second paste line for the same section keeps the first.
  const seen = new Set<string>();
  const unique = courses.filter((c) => {
    const key = `${c.subject}.${c.number}.${c.section}`;
    if (seen.has(key)) return false;
    seen.add(key);
    return true;
  });
  return { courses: unique, firstDay, lastDay, unread };
}

/** The Blackboard term code for a term name: "Spring 2027" -> "SPRING27", or null. */
export function termCodeFor(name: string): string | null {
  const m = /^\s*(Spring|Summer|Fall|Winter)\s+(\d{4})\s*$/i.exec(name);
  return m ? `${m[1]!.toUpperCase()}${m[2]!.slice(2)}` : null;
}
