'use client';

/**
 * `/grades` — every course, Blackboard's number or the honest empty state
 * (Phase 10a, R-10/R-11).
 *
 * Grouped by course, in the same order the Home cards use (Stack's answer 2),
 * one card per `v_course_display` row. Each card carries Blackboard's own
 * published total with the `seen_at` of the run that read it, or says exactly
 * "Blackboard publishes no total", or "not synced yet" — three distinct facts,
 * never collapsed into one blank.
 *
 * Every Blackboard figure is a value read out of `v_course_grade` /
 * `v_gradebook_latest` and shown with the time we saw it.
 *
 * Phase 12b: when `model` is passed (by `GradesModelScreen`, which does the
 * reads), each card also carries the "Graded so far" figure under Blackboard's
 * header — one number, labelled, with what it does not cover named underneath.
 * The link picker lives on the course tab, never here, and this screen writes
 * nothing. Without `model` the screen is exactly 10a's.
 *
 * Phase 12b: the score history moved to the assignment popout (G-5, P-grades-8).
 *
 * Phase 17 round 3 (R3-7): each class header is the fold control, remembered
 * under `bb2dash.grades.collapsed`; the way into the course sits beside it; and
 * with figures, a report-card strip runs above the classes, one card per class,
 * from the same figures the sections render.
 */

import { useMemo } from 'react';
import { useCurrentCourseDisplay } from '@/lib/current-courses';
import { pickCourseGrade, useCourseGrades, useGradebookLatest } from '@/lib/queries.grades';
import { bookkeepingSectionKey } from '@/lib/grades-sections';
import { useCollapseState } from '@/lib/collapse-state';
import { CourseGradeCard } from '@/components/grades/CourseGradeCard';
import { GradebookTable } from '@/components/grades/GradebookTable';
import { GradedSoFarFigure } from '@/components/grades/GradedSoFarFigure';
import { ReportCardStrip } from '@/components/grades/ReportCardStrip';
import { QueryState, isQueryUnresolved } from '@/components/shared/QueryState';
import { FIGURE_LOADING, type CourseFigureState } from '@/lib/grade-figure-run';
import type { LinkState } from '@/lib/grade-model-view';
import { GRADES_COLLAPSE } from './grades-collapse';
import styles from './GradesScreen.module.css';

/** The read-only figures `/grades` renders (Phase 12b). */
export interface GradesFiguresProps {
  /** By scheme course id — `v_course_display.display_id`. */
  readonly figures: Readonly<Record<string, CourseFigureState>>;
  /** Stack's link choices by column item key, so rows sit where the course tab puts them (R2-8). */
  readonly overrides?: ReadonlyMap<string, LinkState>;
}

export function GradesScreen({ model }: { model?: GradesFiguresProps } = {}) {
  // Phase 32: current terms only, the same list GradesModelScreen works the figures out for.
  const coursesQ = useCurrentCourseDisplay();
  const courses = useMemo(() => coursesQ.data ?? [], [coursesQ.data]);

  // One gradebook read for the whole screen: a query per card would be a hook
  // inside a loop, and the rows split by `course_id` client-side anyway.
  const allShellIds = useMemo(
    () => courses.flatMap((course) => course.shell_ids ?? []),
    [courses],
  );
  const gradesQ = useCourseGrades();
  const gradebookQ = useGradebookLatest(allShellIds);
  const { collapsed, toggle } = useCollapseState(GRADES_COLLAPSE);
  const reportCourses = useMemo(
    () => courses.map((c) => ({ displayId: c.display_id, code: c.code, title: c.title })),
    [courses],
  );

  if (isQueryUnresolved(coursesQ)) {
    return <QueryState query={coursesQ} of="your courses" className={styles.state} />;
  }
  if (courses.length === 0) {
    return <p className={styles.state}>No courses are recorded for this term.</p>;
  }

  return (
    <div className={styles.screen}>
      {model && <ReportCardStrip courses={reportCourses} figures={model.figures} />}

      <QueryState query={gradesQ} of="the gradebook totals" className={styles.state} />
      <QueryState query={gradebookQ} of="the gradebook" className={styles.state} />

      {courses.map((course) => {
        const shellIds = course.shell_ids ?? [];
        const row = pickCourseGrade(gradesQ.data, shellIds);
        const rows = (gradebookQ.data ?? []).filter((item) => shellIds.includes(item.course_id));

        return (
          <CourseGradeCard
            key={course.display_id}
            title={course.code}
            // P-grades-2: the way into the course, beside the header (R3-7).
            href={`/course/${encodeURIComponent(course.display_id)}`}
            subtitle={shellIds.length > 1 ? `${course.title} · ${shellIds.join(' + ')}` : course.title}
            row={row}
            // R3-7: the header folds the class, remembered per display id.
            fold={{
              collapsed: collapsed.has(course.display_id),
              onToggle: () => toggle(course.display_id),
            }}
          >
            {model && (
              <GradedSoFarFigure {...(model.figures[course.display_id] ?? FIGURE_LOADING)} />
            )}
            {isQueryUnresolved(gradebookQ) ? null : (
              <GradebookTable
                rows={rows}
                caption={`${course.code} gradebook`}
                overrides={model?.overrides}
                sectionKey={bookkeepingSectionKey(course.display_id)}
              />
            )}
          </CourseGradeCard>
        );
      })}
    </div>
  );
}
