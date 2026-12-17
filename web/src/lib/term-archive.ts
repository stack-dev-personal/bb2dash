/**
 * bb2dash: the term archive's model (Phase 32, brief 132, migration 280). Pure: rows in, shapes out.
 *
 * Three jobs.
 *
 *   1. Pin every row the Archive reads (`v_my_terms`, `term_course_records`, the course rows) to a
 *      checked shape. The generated types predate 280, so the reads go through the untyped client
 *      and nothing reaches a screen unchecked.
 *   2. Freeze and thaw the grade figure. A sealed term's record carries the `GradedSoFarResult` as
 *      the Grades screen showed it; `frozenFigure` writes exactly the keys migration 280's
 *      `term_figure_ok` accepts, and `parseFrozenFigure` reads one back or returns null. Nothing
 *      here does arithmetic: the figure is `gradedSoFar()`'s, unchanged.
 *   3. Say which courses are current. A course whose term the account has archived leaves Today,
 *      the Planner and Grades; course pages, materials and search keep it.
 */

import type { CourseFigureState } from './grade-figure-run';
import type { FigureReason, GradedSoFarResult, RankRule } from './graded-so-far';
import { schemeCourseIdFor } from './grade-model-input';
import { COURSE_TIME_ZONE } from './course-dimension';
import { pickCourseGrade, type CourseGradeRow } from './queries.grades';
// The term states are Phase 27's; one list, there.
import { TERM_STATUSES, type TermStatus } from './queries.terms';

/* ---------------------------------------------------------------------------
 * Terms
 * ------------------------------------------------------------------------ */

export type { TermStatus };
export type ArchiveState = 'wrapping_up' | 'ready_to_seal' | 'sealed';

const ARCHIVE_STATES: readonly ArchiveState[] = ['wrapping_up', 'ready_to_seal', 'sealed'];

/** One row of `v_my_terms` as 280 leaves it. */
export interface ArchiveTerm {
  readonly id: string;
  readonly name: string;
  /** ISO dates, 'YYYY-MM-DD'. */
  readonly startDate: string;
  readonly endDate: string;
  readonly status: TermStatus;
  /** Null for a term that is not archived. */
  readonly archiveState: ArchiveState | null;
  readonly sealedAt: string | null;
  /** The last day an archived, unsealed term is synced (ISO date); null when not archived. */
  readonly wrapUpUntil: string | null;
}

function text(value: unknown, what: string): string {
  if (typeof value !== 'string') throw new Error(`${what} is not text`);
  return value;
}

function textOrNull(value: unknown): string | null {
  return typeof value === 'string' && value !== '' ? value : null;
}

function numberOrNull(value: unknown): number | null {
  if (value === null || value === undefined || value === '') return null;
  const n = typeof value === 'number' ? value : Number(value);
  return Number.isFinite(n) ? n : null;
}

export function toArchiveTerm(row: Record<string, unknown>): ArchiveTerm {
  const status = text(row.status, 'v_my_terms.status') as TermStatus;
  if (!TERM_STATUSES.includes(status)) throw new Error(`v_my_terms.status ${JSON.stringify(row.status)} is not a known state`);
  const state = row.archive_state;
  return {
    id: text(row.id, 'v_my_terms.id'),
    name: text(row.name, 'v_my_terms.name'),
    startDate: text(row.start_date, 'v_my_terms.start_date'),
    endDate: text(row.end_date, 'v_my_terms.end_date'),
    status,
    // An archived term always has a state after 280; anything unknown reads as not archived here
    // and the screen then offers nothing to press for it.
    archiveState: ARCHIVE_STATES.includes(state as ArchiveState) ? (state as ArchiveState) : null,
    sealedAt: textOrNull(row.sealed_at),
    wrapUpUntil: textOrNull(row.wrap_up_until),
  };
}

/** Archived terms, newest first (by last day, then id so the order is total). */
export function archivedTerms(terms: readonly ArchiveTerm[]): ArchiveTerm[] {
  return terms
    .filter((term) => term.status === 'archived')
    .sort((a, b) => (a.endDate === b.endDate ? a.id.localeCompare(b.id) : a.endDate < b.endDate ? 1 : -1));
}

/* ---------------------------------------------------------------------------
 * The frozen figure
 * ------------------------------------------------------------------------ */

/** Which arithmetic froze a record. Bump when `graded-so-far.ts` changes what a figure means. */
export const FIGURE_ENGINE = 'graded-so-far@12b';

const FIGURE_REASONS: readonly FigureReason[] = ['no_scheme', 'qualitative_method', 'unknown_method', 'unknown_aggregation'];

function stringList(value: unknown): string[] {
  return Array.isArray(value) ? value.filter((entry): entry is string => typeof entry === 'string') : [];
}

function rankRules(value: unknown): RankRule[] {
  if (!Array.isArray(value)) return [];
  return value.flatMap((entry) => {
    if (entry === null || typeof entry !== 'object') return [];
    const rule = entry as Record<string, unknown>;
    if (typeof rule.part !== 'string' || !Array.isArray(rule.weights) || typeof rule.slots !== 'number') return [];
    return [
      {
        part: rule.part,
        weights: rule.weights.filter((w): w is number => typeof w === 'number'),
        slots: rule.slots,
        allGraded: rule.allGraded === true,
      },
    ];
  });
}

/**
 * The JSON a record stores for a figure: exactly the keys `term_figure_ok` (280) accepts, with
 * every value plain JSON. The figure's numbers are copied, never recomputed or rounded.
 */
export function frozenFigure(figure: GradedSoFarResult): Record<string, unknown> {
  if (figure.state === 'nothing_graded') return { state: 'nothing_graded' };
  if (figure.state === 'not_computable') return { state: 'not_computable', reason: figure.reason };
  return {
    state: 'figure',
    percent: figure.percent,
    letter: figure.letter,
    pointsEarned: figure.pointsEarned,
    pointsPossible: figure.pointsPossible,
    countedParts: [...figure.countedParts],
    leftOutParts: [...figure.leftOutParts],
    unlinkedColumns: [...figure.unlinkedColumns],
    asOf: figure.asOf,
    rankRules: (figure.rankRules ?? []).map((rule) => ({
      part: rule.part,
      weights: [...rule.weights],
      slots: rule.slots,
      allGraded: rule.allGraded,
    })),
  };
}

/** A stored figure read back, or null when the value is not one (never a guessed figure). */
export function parseFrozenFigure(value: unknown): GradedSoFarResult | null {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) return null;
  const v = value as Record<string, unknown>;
  if (v.state === 'nothing_graded') return { state: 'nothing_graded' };
  if (v.state === 'not_computable') {
    return FIGURE_REASONS.includes(v.reason as FigureReason)
      ? { state: 'not_computable', reason: v.reason as FigureReason }
      : null;
  }
  if (v.state !== 'figure' || typeof v.percent !== 'number' || !Number.isFinite(v.percent)) return null;
  return {
    state: 'figure',
    percent: v.percent,
    letter: typeof v.letter === 'string' ? v.letter : null,
    pointsEarned: typeof v.pointsEarned === 'number' ? v.pointsEarned : null,
    pointsPossible: typeof v.pointsPossible === 'number' ? v.pointsPossible : null,
    countedParts: stringList(v.countedParts),
    leftOutParts: stringList(v.leftOutParts),
    unlinkedColumns: stringList(v.unlinkedColumns),
    asOf: typeof v.asOf === 'string' ? v.asOf : null,
    rankRules: rankRules(v.rankRules),
  };
}

/* ---------------------------------------------------------------------------
 * Records
 * ------------------------------------------------------------------------ */

/** Blackboard's own total row, as it stood when the record was frozen. */
export interface FrozenBbTotal {
  readonly name: string | null;
  readonly score: number | null;
  readonly possible: number | null;
  readonly grade: string | null;
  readonly seenAt: string | null;
}

/** One row of `term_course_records`. */
export interface CourseRecord {
  readonly termId: string;
  readonly courseId: string;
  readonly code: string;
  readonly title: string;
  readonly credits: number | null;
  readonly figure: GradedSoFarResult | null;
  readonly bbTotal: FrozenBbTotal | null;
  readonly itemCount: number | null;
  readonly gradedItemCount: number | null;
  readonly syncedAt: string | null;
  readonly engine: string | null;
  readonly officialGrade: string | null;
  readonly sealedAt: string | null;
}

function toBbTotal(value: unknown): FrozenBbTotal | null {
  if (value === null || typeof value !== 'object' || Array.isArray(value)) return null;
  const v = value as Record<string, unknown>;
  return {
    name: textOrNull(v.name),
    score: numberOrNull(v.score),
    possible: numberOrNull(v.possible),
    grade: textOrNull(v.grade),
    seenAt: textOrNull(v.seenAt),
  };
}

export function toCourseRecord(row: Record<string, unknown>): CourseRecord {
  return {
    termId: text(row.term_id, 'term_course_records.term_id'),
    courseId: text(row.course_id, 'term_course_records.course_id'),
    code: text(row.code, 'term_course_records.code'),
    title: text(row.title, 'term_course_records.title'),
    credits: numberOrNull(row.credits),
    figure: parseFrozenFigure(row.figure),
    bbTotal: toBbTotal(row.bb_total),
    itemCount: numberOrNull(row.item_count),
    gradedItemCount: numberOrNull(row.graded_item_count),
    syncedAt: textOrNull(row.synced_at),
    engine: textOrNull(row.engine),
    officialGrade: textOrNull(row.official_grade),
    sealedAt: textOrNull(row.sealed_at),
  };
}

/* ---------------------------------------------------------------------------
 * Courses: which are a term's, and which are current
 * ------------------------------------------------------------------------ */

/** The course columns the Archive reads. */
export interface ArchiveCourse {
  readonly id: string;
  readonly termId: string;
  readonly parentCourseId: string | null;
  readonly subject: string;
  readonly number: string;
  readonly title: string;
  readonly credits: number | null;
  /** False for a course entered ahead of Blackboard that no shell ever bound (230). */
  readonly bound: boolean;
}

export function toArchiveCourse(row: Record<string, unknown>): ArchiveCourse {
  return {
    id: text(row.id, 'courses.id'),
    termId: text(row.term_id, 'courses.term_id'),
    parentCourseId: textOrNull(row.parent_course_id),
    subject: text(row.subject, 'courses.subject'),
    number: text(row.number, 'courses.number'),
    title: text(row.title_short, 'courses.title_short'),
    credits: numberOrNull(row.credits),
    // Before 230 there is no column and every course is a bound one.
    bound: row.provisioning !== 'expected',
  };
}

/**
 * A term's display courses, the ones `seal_term` wants exactly one record for: the term's shells
 * with no parent that Blackboard has bound, each with the shells shown under it.
 */
export interface TermDisplayCourse {
  readonly display_id: string;
  readonly code: string;
  readonly title: string;
  readonly credits: number | null;
  readonly shell_ids: readonly string[];
}

export function termDisplayCourses(courses: readonly ArchiveCourse[], termId: string): TermDisplayCourse[] {
  return courses
    .filter((course) => course.termId === termId && course.parentCourseId === null && course.bound)
    .map((course) => ({
      display_id: course.id,
      code: `${course.subject} ${course.number}`,
      title: course.title,
      credits: course.credits,
      shell_ids: [course.id, ...courses.filter((c) => c.parentCourseId === course.id).map((c) => c.id)].sort(),
    }))
    .sort((a, b) => a.display_id.localeCompare(b.display_id));
}

/** Ids of every shell whose term the account has archived. Plain array: it is cached as JSON. */
export function archivedShellIds(
  courses: readonly Pick<ArchiveCourse, 'id' | 'termId'>[],
  terms: readonly Pick<ArchiveTerm, 'id' | 'status'>[],
): string[] {
  const archived = new Set(terms.filter((term) => term.status === 'archived').map((term) => term.id));
  return courses.filter((course) => archived.has(course.termId)).map((course) => course.id);
}

/**
 * The display courses that are current: every one with at least one shell outside an archived
 * term. With nothing known to be archived the list is returned as it came.
 */
export function narrowToCurrent<T extends { shell_ids: readonly string[] | null }>(
  displays: readonly T[],
  archived: ReadonlySet<string>,
): T[] {
  if (archived.size === 0) return [...displays];
  return displays.filter((display) => {
    const shells = display.shell_ids ?? [];
    return shells.length === 0 || shells.some((id) => !archived.has(id));
  });
}

/** Course rows of current terms (the row's `id` is its shell). */
export function dropArchivedCourses<T extends { id: string }>(courses: readonly T[], archived: ReadonlySet<string>): T[] {
  if (archived.size === 0) return [...courses];
  return courses.filter((course) => !archived.has(course.id));
}

/** Work items of current courses (the item's `course_id` is its shell). */
export function dropArchivedItems<T extends { course_id: string | null }>(items: readonly T[], archived: ReadonlySet<string>): T[] {
  if (archived.size === 0) return [...items];
  return items.filter((item) => item.course_id === null || !archived.has(item.course_id));
}

/* ---------------------------------------------------------------------------
 * Sealing
 * ------------------------------------------------------------------------ */

/** One element of `seal_term`'s `p_records` (migration 280). */
export interface SealRecord {
  readonly course_id: string;
  readonly figure: Record<string, unknown>;
  readonly bb_total: Record<string, unknown> | null;
  readonly item_count: number | null;
  readonly graded_item_count: number | null;
  readonly synced_at: string | null;
  readonly engine: string;
}

export interface SealPlan {
  readonly records: readonly SealRecord[];
  /** Why the term cannot be sealed yet, one sentence per obstacle; empty when it can. */
  readonly blocked: readonly string[];
}

/**
 * The records a seal would store, or why it cannot be made yet.
 *
 * A course whose figure has not loaded, or could not be worked out, blocks the seal: a record
 * frozen from half the rows would be a wrong record that looks final. A course with no grading
 * rules is not an obstacle; its record says so (`no_scheme`), as the Grades screen does.
 */
export function buildSealRecords(input: {
  readonly courses: readonly TermDisplayCourse[];
  /** By scheme course id, from `useCourseFigures`. */
  readonly figures: Readonly<Record<string, CourseFigureState>>;
  /** Every `v_course_grade` row; undefined while that read is in flight or failed. */
  readonly grades: readonly CourseGradeRow[] | undefined;
}): SealPlan {
  const blocked: string[] = [];
  const records: SealRecord[] = [];
  if (input.grades === undefined) blocked.push('The gradebook totals have not loaded.');

  for (const course of input.courses) {
    const schemeId = schemeCourseIdFor(course);
    const state = schemeId === null ? undefined : input.figures[schemeId];
    if (state?.error) {
      blocked.push(`${course.code}: ${state.error}`);
      continue;
    }
    if (!state || state.figure === null) {
      blocked.push(`${course.code}: its grade figure has not loaded.`);
      continue;
    }
    const row = pickCourseGrade(input.grades, course.shell_ids);
    records.push({
      course_id: course.display_id,
      figure: frozenFigure(state.figure),
      bb_total:
        row && row.has_total
          ? {
              name: row.total_name,
              score: row.total_effective_score,
              possible: row.total_possible,
              grade: row.total_display_grade,
              seenAt: row.total_seen_at,
            }
          : null,
      item_count: row?.item_count ?? null,
      graded_item_count: row?.graded_item_count ?? null,
      synced_at: row?.gradebook_seen_at ?? null,
      engine: FIGURE_ENGINE,
    });
  }
  return { records, blocked };
}

/* ---------------------------------------------------------------------------
 * Words
 * ------------------------------------------------------------------------ */

export const ARCHIVE_STATE_LABEL: Readonly<Record<ArchiveState, string>> = {
  wrapping_up: 'Wrapping up',
  ready_to_seal: 'Ready to seal',
  sealed: 'Sealed',
};

const MONTHS = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/** "Jan 31, 2027" from an ISO date ('YYYY-MM-DD'), read as written: a calendar day has no zone. */
export function dayText(isoDate: string | null): string {
  if (isoDate === null) return '';
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(isoDate);
  if (!match) return isoDate;
  return `${MONTHS[Number(match[2]) - 1] ?? match[2]} ${Number(match[3])}, ${match[1]}`;
}

/** "Jan 5, 2027" for an instant, as the day it was in New York (the app's one time zone). */
export function stampDayText(iso: string | null): string {
  if (iso === null) return '';
  const at = new Date(iso);
  if (!Number.isFinite(at.getTime())) return iso;
  return at.toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric', timeZone: COURSE_TIME_ZONE });
}

/**
 * The day Blackboard closes a term's shells to students: Syracuse's rule, the last day of the month
 * after the month the term ends in. The same rule as `term_close_date` in migration 280.
 */
export function termCloseDate(endDate: string): string | null {
  const match = /^(\d{4})-(\d{2})-(\d{2})$/.exec(endDate);
  if (!match) return null;
  // Day 0 of the month two after the end month is the last day of the month after it.
  const last = new Date(Date.UTC(Number(match[1]), Number(match[2]) - 1 + 2, 0));
  return last.toISOString().slice(0, 10);
}

/** The sentence under a term's name: where it stands and what happens next. */
export function archiveStateSentence(term: ArchiveTerm): string {
  const until = dayText(term.wrapUpUntil);
  const bySchool = term.wrapUpUntil !== null && term.wrapUpUntil === termCloseDate(term.endDate);
  if (term.archiveState === 'sealed') {
    return `Sealed on ${stampDayText(term.sealedAt)}. The figures below are frozen as they stood then, and the term is no longer synced.`;
  }
  if (term.archiveState === 'ready_to_seal') {
    return bySchool
      ? `Syncing ended on ${until}, when Blackboard closes this term's courses to students. Seal the term to freeze its record.`
      : `Syncing ended on ${until}. Seal the term to freeze its record.`;
  }
  if (term.archiveState === 'wrapping_up') {
    return bySchool
      ? `Still synced through ${until}, the day Blackboard closes this term's courses to students. The figures below are live; seal the term once the last grades are in.`
      : `Still synced through ${until}. The figures below are live; seal the term once the last grades are in.`;
  }
  return '';
}
