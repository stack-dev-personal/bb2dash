/**
 * bb2dash: the term archive's query layer (Phase 32, brief 132, migration 280).
 *
 * READS, all under the signed-in account's row security: `v_my_terms` (the account's terms with
 * their archive state), `term_course_records` (the frozen records) and the few `courses` columns the
 * Archive needs. The generated types predate 280, so every read goes through the untyped client and
 * every row is pinned by `term-archive.ts` before a screen sees it.
 *
 * WRITES go only through the four functions 280 adds (`archive_term`, `seal_term`, `reopen_term`,
 * `record_official_grade`), never a table write, so the database checks every value again.
 *
 * NOT MIGRATED. Until 280 is applied `v_my_terms` has no `archive_state` (PostgREST answers 42703),
 * and before 248 the view does not exist at all (42P01, or PGRST205 from the schema cache). Either
 * way the reads answer `notMigrated` instead of failing, the Archive says what it needs, and
 * nothing is narrowed: the current screens list every course, as they did before this phase.
 *
 * Cached data is plain JSON (arrays and objects); the Set the narrowing needs is built in a memo,
 * in `current-courses.ts`.
 */

import { queryOptions, useMutation, useQuery, useQueryClient } from '@tanstack/react-query';

import { termKeys } from './queries.terms';
import { untypedClient } from './queries.sync';
import {
  toArchiveCourse,
  toArchiveTerm,
  toCourseRecord,
  type ArchiveCourse,
  type ArchiveTerm,
  type CourseRecord,
  type SealRecord,
} from './term-archive';

export const archiveKeys = {
  all: () => ['archive'] as const,
  terms: () => ['archive', 'terms'] as const,
  courses: () => ['archive', 'courses'] as const,
  records: () => ['archive', 'records'] as const,
} as const;

export type MyTermsAnswer =
  | { readonly notMigrated: true; readonly terms: readonly ArchiveTerm[] }
  | { readonly notMigrated: false; readonly terms: readonly ArchiveTerm[] };

/** PostgREST and Postgres codes that mean "280 (or 248) is not on this database". */
const NOT_MIGRATED_CODES: readonly string[] = ['42703', '42P01', 'PGRST205', 'PGRST204'];

export function isNotMigrated(error: unknown): boolean {
  const code = (error as { code?: unknown } | null)?.code;
  return typeof code === 'string' && NOT_MIGRATED_CODES.includes(code);
}

const TERM_COLUMNS = 'id, name, start_date, end_date, status, sealed_at, wrap_up_until, archive_state';
const RECORD_COLUMNS =
  'term_id, course_id, code, title, credits, figure, bb_total, item_count, graded_item_count, synced_at, engine, official_grade, sealed_at';

/** The account's terms with their archive state. */
export function myTermsOptions() {
  return queryOptions({
    queryKey: archiveKeys.terms(),
    queryFn: async (): Promise<MyTermsAnswer> => {
      const { data, error } = await untypedClient()
        .from('v_my_terms')
        .select(TERM_COLUMNS)
        .order('end_date', { ascending: false });
      if (error) {
        if (isNotMigrated(error)) return { notMigrated: true, terms: [] };
        throw error;
      }
      return { notMigrated: false, terms: ((data ?? []) as unknown as Record<string, unknown>[]).map(toArchiveTerm) };
    },
    staleTime: 5 * 60 * 1000,
  });
}

/** Every course's term, parent, credits and whether Blackboard bound it. */
export function archiveCoursesOptions() {
  return queryOptions({
    queryKey: archiveKeys.courses(),
    queryFn: async (): Promise<ArchiveCourse[]> => {
      const read = (columns: string) => untypedClient().from('courses').select(columns).order('id', { ascending: true });
      let { data, error } = await read('id, term_id, parent_course_id, subject, number, title_short, credits, provisioning');
      // Before 230 there is no provisioning column: every course is a bound one.
      if (error && isNotMigrated(error)) {
        ({ data, error } = await read('id, term_id, parent_course_id, subject, number, title_short, credits'));
      }
      if (error) throw error;
      return ((data ?? []) as unknown as Record<string, unknown>[]).map(toArchiveCourse);
    },
    staleTime: 30 * 60 * 1000,
  });
}

/** Every frozen record the account has, across terms. */
export function termRecordsOptions() {
  return queryOptions({
    queryKey: archiveKeys.records(),
    queryFn: async (): Promise<CourseRecord[]> => {
      const { data, error } = await untypedClient()
        .from('term_course_records')
        .select(RECORD_COLUMNS)
        .order('term_id', { ascending: true })
        .order('course_id', { ascending: true });
      if (error) {
        if (isNotMigrated(error)) return [];
        throw error;
      }
      return ((data ?? []) as unknown as Record<string, unknown>[]).map(toCourseRecord);
    },
    staleTime: 5 * 60 * 1000,
  });
}

export function useMyTerms() {
  return useQuery(myTermsOptions());
}

export function useArchiveCourses(options: { enabled?: boolean } = {}) {
  return useQuery({ ...archiveCoursesOptions(), enabled: options.enabled ?? true });
}

export function useTermRecords(options: { enabled?: boolean } = {}) {
  return useQuery({ ...termRecordsOptions(), enabled: options.enabled ?? true });
}

/* ---------------------------------------------------------------------------
 * Writes: the four functions of migration 280
 * ------------------------------------------------------------------------ */

async function rpc(name: string, args: Record<string, unknown>): Promise<unknown> {
  const { data, error } = await untypedClient().rpc(name, args);
  if (error) throw new Error(error.message);
  return data;
}

function useInvalidateArchive() {
  const client = useQueryClient();
  return () => {
    void client.invalidateQueries({ queryKey: archiveKeys.all() });
    // Phase 27's screen and the rail read the same terms through their own keys.
    void client.invalidateQueries({ queryKey: termKeys.terms() });
  };
}

/** End the active term with no successor: it is archived and wraps up. */
export function useArchiveTerm() {
  const invalidate = useInvalidateArchive();
  return useMutation({
    mutationFn: async (termId: string) => String(await rpc('archive_term', { p_term_id: termId })),
    onSettled: invalidate,
  });
}

/** Seal an archived term with the records `buildSealRecords` made. */
export function useSealTerm() {
  const invalidate = useInvalidateArchive();
  return useMutation({
    mutationFn: async (a: { termId: string; records: readonly SealRecord[] }) =>
      Number(await rpc('seal_term', { p_term_id: a.termId, p_records: a.records })),
    onSettled: invalidate,
  });
}

/** Sync an archived term for some more days; unseals it. Returns the last day it is synced. */
export function useReopenTerm() {
  const invalidate = useInvalidateArchive();
  return useMutation({
    mutationFn: async (a: { termId: string; days: number }) =>
      String(await rpc('reopen_term', { p_term_id: a.termId, p_days: a.days })),
    onSettled: invalidate,
  });
}

/** Enter, change or clear a course's official grade, and optionally its credits. */
export function useRecordOfficialGrade() {
  const invalidate = useInvalidateArchive();
  return useMutation({
    mutationFn: async (a: { termId: string; courseId: string; grade: string | null; credits: number | null }) =>
      rpc('record_official_grade', {
        p_term_id: a.termId,
        p_course_id: a.courseId,
        p_grade: a.grade,
        p_credits: a.credits,
      }),
    onSettled: invalidate,
  });
}
