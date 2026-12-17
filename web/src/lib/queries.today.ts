/**
 * bb2dash — Today screen query layer (W-5).
 *
 * Kept separate from queries.ts on purpose: the four screen workers extend the
 * data layer in parallel and a shared file would collide on every merge. This
 * module follows the same conventions as queries.ts (a key in `todayKeys`, an
 * `xOptions()` returning queryOptions, a `useX()` hook, throw on error, no
 * fabricated fallbacks) and imports the shared enum types from it.
 *
 * ROW TYPES. `v_work_items` and `v_course_display` are both in the regenerated
 * `database.types.ts`, so every read here uses the ordinary typed client. The
 * `WorkItem` / `CourseDisplay` interfaces below stay hand-narrowed: Postgres
 * reports no not-null constraints on a view, so the generated row types make
 * every column nullable, while these shapes are transcribed from the live
 * schema with the nullability the data actually has. Each read therefore
 * carries one documented cast at its call site — no field is reshaped.
 */

import {
  queryOptions,
  useMutation,
  useQuery,
  useQueryClient,
} from '@tanstack/react-query';
import { getSupabaseBrowserClient } from './supabase/client';
import type { ProgressStatus } from './queries';
import {
  WORK_ITEMS_KEY,
  cancelProgressQueries,
  invalidateProgressCaches,
  patchProgressCaches,
  restoreProgressCaches,
} from './progress-cache';

/* ---------------------------------------------------------------------------
 * Row types (transcribed from the live schema — see header)
 * ------------------------------------------------------------------------ */

/** The five tracker categories v_work_items pre-computes (glyph + tint ramp). */
export type WorkCategory = 'reading' | 'assignment' | 'quiz' | 'project' | 'exam';

/** One row of `v_work_items` — the unified assignment+reading workload feed. */
export interface WorkItem {
  item_kind: 'assignment' | 'reading';
  item_id: string;
  course_id: string;
  title: string;
  type: string | null;
  category: WorkCategory;
  glyph: string;
  in_workload: boolean;
  due_at: string | null;
  due_on: string | null;
  due_rule: string | null;
  /** Postgres numeric — supabase-js returns it as a string. */
  points_possible: number | string | null;
  submission: string | null;
  series_key: string | null;
  sequence_no: number | null;
  status: ProgressStatus;
  priority: string | null;
  /** Postgres numeric — supabase-js returns it as a string. */
  effort: number | string | null;
  effort_source: string | null;
  is_override: boolean;
  multiplier_applied: boolean;
  suggested_start: string | null;
  undated: boolean;
  confidence: string | null;
}

/** A single class meeting inside `v_course_display.meetings` (jsonb array). */
export interface CourseMeeting {
  /** ISO-style weekday: 1 = Monday … 5 = Friday, 0/6 = weekend. */
  day: number;
  start: string; // 'HH:MM:SS'
  end: string; // 'HH:MM:SS'
  room: string;
}

/** One row of `v_course_display` — the card-facing course identity + meetings. */
export interface CourseDisplay {
  display_id: string;
  code: string;
  title: string;
  shell_ids: string[];
  meetings: CourseMeeting[] | null;
  room_disputed: boolean;
  bb_url: string | null;
  /**
   * `courses.card_note` (R-04), carried through the recreated view by Phase 8
   * migration 028. Owner-written, so it may be null or empty — the card renders
   * nothing at all in that case rather than a blank line.
   *
   * database.types.ts was regenerated at Phase 8 integration; this interface stays
   * narrower than the all-nullable generated `Views<'v_course_display'>` on purpose.
   */
  card_note: string | null;
}

/** The active term (for the "Week N of 16" kicker). */
export interface Term {
  id: string;
  name: string;
  start_date: string;
  end_date: string;
}

/* ---------------------------------------------------------------------------
 * Cache keys
 * ------------------------------------------------------------------------ */

export const todayKeys = {
  /** All work-item queries share this prefix so one invalidate covers them. */
  work: () => WORK_ITEMS_KEY,
  workWindow: (from: string, to: string) => [...WORK_ITEMS_KEY, 'window', from, to] as const,
  undated: () => [...WORK_ITEMS_KEY, 'undated'] as const,
  courseDisplay: () => ['course-display'] as const,
  term: () => ['term'] as const,
  lastSync: () => ['last-sync'] as const,
} as const;

const WORK_ITEM_COLUMNS =
  'item_kind, item_id, course_id, title, type, category, glyph, in_workload, ' +
  'due_at, due_on, due_rule, points_possible, submission, series_key, sequence_no, ' +
  'status, priority, effort, effort_source, is_override, multiplier_applied, ' +
  'suggested_start, undated, confidence';

/* ---------------------------------------------------------------------------
 * Queries
 * ------------------------------------------------------------------------ */

/**
 * Dated workload in a [from, to] date window (inclusive), for the horizontal
 * effort tracker. `from`/`to` are ISO dates ('YYYY-MM-DD'). Excludes undated
 * items — those live in the tray (see below).
 */
export function workItemsWindowOptions(from: string, to: string) {
  return queryOptions({
    queryKey: todayKeys.workWindow(from, to),
    queryFn: async (): Promise<WorkItem[]> => {
      const supabase = getSupabaseBrowserClient();
      const { data, error } = await supabase
        .from('v_work_items')
        .select(WORK_ITEM_COLUMNS)
        .eq('in_workload', true)
        .eq('undated', false)
        .gte('due_on', from)
        .lte('due_on', to)
        .order('due_on', { ascending: true })
        .order('course_id', { ascending: true });
      if (error) throw error;
      return (data ?? []) as unknown as WorkItem[];
    },
    staleTime: 5 * 60 * 1000,
  });
}

/** Everything with no due date yet — the undated tray. */
export function undatedWorkItemsOptions() {
  return queryOptions({
    queryKey: todayKeys.undated(),
    queryFn: async (): Promise<WorkItem[]> => {
      const supabase = getSupabaseBrowserClient();
      const { data, error } = await supabase
        .from('v_work_items')
        .select(WORK_ITEM_COLUMNS)
        .eq('in_workload', true)
        .eq('undated', true)
        .order('course_id', { ascending: true })
        .order('title', { ascending: true });
      if (error) throw error;
      return (data ?? []) as unknown as WorkItem[];
    },
    staleTime: 5 * 60 * 1000,
  });
}

/** Card-facing course identities + meeting times/rooms. */
export function courseDisplayOptions() {
  return queryOptions({
    queryKey: todayKeys.courseDisplay(),
    queryFn: async (): Promise<CourseDisplay[]> => {
      const supabase = getSupabaseBrowserClient();
      const { data, error } = await supabase
        .from('v_course_display')
        .select('display_id, code, title, shell_ids, meetings, room_disputed, bb_url, card_note')
        .order('display_id', { ascending: true });
      if (error) throw error;
      return (data ?? []) as unknown as CourseDisplay[];
    },
    staleTime: 30 * 60 * 1000,
  });
}

/** The active term — for the term-week kicker. One row is expected. */
export function termOptions() {
  return queryOptions({
    queryKey: todayKeys.term(),
    queryFn: async (): Promise<Term | null> => {
      const supabase = getSupabaseBrowserClient();
      const { data, error } = await supabase
        .from('terms')
        .select('id, name, start_date, end_date')
        .order('start_date', { ascending: false })
        .limit(1)
        .maybeSingle();
      if (error) throw error;
      return (data ?? null) as unknown as Term | null;
    },
    staleTime: 24 * 60 * 60 * 1000,
  });
}

/**
 * The most recent sync run's timestamp, for the last-sync line (the reconciled
 * form of the old Needs-attention row). `v_data_freshness` is currently empty,
 * so this reads `sync_runs.ran_at` directly as the spec's fallback.
 */
export function lastSyncOptions() {
  return queryOptions({
    queryKey: todayKeys.lastSync(),
    queryFn: async (): Promise<string | null> => {
      const supabase = getSupabaseBrowserClient();
      const { data, error } = await supabase
        .from('sync_runs')
        .select('ran_at')
        .order('ran_at', { ascending: false })
        .limit(1)
        .maybeSingle();
      if (error) throw error;
      return data?.ran_at ?? null;
    },
    staleTime: 5 * 60 * 1000,
  });
}

const ISO_DATE = /^\d{4}-\d{2}-\d{2}$/;

/**
 * R3-1: where Home's Upcoming fetch starts. The term's first day when the term
 * row has one earlier than `fallbackIso` (this week's Monday), so the strip can
 * scroll back to the term's first week; otherwise the fallback. Read from the
 * term row already fetched for the kicker; no date is hard-coded.
 */
export function trackerWindowStart(term: Term | null | undefined, fallbackIso: string): string {
  const start = term?.start_date ?? '';
  if (!ISO_DATE.test(start)) return fallbackIso;
  return start < fallbackIso ? start : fallbackIso;
}

/* ---------------------------------------------------------------------------
 * Hooks
 * ------------------------------------------------------------------------ */

export function useWorkItemsWindow(
  from: string,
  to: string,
  options: { enabled?: boolean } = {},
) {
  return useQuery({ ...workItemsWindowOptions(from, to), enabled: options.enabled ?? true });
}

export function useUndatedWorkItems() {
  return useQuery(undatedWorkItemsOptions());
}

export function useCourseDisplay() {
  return useQuery(courseDisplayOptions());
}

export function useTerm() {
  return useQuery(termOptions());
}

export function useLastSync() {
  return useQuery(lastSyncOptions());
}

/* ---------------------------------------------------------------------------
 * Status quick-edit (T-06) — writes planner state, never the synced facts.
 * ------------------------------------------------------------------------ */

/**
 * The status vocabulary (S-1 / P-grades-7).
 *
 * This module used to declare its own: nine options in the menu and a second
 * label map that said "not started" and "missed" where the rest of the app was
 * heading for "not opened" and "DNF". `@/lib/progress-status` is now the only
 * one, PM-owned and frozen before the worker branches were cut. These are
 * re-exports so existing importers keep working and there is still exactly one
 * definition behind them.
 *
 * `STATUS_OPTIONS` is gone rather than re-exported: it named a nine-value menu,
 * and a name that lies is worse than a name that is missing. Menus take
 * `OFFERED_STATUSES` — or, better, `<StatusOptions>` from
 * `@/components/tracker/StatusSelect`, which also handles a stored retired
 * value.
 */
export {
  AUTO_GRADED_FROM,
  OFFERED_STATUSES,
  RETIRED_STATUS_FOLD,
  STATUS_LABEL,
  foldStatus,
  statusLabel,
  type OfferedStatus,
} from './progress-status';

interface StatusPatch {
  item: Pick<WorkItem, 'item_kind' | 'item_id'>;
  status: ProgressStatus;
}

/**
 * Change an item's status. Assignment items write `assignment_progress`,
 * reading items write `reading_progress` — the two planner-state tables that
 * a Blackboard sync never overwrites. Upsert (not update) because a handful of
 * items have no progress row yet; the tables' defaults fill priority/updated_at
 * on insert, and we stamp `updated_at` so an update refreshes it too.
 *
 * Optimistic: every cache that holds this item — Home's lists, the course
 * Stream's list, the popout's series strip and its planner row — is patched
 * immediately, rolled back on error and invalidated on settle. The fan-out
 * lives in `progress-cache.ts` so this mutation and `useSavePlanner` cannot
 * drift apart again.
 */
export function useSetItemStatus() {
  const queryClient = useQueryClient();

  return useMutation({
    mutationFn: async ({ item, status }: StatusPatch): Promise<void> => {
      const supabase = getSupabaseBrowserClient();
      const updated_at = new Date().toISOString();

      if (item.item_kind === 'reading') {
        const reading_id = Number(item.item_id);
        if (!Number.isFinite(reading_id)) {
          throw new Error(`reading item_id is not numeric: ${item.item_id}`);
        }
        const { error } = await supabase
          .from('reading_progress')
          .upsert({ reading_id, status, updated_at }, { onConflict: 'reading_id' });
        if (error) throw error;
      } else {
        const { error } = await supabase
          .from('assignment_progress')
          .upsert({ assignment_id: item.item_id, status, updated_at }, { onConflict: 'owner_id,assignment_id' });
        if (error) throw error;
      }
    },

    onMutate: async ({ item, status }: StatusPatch) => {
      const target = { item_kind: item.item_kind, item_id: item.item_id };
      await cancelProgressQueries(queryClient, target);
      return { snapshot: patchProgressCaches(queryClient, target, { status }) };
    },

    onError: (_err, _vars, context) => {
      restoreProgressCaches(queryClient, context?.snapshot);
    },

    onSettled: (_data, _error, { item }) => {
      invalidateProgressCaches(queryClient, {
        item_kind: item.item_kind,
        item_id: item.item_id,
      });
    },
  });
}

/* ---------------------------------------------------------------------------
 * Display helpers (pure — traceable to a row, no fabricated values)
 * ------------------------------------------------------------------------ */

/** Coerce a Postgres numeric (string from supabase-js) to a number, or 0. */
export function toNumber(value: number | string | null | undefined): number {
  if (value === null || value === undefined) return 0;
  const n = typeof value === 'number' ? value : Number(value);
  return Number.isFinite(n) ? n : 0;
}

/** 'GEO.103.lecture' -> 'GEO 103'. Course ids are dotted subject.number slugs. */
export function courseCodeFromId(courseId: string): string {
  const m = /^([A-Za-z]+)\.(\d+)/.exec(courseId);
  return m ? `${m[1]} ${m[2]}` : courseId;
}

/** Round effort to at most one decimal and drop a trailing '.0'. */
export function effortLabel(effort: number): string {
  const rounded = Math.round(effort * 10) / 10;
  const text = Number.isInteger(rounded) ? String(rounded) : rounded.toFixed(1);
  return `${text} pt${rounded === 1 ? '' : 's'}`;
}
