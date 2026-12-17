'use client';

import Link from 'next/link';
import { usePathname } from 'next/navigation';
import { useCallback, useEffect, useRef } from 'react';
import { courseCode, courseKindLabel, useActiveTermIds, useCourses, type CourseSummary } from '@/lib/queries';
import { SIDEBAR_ID } from '@/lib/sidebar-preference';
import { Mark } from './icons';
import { useSidebar } from './SidebarProvider';
import styles from './CourseSidebar.module.css';

/**
 * The course rail — what the ☰ pop-down used to be (GUI decision 1c), folded
 * into a sidebar so the main column can fill the rest of the width instead of
 * stopping at `--content-max` and leaving dead space on the right.
 *
 * Two presentations, one component. At `SIDEBAR_BREAKPOINT` and up the rail is
 * in flow and pushes the content; below it the wrapper turns into a fixed
 * drawer with a scrim. Which side it sits on is `--sidebar-side` (globals.css)
 * in both modes — the wrapper, the rail and its hairline all read that token.
 */

/** True when the route is this course's page or anything under it. */
export function isCurrentCourse(pathname: string, courseId: string): boolean {
  const base = `/course/${encodeURIComponent(courseId)}`;
  return pathname === base || pathname.startsWith(`${base}/`);
}

export function CourseSidebar() {
  const pathname = usePathname();
  const { open, overlay, close, closeForNavigation, toggleRef } = useSidebar();
  const panelRef = useRef<HTMLElement | null>(null);
  const coursesQuery = useCourses();
  const activeTerm = useActiveTermIds();
  /** The route this component last saw, so a mount is not read as a move. */
  const lastPathname = useRef(pathname);

  /** Close and hand focus back to the control that opened it. */
  const dismiss = useCallback(() => {
    close();
    toggleRef.current?.focus();
  }, [close, toggleRef]);

  // Drawer behaviour only: focus moves in on open, Escape closes.
  useEffect(() => {
    if (!overlay || !open) return;
    panelRef.current?.focus();

    function onKeyDown(event: KeyboardEvent) {
      if (event.key === 'Escape') dismiss();
    }
    document.addEventListener('keydown', onKeyDown);
    return () => document.removeEventListener('keydown', onKeyDown);
  }, [overlay, open, dismiss]);

  /**
   * H-6 (P-home-9, Stack's answer 10): navigating gets the rail out of the way
   * of the page it just opened — in flow as well as over it, since Stack asked
   * for exactly that when he opens a course from the rail.
   *
   * Two things this must not do. It must not fire on mount: landing on a route
   * is not moving between them, and closing there would mean the rail never
   * showed on a cold load. And it must not remember the close — hence
   * `closeForNavigation` rather than `close`. The overlay branch used to use
   * `close()`, so tapping a course on a phone quietly wrote 'closed' and the
   * rail stayed down on every later visit.
   */
  useEffect(() => {
    if (lastPathname.current === pathname) return;
    lastPathname.current = pathname;
    if (open) closeForNavigation();
    // `open` is read, not depended on: this must run when the ROUTE moves and
    // at no other time.
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pathname]);

  // Phase 27: after a rollover the rail lists the active term only. Until the active term is known,
  // or when nothing can say (230 not applied, or the read failed), it lists every course, as before.
  const courses = railCourses(coursesQuery.data, activeTerm.data);

  return (
    <div className={styles.wrap}>
      <aside
        id={SIDEBAR_ID}
        ref={panelRef}
        className={styles.rail}
        aria-label="Courses"
        tabIndex={-1}
        inert={!open}
      >
        <div className={styles.inner}>
          <h2 className={styles.head}>Courses</h2>

          {coursesQuery.isPending && <p className={styles.note}>Loading…</p>}
          {coursesQuery.isError && (
            <p className={styles.note}>Could not load courses. Check the connection and retry.</p>
          )}
          {courses?.length === 0 && (
            <p className={styles.note}>No courses yet — run a Blackboard sync.</p>
          )}

          {courses && courses.length > 0 && (
            <div className={styles.group}>
              <ul className={styles.list}>
                {courses.map((course) => {
                  const current = isCurrentCourse(pathname, course.id);
                  const kind = courseKindLabel(course.kind);
                  return (
                    <li key={course.id}>
                      <Link
                        href={`/course/${encodeURIComponent(course.id)}`}
                        className={current ? styles.rowCurrent : styles.row}
                        aria-current={current ? 'page' : undefined}
                      >
                        {/* The tile and the chevron are drawn, not read: the row's name is the
                            title and the code line. */}
                        <span className={styles.tile} aria-hidden="true">
                          {course.subject}
                        </span>
                        <span className={styles.text}>
                          <span className={styles.title}>{course.title_short}</span>
                          <span className={styles.sub}>
                            {/* Its own element, so the code reads as one unit. */}
                            <span>{courseCode(course)}</span>
                            {kind && ` · ${kind}`}
                            {course.section && ` · ${course.section}`}
                          </span>
                        </span>
                        <span className={styles.caret} aria-hidden="true">
                          <Mark name="caretRight" />
                        </span>
                      </Link>
                    </li>
                  );
                })}
              </ul>
            </div>
          )}
        </div>
      </aside>

      {/* Drawer scrim. `display: none` in flow mode, so it is out of the tab
          order on a laptop and a real labelled control on a phone. */}
      <button type="button" className={styles.scrim} onClick={dismiss}>
        <span className="sr-only">Close courses sidebar</span>
      </button>
    </div>
  );
}

/** The rail's courses: the active term's when one is known, else every course (Phase 27). */
export function railCourses(
  courses: readonly CourseSummary[] | undefined,
  activeTermIds: readonly string[] | null | undefined,
): CourseSummary[] | undefined {
  if (courses === undefined) return undefined;
  if (!activeTermIds || activeTermIds.length === 0) return [...courses];
  return courses.filter((c) => activeTermIds.includes(c.term_id));
}
