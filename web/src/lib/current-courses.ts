'use client';

/**
 * bb2dash: which courses are current (Phase 32, brief 132).
 *
 * A term the account has archived is hidden everywhere except the Archive (Stack's answer to brief
 * 132, question 4, 2026-12-17): Today, the Planner, Grades, the materials browser, the search panel
 * and the Workspace's course, file and example pickers list current courses only. The Archive links
 * to each old course's own page, which still opens and says the course is archived.
 *
 * The three hooks here are the whole seam. Hidden means "a shell of a term whose enrollment reads
 * archived"; while the reads are in flight, when one failed, when migration 280 is not applied and
 * when no term is archived, NOTHING is hidden. That is the safe side: a current course is never
 * dropped because a read was slow, and the screens behave exactly as they did before this phase.
 */

import { useMemo } from 'react';

import { useCourses } from './queries';
import { useArchiveCourses, useMyTerms } from './queries.archive';
import { useCourseDisplay } from './queries.today';
import { archivedShellIds, dropArchivedCourses, narrowToCurrent } from './term-archive';

const NOTHING_ARCHIVED: ReadonlySet<string> = new Set();

/** The shells of the terms this account has archived, as a Set that keeps its identity between renders. */
export function useArchivedShellIds(): ReadonlySet<string> {
  const terms = useMyTerms();
  const hasArchived = terms.data?.terms.some((term) => term.status === 'archived') ?? false;
  // The course read is only worth making when some term is archived.
  const courses = useArchiveCourses({ enabled: hasArchived });
  return useMemo(() => {
    if (!hasArchived || !terms.data || !courses.data) return NOTHING_ARCHIVED;
    const ids = archivedShellIds(courses.data, terms.data.terms);
    return ids.length === 0 ? NOTHING_ARCHIVED : new Set(ids);
  }, [hasArchived, terms.data, courses.data]);
}

/**
 * `useCourseDisplay()` for the screens about the present: the same query result, with the display
 * courses of archived terms taken out of `data`. With nothing archived it is `useCourseDisplay()`'s
 * own result, untouched.
 */
export function useCurrentCourseDisplay(): ReturnType<typeof useCourseDisplay> {
  const all = useCourseDisplay();
  const archived = useArchivedShellIds();
  const data = useMemo(
    () => (all.data === undefined || archived.size === 0 ? all.data : narrowToCurrent(all.data, archived)),
    [all.data, archived],
  );
  if (data === all.data) return all;
  return { ...all, data } as ReturnType<typeof useCourseDisplay>;
}

/**
 * `useCourses()` for the pickers and lists: the same query result with the shells of archived terms
 * taken out of `data`. With nothing archived it is `useCourses()`'s own result, untouched.
 */
export function useCurrentCourses(): ReturnType<typeof useCourses> {
  const all = useCourses();
  const archived = useArchivedShellIds();
  const data = useMemo(
    () => (all.data === undefined || archived.size === 0 ? all.data : dropArchivedCourses(all.data, archived)),
    [all.data, archived],
  );
  if (data === all.data) return all;
  return { ...all, data } as ReturnType<typeof useCourses>;
}
