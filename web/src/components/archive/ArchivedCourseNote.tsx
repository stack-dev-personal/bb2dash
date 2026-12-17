'use client';

/**
 * The line a course page shows when the course's term is archived (Phase 32, brief 132).
 *
 * An archived term is hidden everywhere except the Archive, and the Archive links to each course's
 * own page. So anyone reading that page came from the Archive (or an old link), and the page says
 * where the course stands and how to get back. Nothing shows for a current course, while the reads
 * are in flight, or before migration 280.
 */

import Link from 'next/link';

import { useArchivedShellIds } from '@/lib/current-courses';
import styles from './ArchivedCourseNote.module.css';

export const ARCHIVED_COURSE_LINE = 'This course belongs to an archived term. It no longer shows on Today, the Planner, Grades, Materials or search.';

export function ArchivedCourseNote({ courseId }: { courseId: string }) {
  const archived = useArchivedShellIds();
  if (!archived.has(courseId)) return null;
  return (
    <p className={styles.note} role="note">
      {ARCHIVED_COURSE_LINE} <Link href="/archive">Back to the Archive</Link>
    </p>
  );
}
