/**
 * An iCalendar (RFC 5545) document from the calendar feed's rows (Phase 29, migration 253).
 *
 * Only what a subscribed calendar needs: one VEVENT per dated item, with a stable UID so the calendar app
 * updates an event in place instead of duplicating it. Timed items are written in UTC (`...Z`), date-only
 * items as all-day events (`VALUE=DATE`, DTEND the next day, as RFC 5545 §3.6.1 asks). Text is escaped
 * (§3.3.11) and lines are folded at 75 octets (§3.1), lines end in CRLF.
 */

export interface FeedRow {
  uid: string;
  summary: string;
  starts_at: string | null;
  ends_at: string | null;
  all_day: string | null;
  course: string | null;
}

const CRLF = '\r\n';
const FOLD_OCTETS = 75;

/** RFC 5545 §3.3.11: backslash, semicolon, comma and newline are escaped in TEXT values. */
export function escapeText(value: string): string {
  return value
    .replace(/\\/g, '\\\\')
    .replace(/;/g, '\\;')
    .replace(/,/g, '\\,')
    .replace(/\r\n|\r|\n/g, '\\n');
}

/** RFC 5545 §3.1: a content line longer than 75 octets continues on the next line after CRLF and a space. */
export function foldLine(line: string): string {
  const enc = new TextEncoder();
  if (enc.encode(line).length <= FOLD_OCTETS) return line;
  const parts: string[] = [];
  let current = '';
  let octets = 0;
  for (const ch of line) {
    const size = enc.encode(ch).length;
    // The first line holds 75 octets; continuation lines hold 74 after their leading space.
    const limit = parts.length === 0 ? FOLD_OCTETS : FOLD_OCTETS - 1;
    if (octets + size > limit) {
      parts.push(current);
      current = '';
      octets = 0;
    }
    current += ch;
    octets += size;
  }
  parts.push(current);
  return parts.join(`${CRLF} `);
}

function utcStamp(iso: string): string {
  const d = new Date(iso);
  if (Number.isNaN(d.getTime())) throw new Error('ics: not a date');
  return d.toISOString().replace(/[-:]/g, '').replace(/\.\d{3}/, '');
}

function dateValue(ymd: string): string {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(ymd)) throw new Error('ics: not a YYYY-MM-DD date');
  return ymd.replace(/-/g, '');
}

function nextDay(ymd: string): string {
  const d = new Date(`${ymd}T00:00:00Z`);
  d.setUTCDate(d.getUTCDate() + 1);
  return d.toISOString().slice(0, 10).replace(/-/g, '');
}

export function buildCalendar(rows: readonly FeedRow[], now: Date, name = 'bb2dash'): string {
  const stamp = utcStamp(now.toISOString());
  const lines = [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//bb2dash//calendar feed//EN',
    'CALSCALE:GREGORIAN',
    'METHOD:PUBLISH',
    `X-WR-CALNAME:${escapeText(name)}`,
    'REFRESH-INTERVAL;VALUE=DURATION:PT4H',
  ];
  for (const r of rows) {
    const timed = r.starts_at !== null;
    if (!timed && r.all_day === null) continue;
    lines.push('BEGIN:VEVENT', `UID:${escapeText(r.uid)}`, `DTSTAMP:${stamp}`);
    if (timed) {
      lines.push(`DTSTART:${utcStamp(r.starts_at as string)}`, `DTEND:${utcStamp(r.ends_at ?? (r.starts_at as string))}`);
    } else {
      lines.push(`DTSTART;VALUE=DATE:${dateValue(r.all_day as string)}`, `DTEND;VALUE=DATE:${nextDay(r.all_day as string)}`);
    }
    lines.push(`SUMMARY:${escapeText(r.summary)}`);
    if (r.course) lines.push(`CATEGORIES:${escapeText(r.course)}`);
    lines.push('TRANSP:TRANSPARENT', 'END:VEVENT');
  }
  lines.push('END:VCALENDAR');
  return lines.map(foldLine).join(CRLF) + CRLF;
}

/** The token part of `/api/calendar/<token>.ics`, or null when it is not one. */
export function feedToken(segment: string): string | null {
  const token = segment.endsWith('.ics') ? segment.slice(0, -4) : segment;
  return /^[A-Za-z0-9_-]{43}$/.test(token) ? token : null;
}
