/**
 * Phase 32: the term archive's model (`term-archive.ts`). Pure functions, no network.
 *
 * Two of the checks read migration 280 itself, so the browser's lists and the database's cannot
 * drift apart without a failing test: the keys of a frozen figure against `term_figure_ok`, and the
 * official grade symbols against the table's check.
 */
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';

import { describe, expect, it } from 'vitest';

import type { CourseFigureState } from '@/lib/grade-figure-run';
import type { GradedSoFarResult } from '@/lib/graded-so-far';
import type { CourseGradeRow } from '@/lib/queries.grades';
import {
  ARCHIVE_STATE_LABEL,
  FIGURE_ENGINE,
  archiveStateSentence,
  archivedShellIds,
  archivedTerms,
  buildSealRecords,
  dayText,
  dropArchivedItems,
  frozenFigure,
  narrowToCurrent,
  parseFrozenFigure,
  stampDayText,
  termCloseDate,
  termDisplayCourses,
  toArchiveCourse,
  toArchiveTerm,
  toCourseRecord,
  type ArchiveCourse,
  type ArchiveTerm,
} from '@/lib/term-archive';
import { OFFICIAL_GRADES } from '@/lib/term-gpa';

const MIGRATION = readFileSync(resolve(__dirname, '../../db/migrations/280_term_archive.sql'), 'utf8');

/** The quoted words of the first parenthesised list after a marker in the migration. */
function sqlList(marker: string): string[] {
  const at = MIGRATION.indexOf(marker);
  if (at < 0) throw new Error(`migration 280 has no ${JSON.stringify(marker)}`);
  const open = MIGRATION.indexOf('(', at + marker.length);
  const close = MIGRATION.indexOf(')', open);
  return [...MIGRATION.slice(open, close).matchAll(/'([^']*)'/g)].map((m) => m[1]);
}

const FIGURE: GradedSoFarResult = {
  state: 'figure',
  percent: 91.23456789,
  letter: 'A-',
  pointsEarned: 456.17,
  pointsPossible: 500,
  countedParts: ['Homework', 'Midterm'],
  leftOutParts: ['Final exam'],
  unlinkedColumns: ['Extra quiz'],
  asOf: '2026-12-16T15:04:05+00:00',
  rankRules: [{ part: 'Quizzes', weights: [0.6, 0.4], slots: 2, allGraded: true }],
};

function term(over: Partial<ArchiveTerm> = {}): ArchiveTerm {
  return {
    id: 'FALL26',
    name: 'Fall 2026',
    startDate: '2026-08-31',
    endDate: '2026-12-15',
    status: 'archived',
    archiveState: 'wrapping_up',
    sealedAt: null,
    wrapUpUntil: '2027-01-31',
    ...over,
  };
}

function course(over: Partial<ArchiveCourse> & Pick<ArchiveCourse, 'id'>): ArchiveCourse {
  return {
    termId: 'FALL26',
    parentCourseId: null,
    subject: 'IST',
    number: '323',
    title: 'Intro to Information Security',
    credits: 3,
    bound: true,
    ...over,
  };
}

function gradeRow(over: Partial<CourseGradeRow> & Pick<CourseGradeRow, 'course_id'>): CourseGradeRow {
  return {
    has_gradebook: true,
    gradebook_seen_at: '2026-12-16T10:00:00+00:00',
    has_total: true,
    total_column_id: 'col_total',
    total_name: 'Total',
    total_effective_score: 456.17,
    total_possible: 500,
    total_display_grade: 'A-',
    total_seen_at: '2026-12-16T10:00:00+00:00',
    item_count: 14,
    graded_item_count: 12,
    ...over,
  };
}

describe('rows are pinned before a screen sees them', () => {
  it('reads a v_my_terms row as 280 leaves it', () => {
    expect(
      toArchiveTerm({
        id: 'FALL26',
        name: 'Fall 2026',
        start_date: '2026-08-31',
        end_date: '2026-12-15',
        status: 'archived',
        archive_state: 'ready_to_seal',
        sealed_at: null,
        wrap_up_until: '2027-01-31',
      }),
    ).toEqual(term({ archiveState: 'ready_to_seal' }));
  });

  it('refuses a status it does not know and a row with no name', () => {
    const row = { id: 'X', name: 'X', start_date: '2026-01-01', end_date: '2026-05-01', status: 'frozen' };
    expect(() => toArchiveTerm(row)).toThrow(/not a known state/);
    expect(() => toArchiveTerm({ ...row, status: 'active', name: null })).toThrow(/name is not text/);
  });

  it('reads an unknown archive state as none, so the screen offers nothing to press', () => {
    const row = { id: 'X', name: 'X', start_date: '2026-01-01', end_date: '2026-05-01', status: 'archived', archive_state: 'melting' };
    expect(toArchiveTerm(row).archiveState).toBeNull();
  });

  it('lists archived terms newest first, with a total order', () => {
    const terms = [
      term({ id: 'SPRING26', endDate: '2026-05-05' }),
      term({ id: 'SPRING27', status: 'active', archiveState: null, endDate: '2027-05-04' }),
      term({ id: 'FALL26', endDate: '2026-12-15' }),
      term({ id: 'B', endDate: '2026-05-05' }),
    ];
    expect(archivedTerms(terms).map((t) => t.id)).toEqual(['FALL26', 'B', 'SPRING26']);
  });

  it('reads a record, numbers that arrive as text included', () => {
    const record = toCourseRecord({
      term_id: 'FALL26',
      course_id: 'IST323',
      code: 'IST 323',
      title: 'Intro to Information Security',
      credits: '3.0',
      figure: frozenFigure(FIGURE),
      bb_total: { name: 'Total', score: 456.17, possible: 500, grade: 'A-', seenAt: '2026-12-16T10:00:00+00:00' },
      item_count: 14,
      graded_item_count: 12,
      synced_at: '2026-12-16T10:00:00+00:00',
      engine: FIGURE_ENGINE,
      official_grade: 'A-',
      sealed_at: '2027-01-05T17:00:00+00:00',
    });
    expect(record.credits).toBe(3);
    expect(record.figure).toEqual(FIGURE);
    expect(record.bbTotal).toEqual({ name: 'Total', score: 456.17, possible: 500, grade: 'A-', seenAt: '2026-12-16T10:00:00+00:00' });
    expect(record.officialGrade).toBe('A-');
  });

  it('reads a record with nothing frozen yet (an official grade entered before sealing)', () => {
    const record = toCourseRecord({ term_id: 'FALL26', course_id: 'IST323', code: 'IST 323', title: 'T', figure: null, bb_total: null });
    expect(record).toMatchObject({ figure: null, bbTotal: null, credits: null, officialGrade: null, sealedAt: null });
  });

  it('reads a course row, with and without the provisioning column', () => {
    const row = { id: 'IST323', term_id: 'FALL26', parent_course_id: null, subject: 'IST', number: '323', title_short: 'Intro', credits: 3 };
    expect(toArchiveCourse(row).bound).toBe(true);
    expect(toArchiveCourse({ ...row, provisioning: 'bound' }).bound).toBe(true);
    expect(toArchiveCourse({ ...row, provisioning: 'expected' }).bound).toBe(false);
  });
});

describe('the frozen figure', () => {
  it('survives a trip through JSON unchanged, digit for digit', () => {
    const stored = JSON.parse(JSON.stringify(frozenFigure(FIGURE)));
    expect(parseFrozenFigure(stored)).toEqual(FIGURE);
  });

  it('keeps the two states that carry no number', () => {
    expect(frozenFigure({ state: 'nothing_graded' })).toEqual({ state: 'nothing_graded' });
    expect(parseFrozenFigure({ state: 'nothing_graded' })).toEqual({ state: 'nothing_graded' });
    const none: GradedSoFarResult = { state: 'not_computable', reason: 'no_scheme' };
    expect(parseFrozenFigure(frozenFigure(none))).toEqual(none);
  });

  it('writes only keys the database accepts (read from term_figure_ok in migration 280)', () => {
    const allowed = sqlList('where k not in');
    expect(allowed).toContain('state');
    expect(allowed).toHaveLength(11);
    const written = new Set([
      ...Object.keys(frozenFigure(FIGURE)),
      ...Object.keys(frozenFigure({ state: 'nothing_graded' })),
      ...Object.keys(frozenFigure({ state: 'not_computable', reason: 'no_scheme' })),
    ]);
    for (const key of written) expect(allowed).toContain(key);
    // And every key the database lists is one this module writes: neither side carries a dead key.
    expect([...written].sort()).toEqual([...allowed].sort());
  });

  it('knows the same four reasons the database accepts', () => {
    const reasons = sqlList("p->>'reason' in");
    expect(reasons).toHaveLength(4);
    for (const reason of reasons) {
      expect(parseFrozenFigure({ state: 'not_computable', reason })).toEqual({ state: 'not_computable', reason });
    }
    expect(parseFrozenFigure({ state: 'not_computable', reason: 'because' })).toBeNull();
  });

  it('never guesses a figure from a value that is not one', () => {
    for (const bad of [null, undefined, 'figure', 91, [], {}, { state: 'figure' }, { state: 'figure', percent: '91' }, { state: 'figure', percent: Number.NaN }, { state: 'final' }]) {
      expect(parseFrozenFigure(bad)).toBeNull();
    }
  });

  it('drops malformed pieces of a stored figure instead of failing', () => {
    const parsed = parseFrozenFigure({
      state: 'figure',
      percent: 80,
      letter: 7,
      countedParts: ['A', 3, null],
      rankRules: [{ part: 'Q', weights: [1, 'x'], slots: 1 }, { part: 9 }, null],
    });
    expect(parsed).toEqual({
      state: 'figure',
      percent: 80,
      letter: null,
      pointsEarned: null,
      pointsPossible: null,
      countedParts: ['A'],
      leftOutParts: [],
      unlinkedColumns: [],
      asOf: null,
      rankRules: [{ part: 'Q', weights: [1], slots: 1, allGraded: false }],
    });
  });
});

describe('the official grade symbols', () => {
  it('are the ones the table accepts, in the same order (read from migration 280)', () => {
    expect(sqlList('official_grade in')).toEqual([...OFFICIAL_GRADES]);
  });
});

describe('which courses are a term\'s, and which are current', () => {
  const COURSES = [
    course({ id: 'IST323' }),
    course({ id: 'IST323-LAB', parentCourseId: 'IST323', number: '323L' }),
    course({ id: 'MAT221', subject: 'MAT', number: '221', title: 'Statistics', credits: 4 }),
    course({ id: 'GHOST', subject: 'PHI', number: '101', bound: false }),
    course({ id: 'IST466', termId: 'SPRING27', number: '466' }),
  ];

  it('gives a term one display course per bound parent shell, with its section shells', () => {
    expect(termDisplayCourses(COURSES, 'FALL26')).toEqual([
      { display_id: 'IST323', code: 'IST 323', title: 'Intro to Information Security', credits: 3, shell_ids: ['IST323', 'IST323-LAB'] },
      { display_id: 'MAT221', code: 'MAT 221', title: 'Statistics', credits: 4, shell_ids: ['MAT221'] },
    ]);
    expect(termDisplayCourses(COURSES, 'SUMMER26')).toEqual([]);
  });

  it('names every shell of an archived term, and none of another', () => {
    const terms = [{ id: 'FALL26', status: 'archived' as const }, { id: 'SPRING27', status: 'active' as const }];
    expect(archivedShellIds(COURSES, terms).sort()).toEqual(['GHOST', 'IST323', 'IST323-LAB', 'MAT221']);
    expect(archivedShellIds(COURSES, [{ id: 'FALL26', status: 'active' }])).toEqual([]);
  });

  it('keeps a display course with any shell outside the archived terms', () => {
    const displays = [
      { display_id: 'IST323', shell_ids: ['IST323', 'IST323-LAB'] },
      { display_id: 'IST466', shell_ids: ['IST466'] },
      { display_id: 'MIXED', shell_ids: ['MAT221', 'IST466'] },
      { display_id: 'UNKNOWN', shell_ids: null },
    ];
    const archived = new Set(['IST323', 'IST323-LAB', 'MAT221']);
    expect(narrowToCurrent(displays, archived).map((d) => d.display_id)).toEqual(['IST466', 'MIXED', 'UNKNOWN']);
    expect(narrowToCurrent(displays, new Set())).toEqual(displays);
  });

  it('drops the work of archived shells only', () => {
    const items = [{ course_id: 'IST323', id: 1 }, { course_id: 'IST466', id: 2 }];
    expect(dropArchivedItems(items, new Set(['IST323']))).toEqual([{ course_id: 'IST466', id: 2 }]);
    expect(dropArchivedItems(items, new Set())).toEqual(items);
  });
});

describe('sealing', () => {
  const COURSES = termDisplayCourses(
    [course({ id: 'IST323' }), course({ id: 'IST323-LAB', parentCourseId: 'IST323' }), course({ id: 'MAT221', subject: 'MAT', number: '221' })],
    'FALL26',
  );
  const loaded = (figure: GradedSoFarResult): CourseFigureState => ({ figure, error: null });

  it('makes one record per course from the live figure and Blackboard\'s total row', () => {
    const plan = buildSealRecords({
      courses: COURSES,
      figures: { IST323: loaded(FIGURE), MAT221: loaded({ state: 'not_computable', reason: 'no_scheme' }) },
      // The total sits on the section shell here; the record still finds it.
      grades: [gradeRow({ course_id: 'IST323-LAB' }), gradeRow({ course_id: 'MAT221', has_total: false, item_count: 3, graded_item_count: 0 })],
    });
    expect(plan.blocked).toEqual([]);
    expect(plan.records).toEqual([
      {
        course_id: 'IST323',
        figure: frozenFigure(FIGURE),
        bb_total: { name: 'Total', score: 456.17, possible: 500, grade: 'A-', seenAt: '2026-12-16T10:00:00+00:00' },
        item_count: 14,
        graded_item_count: 12,
        synced_at: '2026-12-16T10:00:00+00:00',
        engine: FIGURE_ENGINE,
      },
      {
        course_id: 'MAT221',
        figure: { state: 'not_computable', reason: 'no_scheme' },
        bb_total: null,
        item_count: 3,
        graded_item_count: 0,
        synced_at: '2026-12-16T10:00:00+00:00',
        engine: FIGURE_ENGINE,
      },
    ]);
  });

  it('records a course Blackboard never gave a gradebook, with nothing invented', () => {
    const plan = buildSealRecords({ courses: COURSES.slice(1), figures: { MAT221: loaded({ state: 'nothing_graded' }) }, grades: [] });
    expect(plan.blocked).toEqual([]);
    expect(plan.records[0]).toMatchObject({ bb_total: null, item_count: null, graded_item_count: null, synced_at: null });
  });

  it('is blocked while a figure has not loaded, could not be worked out, or the totals are missing', () => {
    const plan = buildSealRecords({
      courses: COURSES,
      figures: { IST323: { figure: null, error: 'Could not load the grading rules: timeout' } },
      grades: undefined,
    });
    expect(plan.records).toEqual([]);
    expect(plan.blocked).toEqual([
      'The gradebook totals have not loaded.',
      'IST 323: Could not load the grading rules: timeout',
      'MAT 221: its grade figure has not loaded.',
    ]);
  });
});

describe('words and dates', () => {
  it('has a label for each state', () => {
    expect(ARCHIVE_STATE_LABEL).toEqual({ wrapping_up: 'Wrapping up', ready_to_seal: 'Ready to seal', sealed: 'Sealed' });
  });

  it('writes a calendar day as written and an instant as New York saw it', () => {
    expect(dayText('2027-01-31')).toBe('Jan 31, 2027');
    expect(dayText(null)).toBe('');
    expect(dayText('soon')).toBe('soon');
    // 03:30 UTC on the 6th is still the 5th in New York.
    expect(stampDayText('2027-01-06T03:30:00+00:00')).toBe('Jan 5, 2027');
    expect(stampDayText(null)).toBe('');
  });

  it('closes a term on the last day of the month after it ends (the dates migration 280 checks)', () => {
    expect(termCloseDate('2026-12-15')).toBe('2027-01-31'); // Fall
    expect(termCloseDate('2027-05-04')).toBe('2027-06-30'); // Spring
    expect(termCloseDate('2026-08-14')).toBe('2026-09-30'); // Summer
    expect(termCloseDate('2027-01-08')).toBe('2027-02-28'); // Winter session, not a leap year
    expect(termCloseDate('2028-01-07')).toBe('2028-02-29'); // leap year
    expect(termCloseDate('2026-11-30')).toBe('2026-12-31');
    expect(termCloseDate('next year')).toBeNull();
  });

  it('says where a term stands and what happens next', () => {
    expect(archiveStateSentence(term())).toBe(
      "Still synced through Jan 31, 2027, the day Blackboard closes this term's courses to students. The figures below are live; seal the term once the last grades are in.",
    );
    expect(archiveStateSentence(term({ wrapUpUntil: '2027-02-14' }))).toBe(
      'Still synced through Feb 14, 2027. The figures below are live; seal the term once the last grades are in.',
    );
    expect(archiveStateSentence(term({ archiveState: 'ready_to_seal' }))).toBe(
      "Syncing ended on Jan 31, 2027, when Blackboard closes this term's courses to students. Seal the term to freeze its record.",
    );
    expect(archiveStateSentence(term({ archiveState: 'ready_to_seal', wrapUpUntil: '2027-02-14' }))).toBe(
      'Syncing ended on Feb 14, 2027. Seal the term to freeze its record.',
    );
    expect(archiveStateSentence(term({ archiveState: 'sealed', sealedAt: '2027-01-06T03:30:00+00:00' }))).toBe(
      'Sealed on Jan 5, 2027. The figures below are frozen as they stood then, and the term is no longer synced.',
    );
    expect(archiveStateSentence(term({ status: 'active', archiveState: null }))).toBe('');
  });
});
