/**
 * Phase 32: the narrowing seam (`current-courses.ts`). The reads are stubs.
 *
 * The rule under test is the safe side: nothing is hidden unless a term is KNOWN to be archived and
 * its courses are KNOWN. A slow or failed read never drops a current course.
 */
import { renderHook } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

const h = vi.hoisted(() => ({
  terms: { data: undefined } as { data: unknown },
  courses: { data: undefined } as { data: unknown },
  coursesEnabled: [] as boolean[],
  display: { data: undefined, isPending: true } as { data: unknown; isPending: boolean },
  all: { data: undefined, isPending: true } as { data: unknown; isPending: boolean },
}));

vi.mock('@/lib/queries.archive', () => ({
  useMyTerms: () => h.terms,
  useArchiveCourses: (options: { enabled?: boolean } = {}) => {
    h.coursesEnabled.push(options.enabled ?? true);
    return h.courses;
  },
}));
vi.mock('@/lib/queries.today', () => ({ useCourseDisplay: () => h.display }));
vi.mock('@/lib/queries', () => ({ useCourses: () => h.all }));

const { useArchivedShellIds, useCurrentCourseDisplay, useCurrentCourses } = await import('@/lib/current-courses');

const FALL = { id: 'FALL26', status: 'archived' };
const SPRING = { id: 'SPRING27', status: 'active' };
const COURSES = [
  { id: 'IST323', termId: 'FALL26' },
  { id: 'IST323-LAB', termId: 'FALL26' },
  { id: 'IST466', termId: 'SPRING27' },
];
const DISPLAYS = [
  { display_id: 'IST323', shell_ids: ['IST323', 'IST323-LAB'] },
  { display_id: 'IST466', shell_ids: ['IST466'] },
];

beforeEach(() => {
  h.terms = { data: undefined };
  h.courses = { data: undefined };
  h.coursesEnabled = [];
  h.display = { data: DISPLAYS, isPending: false };
  h.all = { data: COURSES.map((course) => ({ id: course.id, term_id: course.termId })), isPending: false };
});

describe('useArchivedShellIds', () => {
  it('hides nothing while the terms are loading, and does not ask for the courses', () => {
    const { result } = renderHook(() => useArchivedShellIds());
    expect(result.current.size).toBe(0);
    expect(h.coursesEnabled).toEqual([false]);
  });

  it('hides nothing when migration 280 is not applied', () => {
    h.terms = { data: { notMigrated: true, terms: [] } };
    const { result } = renderHook(() => useArchivedShellIds());
    expect(result.current.size).toBe(0);
    expect(h.coursesEnabled).toEqual([false]);
  });

  it('hides nothing when no term is archived', () => {
    h.terms = { data: { notMigrated: false, terms: [SPRING, { id: 'FALL27', status: 'planned' }] } };
    h.courses = { data: COURSES };
    const { result } = renderHook(() => useArchivedShellIds());
    expect(result.current.size).toBe(0);
    expect(h.coursesEnabled).toEqual([false]);
  });

  it('hides nothing while the courses of an archived term are still loading', () => {
    h.terms = { data: { notMigrated: false, terms: [FALL, SPRING] } };
    const { result } = renderHook(() => useArchivedShellIds());
    expect(result.current.size).toBe(0);
    expect(h.coursesEnabled).toEqual([true]);
  });

  it('names the shells of the archived term, as one Set across renders', () => {
    h.terms = { data: { notMigrated: false, terms: [FALL, SPRING] } };
    h.courses = { data: COURSES };
    const { result, rerender } = renderHook(() => useArchivedShellIds());
    expect([...result.current].sort()).toEqual(['IST323', 'IST323-LAB']);
    const first = result.current;
    rerender();
    expect(result.current).toBe(first);
  });
});

describe('useCurrentCourseDisplay', () => {
  it("is useCourseDisplay's own result when nothing is archived", () => {
    h.terms = { data: { notMigrated: false, terms: [SPRING] } };
    const { result } = renderHook(() => useCurrentCourseDisplay());
    expect(result.current).toBe(h.display);
  });

  it('passes a pending read through untouched', () => {
    h.terms = { data: { notMigrated: false, terms: [FALL, SPRING] } };
    h.courses = { data: COURSES };
    h.display = { data: undefined, isPending: true };
    const { result } = renderHook(() => useCurrentCourseDisplay());
    expect(result.current).toBe(h.display);
  });

  it('takes the archived term out of data and keeps the rest of the result', () => {
    h.terms = { data: { notMigrated: false, terms: [FALL, SPRING] } };
    h.courses = { data: COURSES };
    const { result, rerender } = renderHook(() => useCurrentCourseDisplay());
    expect(result.current.data).toEqual([DISPLAYS[1]]);
    expect(result.current.isPending).toBe(false);
    const first = result.current.data;
    rerender();
    expect(result.current.data).toBe(first);
  });
});

describe('useCurrentCourses', () => {
  it("is useCourses' own result when nothing is archived or the read is pending", () => {
    h.terms = { data: { notMigrated: false, terms: [SPRING] } };
    expect(renderHook(() => useCurrentCourses()).result.current).toBe(h.all);

    h.terms = { data: { notMigrated: false, terms: [FALL, SPRING] } };
    h.courses = { data: COURSES };
    h.all = { data: undefined, isPending: true };
    expect(renderHook(() => useCurrentCourses()).result.current).toBe(h.all);
  });

  it('takes every shell of the archived term out of the list', () => {
    h.terms = { data: { notMigrated: false, terms: [FALL, SPRING] } };
    h.courses = { data: COURSES };
    const { result } = renderHook(() => useCurrentCourses());
    expect(result.current.data).toEqual([{ id: 'IST466', term_id: 'SPRING27' }]);
  });
});
