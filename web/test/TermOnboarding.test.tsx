/**
 * Phase 27: /onboarding. The query hooks are stubs; nothing here reaches Supabase.
 */
import { fireEvent, render, screen, within } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

const h = vi.hoisted(() => ({
  terms: null as unknown,
  courses: {} as Record<string, unknown>,
  save: { mutate: vi.fn(), isPending: false, isError: false, error: null },
  activate: { mutate: vi.fn(), isPending: false, isError: false, error: null },
  withdraw: { mutate: vi.fn(), isPending: false, isError: false, error: null },
  end: { mutate: vi.fn(), isPending: false, isError: false, error: null },
  archive: { data: undefined } as unknown,
}));

vi.mock('@/lib/supabase/client', () => ({
  getSupabaseBrowserClient: () => ({ auth: { getSession: vi.fn() } }),
}));

vi.mock('@/lib/queries.terms', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@/lib/queries.terms')>();
  return {
    ...actual,
    useTerms: () => h.terms,
    useTermCourses: (id: string | null) => h.courses[id ?? ''],
    useSaveTermAndCourses: () => h.save,
    useActivateTerm: () => h.activate,
    useWithdrawCourse: () => h.withdraw,
  };
});

// Phase 32: the archive's reads and its one write on this screen. `archive` is null in the Phase 27
// tests (280 not applied), so those see the screen exactly as Phase 27 built it.
vi.mock('@/lib/queries.archive', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@/lib/queries.archive')>();
  return { ...actual, useMyTerms: () => h.archive, useArchiveTerm: () => h.end };
});
vi.mock('next/link', () => ({
  default: ({ href, children, ...rest }: { href: string; children: React.ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}));

const { TermOnboarding, rowProblem, courseStatus } = await import('@/components/onboarding/TermOnboarding');

const ok = <T,>(data: T) => ({ data, isPending: false, isError: false, isSuccess: true, error: null });

const FALL = { id: 'FALL26', name: 'Fall 2026', startDate: '2026-08-24', endDate: '2026-12-15', status: 'active', bbTermName: 'Fall 2026', datesEstimated: false };
const SPRING = { id: 'SPRING27', name: 'Spring 2027', startDate: '2027-01-12', endDate: '2027-05-08', status: 'planned', bbTermName: 'Spring 2027', datesEstimated: true };

beforeEach(() => {
  h.save.mutate.mockReset();
  h.activate.mutate.mockReset();
  h.withdraw.mutate.mockReset();
  h.end.mutate.mockReset();
  h.archive = { data: { notMigrated: true, terms: [] } };
  h.terms = ok({ notMigrated: false, terms: [FALL, SPRING] });
  h.courses = {
    FALL26: ok([{ id: 'IST.323', subject: 'IST', number: '323', section: 'M002', title: 'Intro to Cybersecurity', kind: 'lecture', credits: 3, scheduleText: null, provisioning: 'bound', boundAt: null, bbAccess: 'open' }]),
    SPRING27: ok([{ id: 'IST.445', subject: 'IST', number: '445', section: 'M001', title: 'Managing IT Projects', kind: 'lecture', credits: 3, scheduleText: 'MoWe 9:30AM - 10:50AM', provisioning: 'expected', boundAt: null, bbAccess: null }]),
  };
});

describe('TermOnboarding', () => {
  it('says plainly when migration 230 is not applied, and offers nothing to press', () => {
    h.terms = ok({ notMigrated: true, terms: [] });
    render(<TermOnboarding />);
    expect(screen.getByRole('status')).toHaveTextContent(/migration 230/);
    expect(screen.queryByRole('button')).toBeNull();
  });

  it('lists each term with its courses and whether Blackboard has them', () => {
    render(<TermOnboarding />);
    const spring = screen.getByRole('article', { name: 'Spring 2027' });
    expect(within(spring).getByText('Waiting for Blackboard')).toBeInTheDocument();
    expect(within(spring).getByText(/estimated: found on Blackboard/)).toBeInTheDocument();
    expect(within(screen.getByRole('article', { name: 'Fall 2026' })).queryByText(/estimated/)).toBeNull();
    expect(within(screen.getByRole('article', { name: 'Fall 2026' })).getByText('On Blackboard')).toBeInTheDocument();
    fireEvent.click(within(spring).getByRole('button', { name: 'Remove IST 445 M001' }));
    expect(h.withdraw.mutate).toHaveBeenCalledWith('IST.445');
  });

  it('asks before a rollover, naming the term it archives', () => {
    render(<TermOnboarding />);
    const spring = screen.getByRole('article', { name: 'Spring 2027' });
    fireEvent.click(within(spring).getByRole('button', { name: 'Make Spring 2027 the active term' }));
    expect(h.activate.mutate).not.toHaveBeenCalled();
    expect(within(spring).getByRole('group', { name: 'Confirm the rollover' })).toHaveTextContent(/Fall 2026 will be archived/);
    fireEvent.click(within(spring).getByRole('button', { name: 'Make it active' }));
    expect(h.activate.mutate).toHaveBeenCalledWith('SPRING27', expect.anything());
  });

  it('reads a pasted schedule into editable rows, fills the dates, and saves term and courses', () => {
    render(<TermOnboarding />);
    fireEvent.change(screen.getByLabelText('Term name, as Blackboard shows it'), { target: { value: 'Summer 2027' } });
    expect(screen.getByLabelText('Code in course names')).toHaveValue('SUMMER27');
    fireEvent.change(screen.getByLabelText(/Paste your class schedule/), {
      target: { value: 'IST 445 - Managing IT Projects\nEnrolled 3.00 Graded\n31234  M001  Lecture  MoWe 9:30AM - 10:50AM  Hinds Hall 117  Jane Doe  05/24/2027 - 06/30/2027' },
    });
    fireEvent.click(screen.getByRole('button', { name: 'Read schedule' }));
    expect(screen.getByLabelText('First day')).toHaveValue('2027-05-24');
    expect(screen.getByLabelText('Last day (finals included)')).toHaveValue('2027-06-30');
    expect(screen.getByLabelText('Title')).toHaveValue('Managing IT Projects');

    fireEvent.click(screen.getByRole('button', { name: 'Save term and courses' }));
    expect(h.save.mutate).toHaveBeenCalledTimes(1);
    const [arg] = h.save.mutate.mock.calls[0]!;
    expect(arg.term).toEqual({ code: 'SUMMER27', name: 'Summer 2027', start: '2027-05-24', end: '2027-06-30' });
    expect(arg.courses).toEqual([
      { subject: 'IST', number: '445', section: 'M001', title: 'Managing IT Projects', kind: 'lecture', credits: 3, schedule: 'MoWe 9:30AM - 10:50AM, Hinds Hall 117', location: 'Hinds Hall 117' },
    ]);
  });

  it('will not save a row the database would refuse', () => {
    render(<TermOnboarding />);
    fireEvent.change(screen.getByLabelText('Term name, as Blackboard shows it'), { target: { value: 'Summer 2027' } });
    fireEvent.change(screen.getByLabelText('First day'), { target: { value: '2027-05-24' } });
    fireEvent.change(screen.getByLabelText('Last day (finals included)'), { target: { value: '2027-06-30' } });
    fireEvent.click(screen.getByRole('button', { name: 'Add a row by hand' }));
    expect(screen.getByRole('button', { name: 'Save term and courses' })).toBeDisabled();
    expect(screen.getByText('Needs subject like IST')).toBeInTheDocument();
  });
});

describe('rowProblem', () => {
  const good = { subject: 'IST', number: '445', section: 'M001', title: 'X', kind: 'lecture' as const, credits: null, location: null, schedule: null };
  it('passes a good row and names the first fault of a bad one', () => {
    expect(rowProblem(good)).toBeNull();
    expect(rowProblem({ ...good, number: '44' })).toBe('number like 445');
    expect(rowProblem({ ...good, section: 'M-01' })).toBe('section like M001');
    expect(rowProblem({ ...good, title: ' ' })).toBe('a title');
  });
});

describe('courseStatus (231)', () => {
  it('reads each place a course can stand on Blackboard', () => {
    expect(courseStatus({ provisioning: 'expected', bbAccess: null })).toBe('Waiting for Blackboard');
    expect(courseStatus({ provisioning: 'bound', bbAccess: 'locked' })).toBe('Locked on Blackboard');
    expect(courseStatus({ provisioning: 'bound', bbAccess: 'open' })).toBe('On Blackboard');
    // Not said yet (before 231, or before a crawl reached it): a bound course is on Blackboard.
    expect(courseStatus({ provisioning: 'bound', bbAccess: null })).toBe('On Blackboard');
  });
});

describe('TermOnboarding with the archive (Phase 32, migration 280)', () => {
  const archiveTerm = (id: string, name: string, status: string, archiveState: string | null) => ({
    id, name, startDate: '2026-08-24', endDate: '2026-12-15', status, archiveState, sealedAt: null, wrapUpUntil: archiveState ? '2027-01-31' : null,
  });

  it('offers neither End nor an Archive link before 280 is applied', () => {
    render(<TermOnboarding />);
    expect(screen.queryByRole('button', { name: 'End Fall 2026' })).toBeNull();
    expect(screen.queryByRole('link', { name: /Archive/ })).toBeNull();
  });

  it('ends the active term only after a second press, and says it keeps syncing', () => {
    h.archive = { data: { notMigrated: false, terms: [archiveTerm('FALL26', 'Fall 2026', 'active', null)] } };
    render(<TermOnboarding />);
    const fall = screen.getByRole('article', { name: 'Fall 2026' });
    fireEvent.click(within(fall).getByRole('button', { name: 'End Fall 2026' }));
    expect(h.end.mutate).not.toHaveBeenCalled();
    const confirm = within(fall).getByRole('group', { name: 'Confirm ending Fall 2026' });
    expect(confirm).toHaveTextContent(/keeps syncing until Blackboard closes its courses or you seal it/);
    fireEvent.click(within(confirm).getByRole('button', { name: 'End the term' }));
    expect(h.end.mutate).toHaveBeenCalledWith('FALL26', expect.anything());
  });

  it('tells the rollover what 280 changed: the old term keeps syncing', () => {
    h.archive = { data: { notMigrated: false, terms: [archiveTerm('FALL26', 'Fall 2026', 'active', null)] } };
    render(<TermOnboarding />);
    const spring = screen.getByRole('article', { name: 'Spring 2027' });
    fireEvent.click(within(spring).getByRole('button', { name: 'Make Spring 2027 the active term' }));
    expect(within(spring).getByRole('group', { name: 'Confirm the rollover' })).toHaveTextContent(
      /Fall 2026 moves to the Archive.*keeps syncing until Blackboard closes its courses or you seal it/,
    );
  });

  it('labels an archived term by where it stands and links to the Archive', () => {
    h.terms = ok({ notMigrated: false, terms: [{ ...FALL, status: 'archived' }, { ...SPRING, status: 'active' }] });
    h.archive = {
      data: {
        notMigrated: false,
        terms: [archiveTerm('FALL26', 'Fall 2026', 'archived', 'wrapping_up'), archiveTerm('SPRING27', 'Spring 2027', 'active', null)],
      },
    };
    render(<TermOnboarding />);
    const fall = screen.getByRole('article', { name: 'Fall 2026' });
    expect(within(fall).getByText('Wrapping up')).toBeInTheDocument();
    expect(within(fall).getByRole('link', { name: 'Open Fall 2026 in the Archive' })).toHaveAttribute('href', '/archive');
    expect(within(fall).queryByRole('button', { name: 'End Fall 2026' })).toBeNull();
  });
});
