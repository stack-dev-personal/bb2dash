'use client';

/**
 * /archive: the terms that are over (Phase 32, brief 132, migration 280).
 *
 * The page reads as a transcript (Stack's answer to brief 132, question 2): one section per
 * archived term, newest first, each a table of course, credits, official grade and grade points,
 * closed by the term's totals and the running totals through that term. The official grade is typed
 * in from MySlice, since Blackboard does not carry it; the GPA comes from those grades only, with
 * what it covers and leaves out named (`term-gpa.ts`). The page says it is unofficial.
 *
 * Beside the transcript columns sits what Blackboard showed: a term that is still wrapping up shows
 * each course's LIVE "graded so far" figure, worked out by the same hook the Grades screen uses; a
 * sealed term shows the figure frozen in its record. Either way the screen computes no grade itself.
 *
 * Writes go through the functions 280 adds. Until 280 is applied the screen says so and offers
 * nothing to press.
 */

import Link from 'next/link';
import { useMemo, useState } from 'react';

import {
  useArchiveCourses,
  useMyTerms,
  useRecordOfficialGrade,
  useReopenTerm,
  useSealTerm,
  useTermRecords,
} from '@/lib/queries.archive';
import { pickCourseGrade, scoreText, useCourseGrades, type CourseGradeRow } from '@/lib/queries.grades';
import { gradedSoFarCardFigure, type GradedSoFarResult } from '@/lib/graded-so-far';
import type { CourseFigureState } from '@/lib/grade-figure-run';
import { useCourseFigures } from '@/lib/use-course-figures';
import {
  ARCHIVE_STATE_LABEL,
  archiveStateSentence,
  archivedTerms,
  buildSealRecords,
  dayText,
  stampDayText,
  termDisplayCourses,
  type ArchiveCourse,
  type ArchiveTerm,
  type CourseRecord,
  type FrozenBbTotal,
  type TermDisplayCourse,
} from '@/lib/term-archive';
import {
  OFFICIAL_GRADES,
  courseGradePoints,
  creditsText,
  gpaCoverage,
  gpaOf,
  gpaText,
  gradePointsText,
  type GpaCourse,
  type GpaResult,
} from '@/lib/term-gpa';
import tokens from '@/styles/tokens.module.css';
import styles from './ArchiveScreen.module.css';

/** How long a reopened term is synced for. `reopen_term` takes 1 to 60. */
export const REOPEN_DAYS = 14;
export const NOT_ENTERED = 'Not entered';
export const UNOFFICIAL_LINE =
  'An unofficial transcript. The grades are the ones you typed in from MySlice, and only the terms archived here are in it: anything earlier or transferred is not.';
const NO_COURSES: readonly TermDisplayCourse[] = [];

function recordFor(records: readonly CourseRecord[], termId: string, courseId: string): CourseRecord | null {
  return records.find((r) => r.termId === termId && r.courseId === courseId) ?? null;
}

/** A term's rows for the GPA: the official grade and credits entered, else the course's own credits. */
export function gpaRows(
  courses: readonly TermDisplayCourse[],
  records: readonly CourseRecord[],
  termId: string,
  label: (course: TermDisplayCourse) => string = (course) => course.code,
): GpaCourse[] {
  return courses.map((course) => {
    const record = recordFor(records, termId, course.display_id);
    return {
      code: label(course),
      officialGrade: record?.officialGrade ?? null,
      credits: record?.credits ?? course.credits,
    };
  });
}

export function ArchiveScreen() {
  const termsQ = useMyTerms();
  const migrated = termsQ.data?.notMigrated === false;
  const coursesQ = useArchiveCourses({ enabled: migrated });
  const recordsQ = useTermRecords({ enabled: migrated });
  const gradesQ = useCourseGrades();

  const past = useMemo(() => archivedTerms(termsQ.data?.terms ?? []), [termsQ.data]);
  const courses = coursesQ.data;
  const records = recordsQ.data;

  // The running totals a transcript carries: for each archived term, every archived term that ended
  // on or before it. The newest term's are the totals of the whole page.
  const through = useMemo(() => {
    const totals = new Map<string, GpaResult>();
    if (!courses || !records) return totals;
    for (const term of past) {
      const upTo = past.filter((other) => other.endDate <= term.endDate);
      totals.set(
        term.id,
        gpaOf(
          upTo.flatMap((other) =>
            gpaRows(termDisplayCourses(courses, other.id), records, other.id, (course) => `${course.code} (${other.name})`),
          ),
        ),
      );
    }
    return totals;
  }, [past, courses, records]);
  const cumulative = past.length > 0 ? (through.get(past[0].id) ?? null) : null;

  if (termsQ.isPending) return <p className={styles.state}>Loading the archive…</p>;
  if (termsQ.isError) {
    return (
      <p className={styles.state} role="alert">
        Could not load your terms: {termsQ.error.message}
      </p>
    );
  }
  if (termsQ.data.notMigrated) {
    return (
      <p className={styles.notice} role="status">
        The archive needs migration 280 (term archive), which is not applied to the database yet. Nothing here can
        be saved until it is, and every screen keeps listing every course.
      </p>
    );
  }
  if (past.length === 0) {
    return (
      <p className={styles.notice} role="status">
        No term is archived yet. When a term is over, end it on <Link href="/onboarding">Terms and courses</Link>: it
        moves here with its grades, and leaves Today, the Planner and Grades.
      </p>
    );
  }
  const failed = coursesQ.error ?? recordsQ.error;
  if (failed) {
    return (
      <p className={styles.state} role="alert">
        Could not load the archive: {failed.message}
      </p>
    );
  }
  if (!courses || !records) return <p className={styles.state}>Loading the archive…</p>;

  return (
    <div className={styles.screen}>
      <p className={styles.sub}>{UNOFFICIAL_LINE}</p>
      {past.length > 1 && cumulative && (
        <section className={styles.summary} aria-label="Across archived terms">
          <GpaBlock label={`Cumulative GPA, ${past.length} archived terms`} rows={cumulative} />
        </section>
      )}

      {past.map((term) => (
        <TermSection
          key={term.id}
          term={term}
          courses={courses}
          records={records}
          grades={gradesQ.data}
          through={past.length > 1 ? (through.get(term.id) ?? null) : null}
        />
      ))}
    </div>
  );
}

/** One totals row under a term's table: credits toward the GPA, the GPA, the grade points. */
function TotalsRow({ label, totals }: { label: string; totals: GpaResult }) {
  return (
    <tr className={styles.totals}>
      <th scope="row">{label}</th>
      <td className={tokens.mono} data-label="Credits toward the GPA">
        {totals.gpaMilli === null ? '' : creditsText(totals.credits)}
      </td>
      <td>
        {totals.gpaMilli === null ? (
          <span className={styles.absence}>no GPA yet</span>
        ) : (
          <span className={styles.totalGpa}>
            GPA <span className={tokens.mono}>{gpaText(totals.gpaMilli)}</span>
            {totals.complete ? '' : ', so far'}
          </span>
        )}
      </td>
      <td className={tokens.mono} data-label="Grade points">
        {totals.gpaMilli === null ? '' : gradePointsText(totals.pointsMilliTenths)}
      </td>
      <td colSpan={3} className={styles.filler} />
    </tr>
  );
}

function GpaBlock({ label, rows }: { label: string; rows: GpaResult }) {
  const coverage = gpaCoverage(rows);
  return (
    <div className={styles.gpa}>
      <div className={styles.gpaFigure}>
        <span className={styles.gpaLabel}>{rows.complete || rows.gpaMilli === null ? label : `${label}, so far`}</span>
        {rows.gpaMilli === null ? (
          <span className={styles.absence}>no official grade entered yet</span>
        ) : (
          <span className={styles.gpaValue}>{gpaText(rows.gpaMilli)}</span>
        )}
      </div>
      {coverage.length > 0 && (
        <ul className={styles.coverage}>
          {coverage.map((line) => (
            <li key={line}>{line}</li>
          ))}
        </ul>
      )}
    </div>
  );
}

function TermSection({
  term,
  courses,
  records,
  grades,
  through,
}: {
  term: ArchiveTerm;
  courses: readonly ArchiveCourse[];
  records: readonly CourseRecord[];
  grades: readonly CourseGradeRow[] | undefined;
  /** The running totals through this term, when more than one term is archived. */
  through: GpaResult | null;
}) {
  const sealed = term.archiveState === 'sealed';
  const displayCourses = useMemo(() => termDisplayCourses(courses, term.id), [courses, term.id]);
  // A sealed term reads its frozen records; only an unsealed one needs the live figures.
  const live = useCourseFigures(sealed ? NO_COURSES : displayCourses);
  const seal = useSealTerm();
  const reopen = useReopenTerm();
  const [confirming, setConfirming] = useState<'seal' | 'reopen' | null>(null);

  const plan = useMemo(
    () => buildSealRecords({ courses: displayCourses, figures: live.figures, grades }),
    [displayCourses, live.figures, grades],
  );
  const gpa = useMemo(() => gpaOf(gpaRows(displayCourses, records, term.id)), [displayCourses, records, term.id]);

  return (
    <article className={styles.term} aria-label={term.name}>
      <header className={styles.termHead}>
        <div>
          <h2 className={styles.h2}>{term.name}</h2>
          <span className={styles.sub}>
            {dayText(term.startDate)} to {dayText(term.endDate)}
          </span>
        </div>
        {term.archiveState && (
          <span className={sealed ? tokens.tagNeutral : tokens.tagAccent}>{ARCHIVE_STATE_LABEL[term.archiveState]}</span>
        )}
      </header>
      <p className={styles.sub}>{archiveStateSentence(term)}</p>

      {displayCourses.length === 0 ? (
        <p className={styles.state}>No course of this term reached Blackboard.</p>
      ) : (
        <table className={styles.table}>
          <thead>
            <tr>
              <th scope="col">Course</th>
              <th scope="col">Credits</th>
              <th scope="col">Official grade</th>
              <th scope="col">Grade points</th>
              <th scope="col">Graded so far{sealed ? ' (frozen)' : ''}</th>
              <th scope="col">Blackboard total</th>
              <th scope="col">Last synced</th>
            </tr>
          </thead>
          <tbody>
            {displayCourses.map((course) => (
              <CourseRow
                key={course.display_id}
                term={term}
                course={course}
                record={recordFor(records, term.id, course.display_id)}
                live={sealed ? null : (live.figures[course.display_id] ?? null)}
                liveGrade={sealed ? null : pickCourseGrade(grades, course.shell_ids)}
              />
            ))}
          </tbody>
          <tfoot>
            <TotalsRow label={`${term.name} totals`} totals={gpa} />
            {through && <TotalsRow label={`Cumulative through ${term.name}`} totals={through} />}
          </tfoot>
        </table>
      )}

      {gpaCoverage(gpa).length > 0 && (
        <ul className={styles.coverage} aria-label={`What the ${term.name} GPA covers`}>
          {gpaCoverage(gpa).map((line) => (
            <li key={line}>{line}</li>
          ))}
        </ul>
      )}

      {confirming === null && (
        <div className={styles.actions}>
          {!sealed && (
            <button type="button" className={tokens.btnSecondary} onClick={() => setConfirming('seal')}>
              Seal {term.name}
            </button>
          )}
          {term.archiveState !== 'wrapping_up' && (
            <button type="button" className={tokens.btnGhost} onClick={() => setConfirming('reopen')}>
              Sync {REOPEN_DAYS} more days
            </button>
          )}
        </div>
      )}

      {confirming === 'seal' && (
        <div className={styles.confirm} role="group" aria-label={`Confirm sealing ${term.name}`}>
          <p className={styles.sub}>
            Sealing freezes each course&apos;s figure as it stands now and ends syncing for this term. Official
            grades can still be entered afterwards, and the term can be reopened for a late grade.
          </p>
          {plan.blocked.length > 0 && (
            <ul className={styles.blocked} aria-label="Why the term cannot be sealed yet">
              {plan.blocked.map((line) => (
                <li key={line}>{line}</li>
              ))}
            </ul>
          )}
          <div className={styles.actions}>
            <button
              type="button"
              className={tokens.btnPrimary}
              disabled={seal.isPending || plan.blocked.length > 0}
              onClick={() =>
                seal.mutate({ termId: term.id, records: plan.records }, { onSuccess: () => setConfirming(null) })
              }
            >
              Seal the term
            </button>
            <button type="button" className={tokens.btnGhost} onClick={() => setConfirming(null)}>
              Cancel
            </button>
          </div>
        </div>
      )}

      {confirming === 'reopen' && (
        <div className={styles.confirm} role="group" aria-label={`Confirm syncing ${term.name} again`}>
          <p className={styles.sub}>
            For an Incomplete or a grade changed after the term closed. The term is synced again for {REOPEN_DAYS}{' '}
            days
            {sealed ? ' and is no longer sealed: its figures go live until you seal it again' : ''}. A sync only
            finds something if Blackboard has opened the course to you again.
          </p>
          <div className={styles.actions}>
            <button
              type="button"
              className={tokens.btnPrimary}
              disabled={reopen.isPending}
              onClick={() =>
                reopen.mutate({ termId: term.id, days: REOPEN_DAYS }, { onSuccess: () => setConfirming(null) })
              }
            >
              Sync it again
            </button>
            <button type="button" className={tokens.btnGhost} onClick={() => setConfirming(null)}>
              Cancel
            </button>
          </div>
        </div>
      )}

      {(seal.isError || reopen.isError) && (
        <p className={styles.error} role="alert">
          {(seal.error ?? reopen.error)?.message}
        </p>
      )}
    </article>
  );
}

/** The figure cell: the letter and percentage, or the page's own short words for why there is none. */
function FigureCell({ figure, state }: { figure: GradedSoFarResult | null; state: CourseFigureState | null }) {
  if (state?.error) return <span className={styles.absence}>could not be worked out</span>;
  if (figure === null) return <span className={styles.absence}>{state ? 'loading…' : 'no record'}</span>;
  const card = gradedSoFarCardFigure(figure);
  if (card.value === null) return <span className={styles.absence}>{card.absence}</span>;
  return (
    <>
      <span className={styles.figure}>
        {card.display && <span className={styles.letter}>{card.display}</span>}
        <span className={tokens.mono}>{card.value}</span>
        {figure.state === 'figure' && figure.pointsEarned !== null && figure.pointsPossible !== null && (
          <span className={tokens.mono}>{scoreText(figure.pointsEarned, figure.pointsPossible)}</span>
        )}
      </span>
      {figure.state === 'figure' && figure.leftOutParts.length > 0 && (
        <span className={styles.covers}>Not covered: {figure.leftOutParts.join(', ')}</span>
      )}
    </>
  );
}

function totalText(total: FrozenBbTotal | null): string {
  if (total === null) return 'no total shown';
  const score = scoreText(total.score, total.possible);
  return total.grade ? `${score} (${total.grade})` : score;
}

function liveTotal(row: CourseGradeRow | null): FrozenBbTotal | null {
  if (!row || !row.has_total) return null;
  return {
    name: row.total_name,
    score: row.total_effective_score,
    possible: row.total_possible,
    grade: row.total_display_grade,
    seenAt: row.total_seen_at,
  };
}

function CourseRow({
  term,
  course,
  record,
  live,
  liveGrade,
}: {
  term: ArchiveTerm;
  course: TermDisplayCourse;
  record: CourseRecord | null;
  /** The live figure state for an unsealed term; null for a sealed one. */
  live: CourseFigureState | null;
  liveGrade: CourseGradeRow | null;
}) {
  const sealed = term.archiveState === 'sealed';
  const save = useRecordOfficialGrade();
  const credits = record?.credits ?? course.credits;
  const [creditsDraft, setCreditsDraft] = useState<string | null>(null);

  // Grade points only from an official grade that counts and credits: never from a Blackboard figure.
  const points = courseGradePoints({ officialGrade: record?.officialGrade ?? null, credits });
  const figure = sealed ? (record?.figure ?? null) : (live?.figure ?? null);
  const total = sealed ? (record?.bbTotal ?? null) : liveTotal(liveGrade);
  const syncedAt = sealed ? (record?.syncedAt ?? null) : (liveGrade?.gradebook_seen_at ?? null);

  function saveCredits() {
    if (creditsDraft === null) return;
    const text = creditsDraft.trim();
    const value = text === '' ? null : Number(text);
    setCreditsDraft(null);
    if (value === null || !Number.isFinite(value) || value < 0 || value > 12 || value === credits) return;
    save.mutate({ termId: term.id, courseId: course.display_id, grade: record?.officialGrade ?? null, credits: value });
  }

  return (
    <tr>
      <td>
        <Link href={`/course/${encodeURIComponent(course.display_id)}`} className={styles.code}>
          {course.code}
        </Link>
        <span className={styles.courseTitle}>{course.title}</span>
      </td>
      <td data-label="Credits">
        <input
          className={`${tokens.input} ${styles.credits}`}
          type="text"
          inputMode="decimal"
          aria-label={`Credits for ${course.code}`}
          value={creditsDraft ?? (credits === null ? '' : creditsText(credits))}
          onChange={(event) => setCreditsDraft(event.target.value)}
          onBlur={saveCredits}
          disabled={save.isPending}
        />
      </td>
      <td data-label="Official grade">
        <select
          className={`${tokens.input} ${styles.grade}`}
          aria-label={`Official grade for ${course.code}`}
          value={record?.officialGrade ?? ''}
          disabled={save.isPending}
          onChange={(event) =>
            save.mutate({
              termId: term.id,
              courseId: course.display_id,
              grade: event.target.value === '' ? null : event.target.value,
              credits,
            })
          }
        >
          <option value="">{NOT_ENTERED}</option>
          {OFFICIAL_GRADES.map((grade) => (
            <option key={grade} value={grade}>
              {grade}
            </option>
          ))}
        </select>
        {save.isError && (
          <span className={styles.error} role="alert">
            {save.error.message}
          </span>
        )}
      </td>
      <td data-label="Grade points">
        {points === null ? (
          <span className={styles.absence}>{record?.officialGrade ? 'not counted' : ''}</span>
        ) : (
          <span className={tokens.mono}>{gradePointsText(points)}</span>
        )}
      </td>
      <td data-label={sealed ? 'Graded so far (frozen)' : 'Graded so far'}>
        <FigureCell figure={figure} state={sealed ? null : (live ?? { figure: null, error: null })} />
      </td>
      <td data-label="Blackboard total">
        <span className={total === null ? styles.absence : tokens.mono}>{totalText(total)}</span>
      </td>
      <td data-label="Last synced">
        <span className={syncedAt === null ? styles.absence : undefined}>
          {syncedAt === null ? 'never' : stampDayText(syncedAt)}
        </span>
      </td>
    </tr>
  );
}
