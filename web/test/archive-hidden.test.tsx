/**
 * Phase 32: an archived term is hidden everywhere except the Archive (Stack's answer to brief 132,
 * question 4). The seam itself is `current-courses.test.tsx`; this file checks that each list and
 * picker READS the seam: every screen here is handed two courses by its own query, the seam says
 * one of them belongs to an archived term, and only the other may show.
 */
import { act, fireEvent, render, screen, within } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

import type { SearchMode } from '@/lib/queries.search';
import { makeResponse, makeResult } from './factories';

const course = (id: string, subject: string, number: string, title: string, term: string) => ({
  id,
  subject,
  number,
  section: 'M001',
  title_short: title,
  title_bb: title,
  kind: 'lecture',
  location: null,
  bb_url: null,
  term_id: term,
});
const OLD = course('IST.323', 'IST', '323', 'Intro to Cybersecurity', 'FALL26');
const NOW = course('IST.466', 'IST', '466', 'Capstone', 'SPRING27');

const file = (id: number, courseId: string, name: string) => ({
  id,
  course_id: courseId,
  file_name: name,
  bucket: 'lecture_slides',
  mime_type: 'application/pdf',
  bytes: 1024,
  storage_path: `${courseId}/${name}`,
  source_url: null,
  local_path: null,
  reading_id: null,
  session_id: null,
  week_no: 1,
  notes: null,
  path: `${courseId}/${name}`,
});
const FILES = [file(1, 'IST.323', 'Old lecture.pdf'), file(2, 'IST.466', 'Capstone brief.pdf')];

const DISPLAYS = [
  { display_id: 'IST.323', code: 'IST 323', shell_ids: ['IST.323'] },
  { display_id: 'IST.466', code: 'IST 466', shell_ids: ['IST.466'] },
];

const h = vi.hoisted(() => ({ archived: new Set<string>() }));

vi.mock('next/navigation', () => ({ useRouter: () => ({ push: vi.fn() }) }));
vi.mock('next/link', () => ({
  default: ({ href, children, ...rest }: { href: string; children: React.ReactNode }) => (
    <a href={href} {...rest}>
      {children}
    </a>
  ),
}));
vi.mock('@/lib/supabase/client', () => ({
  getSupabaseBrowserClient: () => ({ auth: { getSession: vi.fn() } }),
}));

// The archive's reads, answered so that the REAL seam (`current-courses.ts`) does the narrowing.
vi.mock('@/lib/queries.archive', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@/lib/queries.archive')>();
  return {
    ...actual,
    useMyTerms: () => ({
      data: {
        notMigrated: false,
        terms: [
          { id: 'FALL26', status: h.archived.size > 0 ? 'archived' : 'active' },
          { id: 'SPRING27', status: 'active' },
        ],
      },
    }),
    useArchiveCourses: () => ({
      data: [
        { id: 'IST.323', termId: 'FALL26' },
        { id: 'IST.466', termId: 'SPRING27' },
      ],
    }),
  };
});
vi.mock('@/lib/queries', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@/lib/queries')>();
  return { ...actual, useCourses: () => ({ data: [OLD, NOW], isPending: false, isError: false, error: null }) };
});
vi.mock('@/lib/queries.today', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@/lib/queries.today')>();
  return { ...actual, useCourseDisplay: () => ({ data: DISPLAYS, isPending: false, isError: false, error: null }) };
});
vi.mock('@/lib/queries.materials', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@/lib/queries.materials')>();
  return {
    ...actual,
    useCurrentFiles: () => ({ data: FILES, isPending: false, error: null }),
    useReadings: () => ({ data: [], isPending: false, error: null }),
    useCourseSyllabi: () => ({ data: [], isPending: false, error: null }),
  };
});
vi.mock('@/lib/queries.search', async (importOriginal) => {
  const actual = await importOriginal<typeof import('@/lib/queries.search')>();
  const answer = makeResponse({
    results: [
      makeResult({ file_id: 1, text_id: 11, course_id: 'IST.323', file_name: 'Old lecture.pdf' }),
      makeResult({ file_id: 2, text_id: 12, course_id: 'IST.466', file_name: 'Capstone brief.pdf' }),
    ],
  });
  return {
    ...actual,
    useSearch: (params: { q: string; mode: SearchMode }) => {
      const enabled = params.q.length >= 2;
      return { data: enabled ? answer : undefined, isPending: false, isSuccess: enabled, isError: false, isFetching: false, error: null };
    },
  };
});
vi.mock('@/lib/use-hydrated', () => ({ useHydrated: () => true }));

const { MaterialsBrowser } = await import('@/app/(app)/materials/MaterialsBrowser');
const { NavSearch } = await import('@/components/shell/NavSearch');
const { CourseField } = await import('@/components/planner/PlannerEventFormFields');
const { CourseMenu } = await import('@/components/workspace/CourseMenu');
const { MaterialPicker } = await import('@/components/workspace/MaterialPicker');
const { ArchivedCourseNote, ARCHIVED_COURSE_LINE } = await import('@/components/archive/ArchivedCourseNote');

beforeEach(() => {
  h.archived = new Set(['FALL26']);
});

async function search(text: string) {
  vi.useFakeTimers();
  try {
    render(<NavSearch />);
    fireEvent.click(screen.getByRole('button', { name: /search/i }));
    fireEvent.change(screen.getByRole('combobox'), { target: { value: text } });
    await act(async () => {
      await vi.advanceTimersByTimeAsync(400);
    });
  } finally {
    vi.useRealTimers();
  }
}

describe('with Fall 2026 archived', () => {
  it('the materials browser lists the current course only', () => {
    render(<MaterialsBrowser />);
    expect(screen.getByText('Capstone brief.pdf')).toBeInTheDocument();
    expect(screen.queryByText('Old lecture.pdf')).toBeNull();
    expect(screen.queryByText('Intro to Cybersecurity')).toBeNull();
  });

  it('search drops the old course from its filter and its results', async () => {
    await search('lecture');
    const list = screen.getByRole('listbox');
    expect(within(list).getByText('Capstone brief.pdf')).toBeInTheDocument();
    expect(within(list).queryByText('Old lecture.pdf')).toBeNull();
    const filter = screen.getByLabelText('Filter by course');
    expect(within(filter).getAllByRole('option').map((o) => o.textContent)).toEqual(['All courses', 'IST 466 · Capstone']);
  });

  it("the planner's course field offers the current course, and still shows an old pick it is handed", () => {
    const { rerender } = render(<CourseField value="" onChange={() => {}} />);
    expect(screen.getAllByRole('option').map((o) => o.textContent)).toEqual(['No course', 'IST 466 · Capstone']);
    rerender(<CourseField value="IST.323" onChange={() => {}} />);
    expect(screen.getByRole('combobox')).toHaveValue('IST.323');
  });

  it("the Workspace's course menu and file picker offer the current course only", () => {
    render(<CourseMenu course={null} onPick={() => {}} disabled={false} />);
    fireEvent.click(screen.getByRole('button'));
    expect(screen.getAllByRole('menuitemradio').map((item) => item.textContent)).toEqual(['All courses', 'IST 466']);

    render(<MaterialPicker attachedIds={[]} full={false} onPick={() => {}} onClose={() => {}} />);
    expect(screen.getByText('Capstone brief.pdf')).toBeInTheDocument();
    expect(screen.queryByText('Old lecture.pdf')).toBeNull();
  });

  it('an old course page says it is archived and links back; a current one says nothing', () => {
    const { unmount } = render(<ArchivedCourseNote courseId="IST.323" />);
    expect(screen.getByRole('note')).toHaveTextContent(ARCHIVED_COURSE_LINE);
    expect(screen.getByRole('link', { name: 'Back to the Archive' })).toHaveAttribute('href', '/archive');
    unmount();
    render(<ArchivedCourseNote courseId="IST.466" />);
    expect(screen.queryByRole('note')).toBeNull();
  });
});

describe('with nothing archived', () => {
  beforeEach(() => {
    h.archived = new Set();
  });

  it('every list keeps both courses', async () => {
    const { unmount } = render(<MaterialsBrowser />);
    expect(screen.getByText('Old lecture.pdf')).toBeInTheDocument();
    expect(screen.getByText('Capstone brief.pdf')).toBeInTheDocument();
    unmount();

    await search('lecture');
    const list = screen.getByRole('listbox');
    expect(within(list).getByText('Old lecture.pdf')).toBeInTheDocument();
    expect(within(list).getByText('Capstone brief.pdf')).toBeInTheDocument();
  });
});
