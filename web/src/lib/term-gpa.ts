/**
 * bb2dash: the GPA the Archive shows (Phase 32, brief 132).
 *
 * The app's rule is "no fabricated numbers", and this module keeps it the way the grade figure does:
 * ONE deterministic rule, only from values the student entered, with what the number leaves out
 * named beside it.
 *
 *   * The inputs are official letter grades the student typed in from MySlice and credit hours.
 *     Never a Blackboard figure: a "graded so far" percentage is not a transcript grade, and this
 *     module has no way to take one.
 *   * The rule is Syracuse's (Academic Rules, tables F and G,
 *     https://coursecatalog.syracuse.edu/undergraduate/academic-rules/): grade points per credit,
 *     divided by the credits carried toward the GPA; "calculated to three decimal places", "not
 *     rounded". So the result is TRUNCATED, and the arithmetic is done in whole numbers (points in
 *     thousandths, credits in tenths) so that no floating point error can move the third decimal.
 *   * An Incomplete counts as an F until it is resolved (table G). It is counted, and flagged.
 *   * P, WD, AU, NA, NG, NR, RM and V are not counted, by the rule. A course with no grade entered,
 *     or a counted grade with no credits, is left out because bb2dash does not know enough; the
 *     two are reported apart, since only the second is something the student can fix.
 *
 * Pure: no I/O, no clock, no mutation.
 */

/** Grade points per credit, in thousandths (table F). `I` is table G's "calculated as F". */
export const GRADE_POINTS_MILLI: Readonly<Record<string, number>> = {
  A: 4000,
  'A-': 3667,
  'B+': 3333,
  B: 3000,
  'B-': 2667,
  'C+': 2333,
  C: 2000,
  'C-': 1667,
  D: 1000,
  'D-': 667,
  F: 0,
  I: 0,
};

/** Symbols the rule leaves out of the GPA (table G, "not counted"). */
export const NOT_COUNTED_SYMBOLS: readonly string[] = ['P', 'WD', 'AU', 'NA', 'NG', 'NR', 'RM', 'V'];

/** Every symbol `record_official_grade` (migration 280) takes, in the order the picker lists them. */
export const OFFICIAL_GRADES: readonly string[] = [
  'A', 'A-', 'B+', 'B', 'B-', 'C+', 'C', 'C-', 'D', 'D-', 'F',
  'P', 'I', 'WD', 'AU', 'NA', 'NG', 'NR', 'RM', 'V',
];

export interface GpaCourse {
  /** What the row is called in the "left out" lists, e.g. "IST 323". */
  readonly code: string;
  readonly officialGrade: string | null;
  readonly credits: number | null;
}

export type GpaLeftOutReason = 'no_grade' | 'no_credits' | 'not_counted';

export interface GpaLeftOut {
  readonly code: string;
  readonly reason: GpaLeftOutReason;
  /** The symbol, when the reason is the rule's own (`not_counted`). */
  readonly grade: string | null;
}

export interface GpaResult {
  /** The GPA in thousandths, truncated; null when no course counts. */
  readonly gpaMilli: number | null;
  /** Credits carried toward the GPA. */
  readonly credits: number;
  /**
   * Total grade points (points per credit times credits) of the counted courses, in ten-thousandths
   * of a point: a whole number, so the total is exact. `gradePointsText` prints it.
   */
  readonly pointsMilliTenths: number;
  /** Courses that count, in input order. */
  readonly counted: readonly string[];
  /** Courses that do not, each with why. */
  readonly leftOut: readonly GpaLeftOut[];
  /** Counted courses whose grade is an Incomplete (counted as F). */
  readonly incompletes: readonly string[];
  /**
   * True when nothing is missing: every course either counts or is left out by the rule itself.
   * False means the number would change once the student enters what is missing.
   */
  readonly complete: boolean;
}

/** Credits in tenths, or null when they cannot carry a grade (missing, zero, negative, not finite). */
function creditTenths(credits: number | null): number | null {
  if (credits === null || !Number.isFinite(credits)) return null;
  const tenths = Math.round(credits * 10);
  return tenths > 0 ? tenths : null;
}

/** The GPA over `courses`, by Syracuse's rule. */
export function gpaOf(courses: readonly GpaCourse[]): GpaResult {
  let pointsTimesTenths = 0;
  let tenths = 0;
  const counted: string[] = [];
  const leftOut: GpaLeftOut[] = [];
  const incompletes: string[] = [];

  for (const course of courses) {
    const grade = course.officialGrade;
    if (grade === null || grade === '') {
      leftOut.push({ code: course.code, reason: 'no_grade', grade: null });
      continue;
    }
    const points = GRADE_POINTS_MILLI[grade];
    if (points === undefined) {
      // A symbol the rule does not count (or one this module does not know: it cannot be counted).
      leftOut.push({ code: course.code, reason: 'not_counted', grade });
      continue;
    }
    const courseTenths = creditTenths(course.credits);
    if (courseTenths === null) {
      leftOut.push({ code: course.code, reason: 'no_credits', grade });
      continue;
    }
    pointsTimesTenths += points * courseTenths;
    tenths += courseTenths;
    counted.push(course.code);
    if (grade === 'I') incompletes.push(course.code);
  }

  return {
    // Whole-number division, floored: "calculated to three decimal places", "not rounded".
    gpaMilli: tenths === 0 ? null : Math.floor(pointsTimesTenths / tenths),
    credits: tenths / 10,
    pointsMilliTenths: pointsTimesTenths,
    counted,
    leftOut,
    incompletes,
    complete: leftOut.every((entry) => entry.reason === 'not_counted'),
  };
}

/** "3.466": three decimals, exactly as truncated. */
export function gpaText(gpaMilli: number): string {
  const whole = Math.floor(gpaMilli / 1000);
  const rest = String(gpaMilli % 1000).padStart(3, '0');
  return `${whole}.${rest}`;
}

/**
 * One course's grade points (points per credit times credits) in ten-thousandths, or null when the
 * course does not count toward the GPA: no grade, a symbol the rule leaves out, or no credits.
 */
export function courseGradePoints(course: Pick<GpaCourse, 'officialGrade' | 'credits'>): number | null {
  const points = course.officialGrade === null ? undefined : GRADE_POINTS_MILLI[course.officialGrade];
  const tenths = creditTenths(course.credits);
  return points === undefined || tenths === null ? null : points * tenths;
}

/** "11.001": grade points to three decimals, truncated like the GPA, from ten-thousandths. */
export function gradePointsText(pointsMilliTenths: number): string {
  return gpaText(Math.floor(pointsMilliTenths / 10));
}

/** "13" or "13.5": credits without a trailing ".0". */
export function creditsText(credits: number): string {
  return Number.isInteger(credits) ? String(credits) : credits.toFixed(1);
}

function listText(codes: readonly string[]): string {
  if (codes.length <= 1) return codes.join('');
  return `${codes.slice(0, -1).join(', ')} and ${codes[codes.length - 1]}`;
}

/**
 * What the number covers and what it leaves out, in sentences the screen prints under it. Empty
 * strings are never returned; a part with nothing to say is omitted.
 */
export function gpaCoverage(result: GpaResult): string[] {
  const lines: string[] = [];
  const total = result.counted.length + result.leftOut.length;
  if (result.gpaMilli !== null) {
    lines.push(
      `From the official grades you entered: ${result.counted.length} of ${total} ${total === 1 ? 'course' : 'courses'}, ${creditsText(result.credits)} credits.`,
    );
  }
  const noGrade = result.leftOut.filter((entry) => entry.reason === 'no_grade').map((entry) => entry.code);
  if (noGrade.length > 0) lines.push(`No official grade entered yet: ${listText(noGrade)}.`);
  const noCredits = result.leftOut.filter((entry) => entry.reason === 'no_credits').map((entry) => entry.code);
  if (noCredits.length > 0) lines.push(`Credits missing: ${listText(noCredits)}.`);
  const byRule = result.leftOut
    .filter((entry) => entry.reason === 'not_counted')
    .map((entry) => `${entry.code} (${entry.grade})`);
  if (byRule.length > 0) lines.push(`Not counted by Syracuse's rule: ${listText(byRule)}.`);
  if (result.incompletes.length > 0) {
    lines.push(`An Incomplete counts as an F until it is resolved: ${listText(result.incompletes)}.`);
  }
  return lines;
}
