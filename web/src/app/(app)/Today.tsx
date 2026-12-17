'use client';

/**
 * Today (Home) — artboard 13-home-v2.
 *
 * Structure & interactions are the spec; the Nocturne skin is a placeholder.
 *   1. Horizontal effort tracker — now the shared `<UpcomingTracker>` component
 *      (`@/components/tracker`), fed a 56-day window. Since H-2 the strip
 *      scrolls that whole span and opens anchored on today; H-3 put the strip
 *      and the day panel in one card.
 *   2. 2-up course cards.
 *   3. Undated tray (v_work_items where undated = true), folded on a first
 *      visit and remembered, just above Needs attention (S2-home-2, B-2).
 *   4. Needs-attention row, LAST on the page (H-3 / P-home-5): the queue Stack
 *      clears when he has time, not the thing he opens Home to see.
 * Status quick-edit (T-06) writes assignment_progress / reading_progress from
 * the tracker's day panel and the Undated rows.
 *
 * Every figure traces to a v_work_items / v_course_display row. Missing data
 * shows "—" or an empty state; nothing is invented.
 */

import { useId, useMemo } from 'react';
import Link from 'next/link';
import { HOME_COLLAPSE, UNDATED_SECTION, useCollapseState } from '@/lib/collapse-state';
import tokens from '@/styles/tokens.module.css';
import { MARK_CHAR, Mark } from '@/components/shell/icons';
import styles from './Today.module.css';
import {
  courseCodeFromId,
  useSetItemStatus,
  trackerWindowStart,
  useTerm,
  useUndatedWorkItems,
  useWorkItemsWindow,
  type CourseDisplay,
  type CourseMeeting,
  type WorkCategory,
  type WorkItem,
} from '@/lib/queries.today';
import type { ProgressStatus } from '@/lib/queries';
import { useArchivedShellIds, useCurrentCourseDisplay } from '@/lib/current-courses';
import { dropArchivedItems } from '@/lib/term-archive';
import { itemQuery } from '@/lib/queries.popout';
import { StatusSelect } from '@/components/tracker/StatusSelect';
import { isQueryLoading, queryErrorMessage } from '@/components/shared/QueryState';
import { UpcomingTracker } from '@/components/tracker/UpcomingTracker';
import {
  DEFAULT_HORIZON_DAYS,
  DEFAULT_VISIBLE_DAYS,
  addDays,
  isoDate,
  parseDateOnly,
} from '@/components/tracker/anchor';
import { pickCourseGrade, useCourseGrades } from '@/lib/queries.grades';
import { schemeCourseIdFor } from '@/lib/queries.grade-model';
import { gradedSoFarCardFigure } from '@/lib/graded-so-far';
import { useCourseFigures } from '@/lib/use-course-figures';
import { NeedsAttentionRow } from './NeedsAttention';
import {
  blackboardErrorFigure,
  blackboardGradeFigure,
  CourseGradeFigureView,
  gradedSoFarErrorFigure,
  type CourseGradeFigure,
} from './CourseGradeFigure';

/* ---------------------------------------------------------------------------
 * Constants & small pure helpers
 * ------------------------------------------------------------------------ */

const DOW = ['Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat'] as const;
const STRIP_LABELS = ['M', 'T', 'W', 'T', 'F'] as const;
/** Order the typed next-due counts most-effortful first. */
const CATEGORY_ORDER: WorkCategory[] = ['exam', 'project', 'quiz', 'assignment', 'reading'];

/**
 * A course card's "Next due" summarises the same stretch of days the tracker
 * shows unpaged. The fetch now runs 56 days out for the tracker's ◂ ▸ paging;
 * without this bound the card would silently start reporting dates eight weeks
 * away, which is a different claim from the one the card has been making.
 */
const CARD_HORIZON_DAYS = DEFAULT_VISIBLE_DAYS;
/** Stable empty list while the courses read is in flight (keeps the figures memo steady). */
const EMPTY_COURSES: readonly CourseDisplay[] = [];

const GLYPH_CLASS: Record<WorkCategory, string> = {
  reading: tokens.glyphReading,
  assignment: tokens.glyphAssignment,
  quiz: tokens.glyphQuiz,
  project: tokens.glyphProject,
  exam: tokens.glyphExam,
};

/** 'HH:MM:SS' -> '3:45' or '5:05p' (meridiem only when asked). */
function clockFromHms(hms: string, meridiem: boolean): string {
  const [h, m] = hms.split(':').map(Number);
  const h12 = ((h + 11) % 12) + 1;
  const mm = String(m).padStart(2, '0');
  return meridiem ? `${h12}:${mm}${h < 12 ? 'a' : 'p'}` : `${h12}:${mm}`;
}

function startOfDay(d: Date): Date {
  return new Date(d.getFullYear(), d.getMonth(), d.getDate());
}

/** Group meetings that share time+room and label the days: "MW 3:45–5:05p · Hinds Hall 010". */
function formatMeetings(meetings: CourseMeeting[] | null): string[] {
  if (!meetings || meetings.length === 0) return [];
  const dayLetter = (d: number) => (d === 0 || d === 7 ? 'Su' : ['', 'M', 'T', 'W', 'Th', 'F', 'Sa'][d] ?? '?');
  const groups = new Map<string, { days: number[]; start: string; end: string; room: string }>();
  for (const m of meetings) {
    const key = `${m.start}|${m.end}|${m.room}`;
    const g = groups.get(key);
    if (g) g.days.push(m.day);
    else groups.set(key, { days: [m.day], start: m.start, end: m.end, room: m.room });
  }
  return Array.from(groups.values()).map((g) => {
    const days = g.days.sort((a, b) => a - b).map(dayLetter).join('');
    return `${days} ${clockFromHms(g.start, false)}–${clockFromHms(g.end, true)} · ${g.room}`;
  });
}

/* ---------------------------------------------------------------------------
 * Screen
 * ------------------------------------------------------------------------ */

export function Today() {
  const today = startOfDay(new Date());
  const dow = today.getDay();
  const weekMonday = addDays(today, dow === 0 ? -6 : 1 - dow);
  const weekSunday = addDays(weekMonday, 6);
  const horizonEnd = addDays(today, DEFAULT_HORIZON_DAYS - 1);

  // R3-1: fetch from the term's first day (or, with no term row, the Monday of
  // this week, so the course-card week strip is whole) through the end of the
  // tracker's 56-day paging horizon. The fetch waits for the term row, so the
  // window is asked for once rather than once per answer.
  const termQ = useTerm();
  const windowStart = trackerWindowStart(termQ.data, isoDate(weekMonday));
  const windowQ = useWorkItemsWindow(windowStart, isoDate(horizonEnd), {
    enabled: !termQ.isPending,
  });
  const undatedQ = useUndatedWorkItems();
  // Phase 32: Today is about the terms that are not archived. A finished term's courses and work
  // are on /archive and its course pages; with nothing archived (or 280 not applied) nothing is hidden.
  const archived = useArchivedShellIds();
  const coursesQ = useCurrentCourseDisplay();
  const gradesQ = useCourseGrades();
  const courseFigures = useCourseFigures(coursesQ.data ?? EMPTY_COURSES);
  const setStatus = useSetItemStatus();

  const pendingId = setStatus.isPending ? setStatus.variables?.item.item_id ?? null : null;
  const handleStatus = (item: WorkItem, status: ProgressStatus) => {
    setStatus.mutate({ item: { item_kind: item.item_kind, item_id: item.item_id }, status });
  };

  const items = useMemo(() => dropArchivedItems(windowQ.data ?? [], archived), [windowQ.data, archived]);
  const undatedItems = useMemo(
    () => (undatedQ.data === undefined ? undefined : dropArchivedItems(undatedQ.data, archived)),
    [undatedQ.data, archived],
  );
  const weekMondayKey = isoDate(weekMonday);
  const weekSundayKey = isoDate(weekSunday);
  const todayKey = isoDate(today);
  const cardHorizonKey = isoDate(addDays(today, CARD_HORIZON_DAYS - 1));

  // A failed term read is named too; the strip still works from this week's Monday.
  const failed = windowQ.error ?? undatedQ.error ?? coursesQ.error ?? termQ.error;

  /**
   * G-2 / P-home-10 — what the course card is handed to show.
   *
   * Two figures from two unrelated sets of reads: Blackboard's published total
   * from `v_course_grade`, and graded-so-far (Stack's pick, G-1) from the
   * scheme and item bulk reads behind `useCourseFigures` — the same hook
   * `/grades` uses, so Home and /grades run one function over one set of rows.
   * This screen computes nothing itself.
   *
   * CR-7: they are built INDEPENDENTLY. This used to return [] the moment the
   * gradebook read failed, so one broken query took away a number the other,
   * perfectly healthy query had already worked out — silently, leaving a card
   * that looked like a course with nothing to say.
   *
   * In flight, a figure is omitted: "not synced yet" is a claim about the data,
   * and a request that has not answered supports neither it nor its opposite.
   * A FAILED read is a different thing — a fact about us, not the course — and
   * the card says so in its own words, with the database's behind the title.
   */
  function cardGrades(course: CourseDisplay): CourseGradeFigure[] {
    const figures: CourseGradeFigure[] = [];

    if (gradesQ.error) {
      figures.push(blackboardErrorFigure(queryErrorMessage(gradesQ.error)));
    } else if (!gradesQ.isPending) {
      figures.push(blackboardGradeFigure(pickCourseGrade(gradesQ.data, course.shell_ids)));
    }

    const schemeId = schemeCourseIdFor(course);
    const soFar = schemeId === null ? null : courseFigures.figures[schemeId] ?? null;
    if (soFar?.error) figures.push(gradedSoFarErrorFigure(soFar.error));
    else if (soFar?.figure) figures.push(gradedSoFarCardFigure(soFar.figure));

    return figures;
  }

  // Header kicker: real weekday/date + truthful term week (only if the term row loaded).
  const kicker = (() => {
    const base = today.toLocaleDateString(undefined, {
      weekday: 'long',
      month: 'long',
      day: 'numeric',
      year: 'numeric',
    });
    const term = termQ.data;
    if (!term) return base;
    const start = parseDateOnly(term.start_date);
    const end = parseDateOnly(term.end_date);
    const week = Math.floor((today.getTime() - start.getTime()) / (7 * 864e5)) + 1;
    const total = Math.ceil((end.getTime() - start.getTime()) / (7 * 864e5));
    if (week < 1 || total < 1) return base;
    return `${base} · Week ${week} of ${total}`;
  })();

  return (
    <>
      <header className={styles.header}>
        <div className={styles.headerText}>
          <span className={tokens.kicker}>{kicker}</span>
          <h1 className={styles.title}>Today</h1>
        </div>
        <div className={styles.headerMeta}>
          <a href="/planner" className={tokens.btnGhost}>
            Open planner <Mark name="caretRight" char={MARK_CHAR.arrowRight} />
          </a>
        </div>
      </header>

      {failed && (
        <p className={styles.problem} role="alert">
          Could not load data from Supabase: {failed.message}
        </p>
      )}

      {/* ---- 1. Upcoming-work effort tracker (shared component) ---- */}
      <UpcomingTracker
        items={items}
        startIso={windowStart === isoDate(weekMonday) ? null : windowStart}
        onStatusChange={handleStatus}
        pendingItemId={pendingId}
        // R3-1 review: while the fetch waits on the term row it is disabled, and
        // a disabled query is not "loading", so the wait is counted here.
        isPending={termQ.isPending || isQueryLoading(windowQ)}
        error={windowQ.error}
      />

      {/* ---- 2. Course cards (no grade line) ---- */}
      <section className={styles.section}>
        <div className={styles.sectionHead}>
          <h2
            className={styles.h2}
            title="Open = items due this week · strip = meeting days, dot = something due"
          >
            Courses
          </h2>
        </div>
        <div className={styles.courseGrid}>
          {(coursesQ.data ?? []).map((course) => (
            <CourseCard
              key={course.display_id}
              course={course}
              items={items.filter((it) => course.shell_ids.includes(it.course_id))}
              todayKey={todayKey}
              cardHorizonKey={cardHorizonKey}
              weekMonday={weekMonday}
              weekMondayKey={weekMondayKey}
              weekSundayKey={weekSundayKey}
              grades={cardGrades(course)}
            />
          ))}
          {coursesQ.isPending && (
            <span className={styles.muted} data-loading>
              loading courses…
            </span>
          )}
        </div>
      </section>

      {/* ---- 3. Undated tray (S2-home-2): folded, just above Needs attention ---- */}
      <UndatedTray
        items={undatedItems}
        isPending={undatedQ.isPending}
        onStatusChange={handleStatus}
        pendingItemId={pendingId}
      />

      {/* ---- 4. Needs-attention row (Phase 9; replaces the last-sync line) ----
          H-3 (P-home-5): last on the page. It is the queue Stack clears when he
          has time, not the thing he opens Home to see. */}
      <NeedsAttentionRow />
    </>
  );
}

/* ---------------------------------------------------------------------------
 * Undated tray (S2-home-2, B-2)
 *
 * Folded on a first visit, then remembered under `bb2dash.home.collapsed`
 * (collapse-state.ts, P-70). The header is the toggle and carries the count,
 * "Undated (N)", but only once the read has answered: a count over a request
 * in flight would be invented. Folding hides rows; nothing leaves Undated.
 * ------------------------------------------------------------------------ */

function UndatedTray({
  items,
  isPending,
  onStatusChange,
  pendingItemId,
}: {
  items: WorkItem[] | undefined;
  isPending: boolean;
  onStatusChange: (item: WorkItem, status: ProgressStatus) => void;
  pendingItemId: string | null;
}) {
  const listId = useId();
  const { collapsed, toggle } = useCollapseState(HOME_COLLAPSE);
  const folded = collapsed.has(UNDATED_SECTION);
  const rows = items ?? [];
  const count = isPending ? '' : ` (${rows.length})`;

  return (
    <section className={styles.section} aria-label="Undated">
      <div className={styles.sectionHead}>
        <h2 className={styles.h2}>
          <button
            type="button"
            className={styles.undatedToggle}
            aria-expanded={!folded}
            aria-controls={listId}
            onClick={() => toggle(UNDATED_SECTION)}
          >
            <span className={styles.undatedCaret} aria-hidden="true">
              {folded ? <Mark name="caretRight" /> : <Mark name="caretDown" />}
            </span>
            {`Undated${count}`}
          </button>
        </h2>
        <span className={styles.sub}>
          {isPending
            ? 'loading…'
            : `${rows.length} item${rows.length === 1 ? '' : 's'} with no due date yet`}
        </span>
      </div>
      <div id={listId}>
        {!folded && (
          <div className={`${tokens.card} ${styles.undatedList}`}>
            {rows.map((it) => (
              <div key={`${it.item_kind}:${it.item_id}`} className={styles.undatedRow}>
                <span className={GLYPH_CLASS[it.category]}>{it.glyph}</span>
                <span className={tokens.mono}>{courseCodeFromId(it.course_id)}</span>
                {it.item_kind === 'assignment' ? (
                  <Link
                    className={styles.titleLink}
                    href={itemQuery({ kind: 'assignment', id: it.item_id })}
                    scroll={false}
                  >
                    {it.title}
                  </Link>
                ) : (
                  <span className={styles.titleText}>{it.title}</span>
                )}
                <StatusSelect
                  item={it}
                  onChange={onStatusChange}
                  pending={pendingItemId === it.item_id}
                />
              </div>
            ))}
            {!isPending && rows.length === 0 && (
              <div className={styles.detailEmpty}>Nothing undated — every item has a date.</div>
            )}
          </div>
        )}
      </div>
    </section>
  );
}

/* ---------------------------------------------------------------------------
 * Course card
 *
 * Exported for its unit test: it is a pure render over the rows it is handed,
 * with no hooks of its own.
 * ------------------------------------------------------------------------ */

export function CourseCard({
  course,
  items,
  todayKey,
  cardHorizonKey,
  weekMonday,
  weekMondayKey,
  weekSundayKey,
  grades = [],
}: {
  course: CourseDisplay;
  items: WorkItem[];
  todayKey: string;
  cardHorizonKey: string;
  weekMonday: Date;
  weekMondayKey: string;
  weekSundayKey: string;
  /**
   * G-2 / P-home-10 (Stack's answer 12) — THE GRADE SLOT.
   *
   * Figures the card shows, already formatted by whoever produced them. The
   * card renders them and does no arithmetic: it cannot compute a grade, which
   * is the point. Home wires Blackboard's own total today; the graded-so-far
   * figure is appended here by the PM once Stack picks the method from
   * `80e_GRADE_METHOD_COMPARISON.md`, with no change to this component.
   *
   * Empty by default, so a caller with nothing honest to say says nothing.
   */
  grades?: readonly CourseGradeFigure[];
}) {
  const meetingLines = formatMeetings(course.meetings);
  const note = course.card_note?.trim() ?? '';

  // Next due: earliest due_on from today forward, within the card's horizon.
  const upcoming = items
    .filter((it) => it.due_on && it.due_on >= todayKey && it.due_on <= cardHorizonKey)
    .sort((a, b) => (a.due_on! < b.due_on! ? -1 : a.due_on! > b.due_on! ? 1 : 0));
  const nextDate = upcoming[0]?.due_on ?? null;
  const nextDayItems = nextDate ? upcoming.filter((it) => it.due_on === nextDate) : [];
  const counts = CATEGORY_ORDER.map((cat) => ({
    cat,
    n: nextDayItems.filter((it) => it.category === cat).length,
  })).filter((c) => c.n > 0);

  const openThisWeek = items.filter(
    (it) => it.due_on && it.due_on >= weekMondayKey && it.due_on <= weekSundayKey,
  ).length;

  const strip = STRIP_LABELS.map((label, idx) => {
    const date = addDays(weekMonday, idx);
    const key = isoDate(date);
    const meets = course.meetings?.some((m) => m.day === idx + 1) ?? false;
    const due = items.some((it) => it.due_on === key);
    return { label, meets, due, idx };
  });

  return (
    // H-5 (P-home-8): the card was a bare <div> that looked clickable and was
    // not. The whole card is the link now — one target, in the tab order, with
    // an accessible name that says where it goes. Nothing inside it is
    // interactive, so there is no nested control to swallow the click.
    <Link
      href={`/course/${encodeURIComponent(course.display_id)}`}
      className={`${tokens.card} ${tokens.elevSm} ${styles.courseCard}`}
      aria-label={`Open ${course.code} — ${course.title}`}
    >
      <div className={styles.courseMain}>
        <div className={styles.courseCodeRow}>
          <span className={styles.courseCode}>{course.code}</span>
          <span className={styles.courseTitle}>{course.title}</span>
        </div>
        <span className={styles.courseMeet}>
          {meetingLines.length ? meetingLines.join('  ·  ') : 'no scheduled meetings'}
        </span>
        {/* R-04: Stack's own one-line note. Nothing is rendered when he has not
            written one — an empty row would read as missing data. */}
        {note && (
          <span className={styles.courseNote} title={note}>
            {note}
          </span>
        )}
        <div className={styles.courseStats}>
          <div className={styles.stat}>
            <span className={tokens.kicker}>
              Next due{nextDate ? ` · ${formatShortDate(nextDate)}` : ''}
            </span>
            <span className={styles.statValue}>
              {counts.length ? counts.map((c) => `${c.n} ${c.cat}`).join(' · ') : '—'}
            </span>
          </div>
          <div className={styles.stat}>
            <span className={tokens.kicker}>Open</span>
            <span className={styles.statValue}>{openThisWeek || '—'}</span>
          </div>
          {grades.map((figure) => (
            <CourseGradeFigureView key={figure.label} figure={figure} />
          ))}
        </div>
      </div>
      <div className={styles.strip}>
        <span className={styles.stripHead}>
          this week
        </span>
        <span className={styles.stripCells}>
          {strip.map((s) => (
            <span key={s.idx} className={styles.stripCell}>
              <span className={`${styles.stripBar} ${s.meets ? styles.stripBarMeet : ''}`} />
              <span className={`${styles.stripDot} ${s.due ? styles.stripDotDue : ''}`} />
              <span className={styles.stripLabel}>{s.label}</span>
            </span>
          ))}
        </span>
      </div>
    </Link>
  );
}

function formatShortDate(dateOnly: string): string {
  const d = parseDateOnly(dateOnly);
  return `${DOW[d.getDay()]} ${d.getMonth() + 1}/${d.getDate()}`;
}
