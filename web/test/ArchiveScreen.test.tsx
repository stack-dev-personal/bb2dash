/**
 * Phase 32: /archive. Every hook is a stub; nothing here reaches Supabase, and the figure arithmetic
 * is not under test (it is `gradedSoFar()`'s, covered by its own suite).
 */
import { fireEvent, render, screen, within } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import type { GradedSoFarResult } from '@/lib/graded-so-far';

type Mutation = { mutate: ReturnType<typeof vi.fn>; isPending: boolean; isError: boolean; error: Error | null };

const h = vi.hoisted(() => {
  const mutation = () => ({ mutate: vi.fn(), isPending: false, isError: false, error: null as Error | null });
  return {
    terms: null as unknown,
    courses: null as unknown,
    records: null as unknown,
    grades: { data: [] as unknown } as { data: unknown },
    figures: {} as Record<string, unknown>,
    figureCalls: [] as unknown[][],
    enabled: { courses: [] as boolean[], records: [] as boolean[] },
    seal: mutation(),
    reopen: mutation(),
    save: mutation(),
  };
});

vi.mock('@/lib/supabase/client', () => ({
  getSupabaseBrowserClient: () => ({ auth: { getSession: vi.fn() } }),
}));

vi.mock('@/lib/queries.archive', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@/lib/queries.archive')>();
  return {
    ...actual,
    useMyTerms: () => h.terms,
    useArchiveCourses: (o: { enabled?: boolean } = {}) => (h.enabled.courses.push(o.enabled ?? true), h.courses),
    useTermRecords: (o: { enabled?: boolean } = {}) => (h.enabled.records.push(o.enabled ?? true), h.records),
    useSealTerm: () => h.seal,
    useReopenTerm: () => h.reopen,
    useRecordOfficialGrade: () => h.save,
  };
});

vi.mock('@/lib/queries.grades', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@/lib/queries.grades')>();
  return { ...actual, useCourseGrades: () => h.grades };
});

vi.mock('@/lib/use-course-figures', () => ({
  useCourseFigures: (courses: unknown[]) => {
    h.figureCalls.push(courses);
    return { figures: h.figures, loadError: null };
  },
}));

vi.mock('next/link', () => ({
  default: ({ href, children, ...rest }: { href: string; children: React.ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}));

const { ArchiveScreen, gpaRows, REOPEN_DAYS, NOT_ENTERED, UNOFFICIAL_LINE } = await import('@/components/archive/ArchiveScreen');
const { frozenFigure, parseFrozenFigure, FIGURE_ENGINE } = await import('@/lib/term-archive');

const ok = <T,>(data: T) => ({ data, isPending: false, isError: false, isSuccess: true, error: null });
const pending = { data: undefined, isPending: true, isError: false, isSuccess: false, error: null };
const failed = (message: string) => ({ data: undefined, isPending: false, isError: true, isSuccess: false, error: new Error(message) });

const LIVE: GradedSoFarResult = {
  state: 'figure',
  percent: 91.2,
  letter: 'A-',
  pointsEarned: 456,
  pointsPossible: 500,
  countedParts: ['Homework'],
  leftOutParts: ['Final exam'],
  unlinkedColumns: [],
  asOf: '2026-12-16T15:00:00+00:00',
  rankRules: [],
};
const FROZEN: GradedSoFarResult = { ...LIVE, percent: 88.5, letter: 'B+', pointsEarned: 442.5, leftOutParts: [] };

const FALL = {
  id: 'FALL26',
  name: 'Fall 2026',
  startDate: '2026-08-31',
  endDate: '2026-12-15',
  status: 'archived',
  archiveState: 'wrapping_up',
  sealedAt: null,
  wrapUpUntil: '2027-01-31',
};
const SPRING26 = { ...FALL, id: 'SPRING26', name: 'Spring 2026', startDate: '2026-01-12', endDate: '2026-05-05', archiveState: 'sealed', sealedAt: '2026-07-02T15:00:00+00:00', wrapUpUntil: '2026-06-30' };
const SPRING27 = { ...FALL, id: 'SPRING27', name: 'Spring 2027', startDate: '2027-01-11', endDate: '2027-05-04', status: 'active', archiveState: null, wrapUpUntil: null };

const course = (id: string, termId: string, subject: string, number: string, title: string, credits: number | null = 3) => ({
  id,
  termId,
  parentCourseId: null,
  subject,
  number,
  title,
  credits,
  bound: true,
});
const COURSES = [
  course('IST323', 'FALL26', 'IST', '323', 'Intro to Information Security'),
  course('MAT221', 'FALL26', 'MAT', '221', 'Statistics', 4),
  course('IST256', 'SPRING26', 'IST', '256', 'Application Programming'),
  course('IST466', 'SPRING27', 'IST', '466', 'Capstone'),
];

const record = (termId: string, courseId: string, over: Record<string, unknown> = {}) => ({
  termId,
  courseId,
  code: courseId,
  title: courseId,
  credits: null,
  figure: null,
  bbTotal: null,
  itemCount: null,
  gradedItemCount: null,
  syncedAt: null,
  engine: null,
  officialGrade: null,
  sealedAt: null,
  ...over,
});

const gradeRow = (courseId: string, over: Record<string, unknown> = {}) => ({
  course_id: courseId,
  has_gradebook: true,
  gradebook_seen_at: '2026-12-16T15:00:00+00:00',
  has_total: true,
  total_column_id: 'total',
  total_name: 'Total',
  total_effective_score: 456,
  total_possible: 500,
  total_display_grade: 'A-',
  total_seen_at: '2026-12-16T15:00:00+00:00',
  item_count: 14,
  graded_item_count: 12,
  ...over,
});

const fall = () => screen.getByRole('article', { name: 'Fall 2026' });
const rowOf = (article: HTMLElement, code: string) => within(article).getByRole('link', { name: code }).closest('tr') as HTMLElement;
/** A totals row under a term's table, by its row header. */
const totalsOf = (article: HTMLElement, label: string) => within(article).getByRole('rowheader', { name: label }).closest('tr') as HTMLElement;
/** The text of each cell of a row, in column order. */
const cells = (row: HTMLElement) => [...row.querySelectorAll('th, td')].map((cell) => cell.textContent?.trim() ?? '');

beforeEach(() => {
  for (const m of [h.seal, h.reopen, h.save] as Mutation[]) {
    m.mutate.mockReset();
    m.isPending = false;
    m.isError = false;
    m.error = null;
  }
  h.figureCalls = [];
  h.enabled = { courses: [], records: [] };
  h.terms = ok({ notMigrated: false, terms: [SPRING27, FALL] });
  h.courses = ok(COURSES);
  h.records = ok([]);
  h.grades = { data: [gradeRow('IST323'), gradeRow('MAT221', { has_total: false, item_count: 9, graded_item_count: 9 })] };
  h.figures = { IST323: { figure: LIVE, error: null }, MAT221: { figure: { state: 'not_computable', reason: 'no_scheme' }, error: null } };
});

describe('before there is anything to show', () => {
  it('says it is loading', () => {
    h.terms = pending;
    render(<ArchiveScreen />);
    expect(screen.getByText('Loading the archive…')).toBeInTheDocument();
  });

  it('reports a failed read of the terms', () => {
    h.terms = failed('network down');
    render(<ArchiveScreen />);
    expect(screen.getByRole('alert')).toHaveTextContent('Could not load your terms: network down');
  });

  it('says what it needs when migration 280 is not applied, reads nothing more and offers nothing to press', () => {
    h.terms = ok({ notMigrated: true, terms: [] });
    render(<ArchiveScreen />);
    expect(screen.getByRole('status')).toHaveTextContent('needs migration 280');
    expect(screen.queryByRole('button')).toBeNull();
    expect(h.enabled.courses.every((on) => on === false)).toBe(true);
    expect(h.enabled.records.every((on) => on === false)).toBe(true);
  });

  it('points to Terms and courses when no term is archived', () => {
    h.terms = ok({ notMigrated: false, terms: [SPRING27] });
    render(<ArchiveScreen />);
    expect(screen.getByRole('status')).toHaveTextContent('No term is archived yet');
    expect(screen.getByRole('link', { name: 'Terms and courses' })).toHaveAttribute('href', '/onboarding');
  });

  it('reports a failed read of the records', () => {
    h.records = failed('permission denied');
    render(<ArchiveScreen />);
    expect(screen.getByRole('alert')).toHaveTextContent('Could not load the archive: permission denied');
  });
});

describe('a term that is wrapping up', () => {
  it('lists only archived terms, with the state and what happens next', () => {
    render(<ArchiveScreen />);
    expect(screen.getAllByRole('article')).toHaveLength(1);
    const article = fall();
    expect(within(article).getByText('Wrapping up')).toBeInTheDocument();
    expect(within(article).getByText('Aug 31, 2026 to Dec 15, 2026')).toBeInTheDocument();
    expect(within(article).getByText(/Still synced through Jan 31, 2027, the day Blackboard closes/)).toBeInTheDocument();
    expect(within(article).queryByText('IST 466')).toBeNull();
  });

  it('shows the live figure, what it does not cover and Blackboard\'s own total', () => {
    render(<ArchiveScreen />);
    const ist = rowOf(fall(), 'IST 323');
    // The letter beside the percentage (the same symbol is also an option of the grade picker).
    expect(within(ist).getByText('A-', { selector: 'span' })).toBeInTheDocument();
    expect(within(ist).getByText('91.2%')).toBeInTheDocument();
    expect(within(ist).getByText('Not covered: Final exam')).toBeInTheDocument();
    expect(within(ist).getByText('456 / 500 (A-)')).toBeInTheDocument();
    expect(within(ist).getByRole('link', { name: 'IST 323' })).toHaveAttribute('href', '/course/IST323');
    expect(within(fall()).getByRole('columnheader', { name: 'Graded so far' })).toBeInTheDocument();

    const mat = rowOf(fall(), 'MAT 221');
    expect(within(mat).getByText('no total shown')).toBeInTheDocument();
    expect(within(mat).queryByText(/%/)).toBeNull();
    // The live figures were asked for the term's two courses, by display id.
    expect((h.figureCalls.at(-1) as { display_id: string }[]).map((c) => c.display_id)).toEqual(['IST323', 'MAT221']);
  });

  it('says loading for a figure that has not arrived, and never prints a number for it', () => {
    h.figures = { MAT221: { figure: null, error: 'Could not load the grading rules: timeout' } };
    render(<ArchiveScreen />);
    expect(within(rowOf(fall(), 'IST 323')).getByText('loading…')).toBeInTheDocument();
    expect(within(rowOf(fall(), 'MAT 221')).getByText('could not be worked out')).toBeInTheDocument();
    expect(within(fall()).queryByText(/%/)).toBeNull();
  });

  it('seals only on the second press, with one record per course', () => {
    render(<ArchiveScreen />);
    expect(within(fall()).queryByRole('button', { name: `Sync ${REOPEN_DAYS} more days` })).toBeNull();
    fireEvent.click(within(fall()).getByRole('button', { name: 'Seal Fall 2026' }));
    expect(h.seal.mutate).not.toHaveBeenCalled();

    const confirm = within(fall()).getByRole('group', { name: 'Confirm sealing Fall 2026' });
    fireEvent.click(within(confirm).getByRole('button', { name: 'Seal the term' }));
    expect(h.seal.mutate).toHaveBeenCalledTimes(1);
    const [args] = h.seal.mutate.mock.calls[0] as [{ termId: string; records: Record<string, unknown>[] }];
    expect(args.termId).toBe('FALL26');
    expect(args.records.map((r) => r.course_id)).toEqual(['IST323', 'MAT221']);
    expect(args.records[0]).toEqual({
      course_id: 'IST323',
      figure: frozenFigure(LIVE),
      bb_total: { name: 'Total', score: 456, possible: 500, grade: 'A-', seenAt: '2026-12-16T15:00:00+00:00' },
      item_count: 14,
      graded_item_count: 12,
      synced_at: '2026-12-16T15:00:00+00:00',
      engine: FIGURE_ENGINE,
    });
    expect(args.records[1]).toMatchObject({ figure: { state: 'not_computable', reason: 'no_scheme' }, bb_total: null });
  });

  it('can be backed out of', () => {
    render(<ArchiveScreen />);
    fireEvent.click(within(fall()).getByRole('button', { name: 'Seal Fall 2026' }));
    fireEvent.click(within(fall()).getByRole('button', { name: 'Cancel' }));
    expect(within(fall()).queryByRole('group')).toBeNull();
    expect(within(fall()).getByRole('button', { name: 'Seal Fall 2026' })).toBeInTheDocument();
    expect(h.seal.mutate).not.toHaveBeenCalled();
  });

  it('will not seal while a figure is missing, and says which', () => {
    h.figures = { IST323: { figure: LIVE, error: null } };
    render(<ArchiveScreen />);
    fireEvent.click(within(fall()).getByRole('button', { name: 'Seal Fall 2026' }));
    const why = within(fall()).getByRole('list', { name: 'Why the term cannot be sealed yet' });
    expect(within(why).getByText('MAT 221: its grade figure has not loaded.')).toBeInTheDocument();
    const press = within(fall()).getByRole('button', { name: 'Seal the term' });
    expect(press).toBeDisabled();
    fireEvent.click(press);
    expect(h.seal.mutate).not.toHaveBeenCalled();
  });

  it("shows the database's refusal", () => {
    h.seal.isError = true;
    h.seal.error = new Error('seal_term: FALL26 needs a record for IST323');
    render(<ArchiveScreen />);
    expect(within(fall()).getByRole('alert')).toHaveTextContent('seal_term: FALL26 needs a record for IST323');
  });
});

describe('official grades, credits and the GPA', () => {
  it('saves a picked grade with the credits it already shows, and clears one', () => {
    h.records = ok([record('FALL26', 'IST323', { officialGrade: 'B+' })]);
    render(<ArchiveScreen />);
    const mat = within(fall()).getByRole('combobox', { name: 'Official grade for MAT 221' });
    expect(mat).toHaveValue('');
    expect(within(mat).getByRole('option', { name: NOT_ENTERED })).toBeInTheDocument();
    expect(within(mat).getAllByRole('option')).toHaveLength(21);
    fireEvent.change(mat, { target: { value: 'A-' } });
    expect(h.save.mutate).toHaveBeenLastCalledWith({ termId: 'FALL26', courseId: 'MAT221', grade: 'A-', credits: 4 });

    const ist = within(fall()).getByRole('combobox', { name: 'Official grade for IST 323' });
    expect(ist).toHaveValue('B+');
    fireEvent.change(ist, { target: { value: '' } });
    expect(h.save.mutate).toHaveBeenLastCalledWith({ termId: 'FALL26', courseId: 'IST323', grade: null, credits: 3 });
  });

  it('saves changed credits on leaving the field, keeping the grade, and ignores a value that is not credits', () => {
    h.records = ok([record('FALL26', 'IST323', { officialGrade: 'B+' })]);
    render(<ArchiveScreen />);
    const credits = within(fall()).getByRole('textbox', { name: 'Credits for IST 323' });
    expect(credits).toHaveValue('3');
    fireEvent.change(credits, { target: { value: '4' } });
    expect(h.save.mutate).not.toHaveBeenCalled();
    fireEvent.blur(credits);
    expect(h.save.mutate).toHaveBeenCalledWith({ termId: 'FALL26', courseId: 'IST323', grade: 'B+', credits: 4 });

    h.save.mutate.mockReset();
    for (const bad of ['many', '-1', '13', '3', '']) {
      fireEvent.change(credits, { target: { value: bad } });
      fireEvent.blur(credits);
    }
    expect(h.save.mutate).not.toHaveBeenCalled();
    expect(credits).toHaveValue('3');
  });

  it('reads as a transcript: course, credits, official grade, grade points, then what Blackboard showed', () => {
    render(<ArchiveScreen />);
    expect(screen.getByText(UNOFFICIAL_LINE)).toBeInTheDocument();
    expect(within(fall()).getAllByRole('columnheader').map((th) => th.textContent)).toEqual([
      'Course',
      'Credits',
      'Official grade',
      'Grade points',
      'Graded so far',
      'Blackboard total',
      'Last synced',
    ]);
  });

  it('says there is no GPA until an official grade is entered, and never fills a grade point from Blackboard', () => {
    render(<ArchiveScreen />);
    expect(cells(totalsOf(fall(), 'Fall 2026 totals'))).toEqual(['Fall 2026 totals', '', 'no GPA yet', '', '']);
    expect(within(fall()).getByText('No official grade entered yet: IST 323 and MAT 221.')).toBeInTheDocument();
    // IST 323 has a live A- at 91.2% on Blackboard; its grade points cell stays empty all the same.
    expect(rowOf(fall(), 'IST 323').querySelectorAll('td')[3].textContent).toBe('');
  });

  it('works the grade points and the GPA from official grades only, truncated', () => {
    // A- (3.667) x 3 credits = 11.001; B (3.000) x 4 credits = 12.000; 23.001 over 7 = 3.2858..., shown as 3.285.
    h.records = ok([record('FALL26', 'IST323', { officialGrade: 'A-' }), record('FALL26', 'MAT221', { officialGrade: 'B' })]);
    render(<ArchiveScreen />);
    expect(rowOf(fall(), 'IST 323').querySelectorAll('td')[3].textContent).toBe('11.001');
    expect(rowOf(fall(), 'MAT 221').querySelectorAll('td')[3].textContent).toBe('12.000');
    expect(cells(totalsOf(fall(), 'Fall 2026 totals'))).toEqual(['Fall 2026 totals', '7', 'GPA 3.285', '23.001', '']);
    // One archived term: its totals are the whole transcript's, so no second totals row.
    expect(within(fall()).queryByRole('rowheader', { name: /Cumulative/ })).toBeNull();
  });

  it('marks a GPA that does not cover every course as so far, and names what is missing', () => {
    h.records = ok([record('FALL26', 'IST323', { officialGrade: 'A-' })]);
    render(<ArchiveScreen />);
    expect(cells(totalsOf(fall(), 'Fall 2026 totals'))).toEqual(['Fall 2026 totals', '3', 'GPA 3.667, so far', '11.001', '']);
    const covers = within(fall()).getByRole('list', { name: 'What the Fall 2026 GPA covers' });
    expect(within(covers).getByText('No official grade entered yet: MAT 221.')).toBeInTheDocument();
  });

  it('shows a grade the rule leaves out as not counted, with no points', () => {
    h.records = ok([record('FALL26', 'IST323', { officialGrade: 'P' }), record('FALL26', 'MAT221', { officialGrade: 'B' })]);
    render(<ArchiveScreen />);
    expect(rowOf(fall(), 'IST 323').querySelectorAll('td')[3].textContent).toBe('not counted');
    expect(cells(totalsOf(fall(), 'Fall 2026 totals'))).toEqual(['Fall 2026 totals', '4', 'GPA 3.000', '12.000', '']);
    expect(within(fall()).getByText("Not counted by Syracuse's rule: IST 323 (P).")).toBeInTheDocument();
  });

  it('gpaRows prefers the credits on the record over the course\'s own', () => {
    const rows = gpaRows(
      [{ display_id: 'IST323', code: 'IST 323', title: 'T', credits: 3, shell_ids: ['IST323'] }],
      [record('FALL26', 'IST323', { officialGrade: 'A', credits: 1 })] as never,
      'FALL26',
    );
    expect(rows).toEqual([{ code: 'IST 323', officialGrade: 'A', credits: 1 }]);
  });
});

describe('a sealed term', () => {
  beforeEach(() => {
    h.terms = ok({ notMigrated: false, terms: [SPRING27, FALL, SPRING26] });
    h.records = ok([
      record('SPRING26', 'IST256', {
        figure: parseFrozenFigure(frozenFigure(FROZEN)),
        bbTotal: { name: 'Total', score: 442.5, possible: 500, grade: 'B+', seenAt: '2026-06-01T12:00:00+00:00' },
        syncedAt: '2026-06-01T12:00:00+00:00',
        officialGrade: 'B+',
        sealedAt: '2026-07-02T15:00:00+00:00',
      }),
      record('FALL26', 'IST323', { officialGrade: 'A' }),
      record('FALL26', 'MAT221', { officialGrade: 'A' }),
    ]);
    // A live figure exists for the sealed course too; the screen must not show it.
    h.figures = { ...h.figures, IST256: { figure: LIVE, error: null } };
  });

  const spring = () => screen.getByRole('article', { name: 'Spring 2026' });

  it('comes after the newer term and shows the frozen record, not a live figure', () => {
    render(<ArchiveScreen />);
    expect(screen.getAllByRole('article').map((a) => a.getAttribute('aria-label'))).toEqual(['Fall 2026', 'Spring 2026']);
    const article = spring();
    expect(within(article).getByText('Sealed')).toBeInTheDocument();
    expect(within(article).getByText(/Sealed on Jul 2, 2026\./)).toBeInTheDocument();
    expect(within(article).getByRole('columnheader', { name: 'Graded so far (frozen)' })).toBeInTheDocument();
    const row = rowOf(article, 'IST 256');
    expect(within(row).getByText('88.5%')).toBeInTheDocument();
    expect(within(row).getByText('442.5 / 500 (B+)')).toBeInTheDocument();
    expect(within(row).queryByText('91.2%')).toBeNull();
    // A past term's dates carry their year.
    expect(within(row).getByText('Jun 1, 2026')).toBeInTheDocument();
  });

  it('says no record where a sealed course has none, instead of a figure', () => {
    h.records = ok([]);
    render(<ArchiveScreen />);
    expect(within(rowOf(spring(), 'IST 256')).getByText('no record')).toBeInTheDocument();
  });

  it('cannot be sealed again, still takes an official grade, and reopens on the second press', () => {
    render(<ArchiveScreen />);
    const article = spring();
    expect(within(article).queryByRole('button', { name: /^Seal/ })).toBeNull();
    fireEvent.change(within(article).getByRole('combobox', { name: 'Official grade for IST 256' }), { target: { value: 'A' } });
    expect(h.save.mutate).toHaveBeenCalledWith({ termId: 'SPRING26', courseId: 'IST256', grade: 'A', credits: 3 });

    fireEvent.click(within(article).getByRole('button', { name: `Sync ${REOPEN_DAYS} more days` }));
    expect(h.reopen.mutate).not.toHaveBeenCalled();
    const confirm = within(article).getByRole('group', { name: 'Confirm syncing Spring 2026 again' });
    expect(confirm).toHaveTextContent('is no longer sealed');
    fireEvent.click(within(confirm).getByRole('button', { name: 'Sync it again' }));
    expect(h.reopen.mutate).toHaveBeenCalledTimes(1);
    expect(h.reopen.mutate.mock.calls[0][0]).toEqual({ termId: 'SPRING26', days: REOPEN_DAYS });
  });

  it('carries running totals through each term and a cumulative GPA on top', () => {
    // Spring 2026: B+ (3.333) x 3 = 9.999. Fall 2026: A x 3 + A x 4 = 28.000.
    // Through Fall: 37.999 over 10 credits = 3.7999, shown as 3.799.
    render(<ArchiveScreen />);
    expect(cells(totalsOf(spring(), 'Spring 2026 totals'))).toEqual(['Spring 2026 totals', '3', 'GPA 3.333', '9.999', '']);
    expect(cells(totalsOf(spring(), 'Cumulative through Spring 2026'))).toEqual(['Cumulative through Spring 2026', '3', 'GPA 3.333', '9.999', '']);
    expect(cells(totalsOf(fall(), 'Fall 2026 totals'))).toEqual(['Fall 2026 totals', '7', 'GPA 4.000', '28.000', '']);
    expect(cells(totalsOf(fall(), 'Cumulative through Fall 2026'))).toEqual(['Cumulative through Fall 2026', '10', 'GPA 3.799', '37.999', '']);

    const across = screen.getByRole('region', { name: 'Across archived terms' });
    expect(within(across).getByText('Cumulative GPA, 2 archived terms')).toBeInTheDocument();
    expect(within(across).getByText('3.799')).toBeInTheDocument();
    expect(screen.getByText(/anything earlier or transferred is not/)).toBeInTheDocument();
  });

  it('shows no cross-term GPA for a single archived term', () => {
    h.terms = ok({ notMigrated: false, terms: [SPRING27, FALL] });
    render(<ArchiveScreen />);
    expect(screen.queryByRole('region', { name: 'Across archived terms' })).toBeNull();
  });
});

describe('a term whose window has passed', () => {
  it('offers both sealing and more days of syncing', () => {
    h.terms = ok({ notMigrated: false, terms: [{ ...FALL, archiveState: 'ready_to_seal' }] });
    render(<ArchiveScreen />);
    expect(within(fall()).getByText('Ready to seal')).toBeInTheDocument();
    expect(within(fall()).getByRole('button', { name: 'Seal Fall 2026' })).toBeInTheDocument();
    fireEvent.click(within(fall()).getByRole('button', { name: `Sync ${REOPEN_DAYS} more days` }));
    const confirm = within(fall()).getByRole('group', { name: 'Confirm syncing Fall 2026 again' });
    expect(confirm).not.toHaveTextContent('is no longer sealed');
  });
});
