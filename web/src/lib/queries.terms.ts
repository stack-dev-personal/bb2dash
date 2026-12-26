/**
 * Phase 27 (migration 230): terms and the courses entered ahead of Blackboard.
 *
 * Reads `terms` and `courses` under the owner's row security and writes only through the four
 * SECURITY INVOKER functions 230 adds (onboard_term, provision_course, withdraw_expected_course,
 * activate_term), so the database checks every shape again. The generated types predate 230, so the
 * calls go through the untyped client and every row is checked here before the screen sees it.
 *
 * Until 230 is applied, `terms.status` does not exist and PostgREST answers 42703; `useTerms`
 * reports that as `notMigrated` instead of an error, so a preview against prod shows an honest
 * notice rather than a broken page.
 */

import { queryOptions, useMutation, useQuery, useQueryClient } from '@tanstack/react-query';

import { queryKeys } from './queries';
import { untypedClient } from './queries.sync';
import type { CourseKind } from './schedule-parse';

export const TERM_STATUSES = ['planned', 'active', 'archived'] as const;
export type TermStatus = (typeof TERM_STATUSES)[number];
export const PLANNED_TERM = TERM_STATUSES[0];

export interface Term {
  id: string;
  name: string;
  startDate: string;
  endDate: string;
  status: TermStatus;
  bbTermName: string | null;
  /** The term was created from Blackboard's course list and its dates are the season's estimate (232). */
  datesEstimated: boolean;
}

export interface TermCourse {
  id: string;
  subject: string;
  number: string;
  section: string;
  title: string;
  kind: string;
  credits: number | null;
  scheduleText: string | null;
  provisioning: 'expected' | 'bound';
  boundAt: string | null;
  /** What the last crawl found on Blackboard (231): open, locked (listed but not open yet), or not said. */
  bbAccess: 'open' | 'locked' | null;
}

export type TermsAnswer = { notMigrated: true; terms: [] } | { notMigrated: false; terms: Term[] };

export const termKeys = {
  terms: () => ['terms'] as const,
  courses: (termId: string) => ['terms', termId, 'courses'] as const,
} as const;

const UNDEFINED_COLUMN = '42703';
const TERM_COLUMNS = 'id, name, start_date, end_date, status, bb_term_name';
const TERM_COURSE_COLUMNS = 'id, subject, number, section, title_short, kind, credits, schedule_text, provisioning, bound_at';

function errorCode(error: unknown): string | null {
  const code = (error as { code?: unknown } | null)?.code;
  return typeof code === 'string' ? code : null;
}

function text(value: unknown, what: string): string {
  if (typeof value !== 'string') throw new Error(`${what} is not text`);
  return value;
}

export function toTerm(row: Record<string, unknown>): Term {
  const status = text(row.status, 'terms.status') as TermStatus;
  if (!TERM_STATUSES.includes(status)) throw new Error(`terms.status ${JSON.stringify(row.status)} is not a known state`);
  return {
    id: text(row.id, 'terms.id'),
    name: text(row.name, 'terms.name'),
    startDate: text(row.start_date, 'terms.start_date'),
    endDate: text(row.end_date, 'terms.end_date'),
    status,
    bbTermName: typeof row.bb_term_name === 'string' ? row.bb_term_name : null,
    datesEstimated: row.dates_estimated === true,
  };
}

export function toTermCourse(row: Record<string, unknown>): TermCourse {
  const provisioning = row.provisioning === 'expected' ? 'expected' : 'bound';
  return {
    id: text(row.id, 'courses.id'),
    subject: text(row.subject, 'courses.subject'),
    number: text(row.number, 'courses.number'),
    section: text(row.section, 'courses.section'),
    title: text(row.title_short, 'courses.title_short'),
    kind: text(row.kind, 'courses.kind'),
    credits: row.credits === null || row.credits === undefined ? null : Number(row.credits),
    scheduleText: typeof row.schedule_text === 'string' ? row.schedule_text : null,
    provisioning,
    boundAt: typeof row.bound_at === 'string' ? row.bound_at : null,
    bbAccess: row.bb_access === 'open' || row.bb_access === 'locked' ? row.bb_access : null,
  };
}

export function termsOptions() {
  return queryOptions({
    queryKey: termKeys.terms(),
    queryFn: async (): Promise<TermsAnswer> => {
      const read = (columns: string) =>
        untypedClient().from('terms').select(columns).order('start_date', { ascending: true });
      let { data, error } = await read(`${TERM_COLUMNS}, dates_estimated`);
      // Before migration 232 there is no dates_estimated: read without it (every term's dates are its own).
      if (error && errorCode(error) === UNDEFINED_COLUMN) ({ data, error } = await read(TERM_COLUMNS));
      if (error) {
        if (errorCode(error) === UNDEFINED_COLUMN) return { notMigrated: true, terms: [] };
        throw error;
      }
      return { notMigrated: false, terms: ((data ?? []) as unknown as Record<string, unknown>[]).map(toTerm) };
    },
  });
}

export function termCoursesOptions(termId: string) {
  return queryOptions({
    queryKey: termKeys.courses(termId),
    queryFn: async (): Promise<TermCourse[]> => {
      const read = (columns: string) =>
        untypedClient()
          .from('courses')
          .select(columns)
          .eq('term_id', termId)
          .order('subject', { ascending: true })
          .order('number', { ascending: true })
          .order('section', { ascending: true });
      let { data, error } = await read(`${TERM_COURSE_COLUMNS}, bb_access`);
      // Before migration 231 there is no bb_access: read without it, and every course's access is unknown.
      if (error && errorCode(error) === UNDEFINED_COLUMN) ({ data, error } = await read(TERM_COURSE_COLUMNS));
      if (error) throw error;
      return ((data ?? []) as unknown as Record<string, unknown>[]).map(toTermCourse);
    },
  });
}

export function useTerms() {
  return useQuery(termsOptions());
}

export function useTermCourses(termId: string | null) {
  return useQuery({ ...termCoursesOptions(termId ?? ''), enabled: termId !== null });
}

async function rpc(name: string, args: Record<string, unknown>): Promise<unknown> {
  const { data, error } = await untypedClient().rpc(name, args);
  if (error) throw new Error(error.message);
  return data;
}

export interface NewTerm {
  code: string;
  name: string;
  start: string;
  end: string;
}

export interface NewCourse {
  subject: string;
  number: string;
  section: string;
  title: string;
  kind: CourseKind;
  credits: number | null;
  location: string | null;
  schedule: string | null;
}

/** onboard_term, then provision_course for each row in order; returns the course ids. */
export async function saveTermAndCourses(term: NewTerm, courses: readonly NewCourse[]): Promise<string[]> {
  const termId = String(await rpc('onboard_term', { p_code: term.code, p_name: term.name, p_start: term.start, p_end: term.end }));
  const ids: string[] = [];
  for (const c of courses) {
    ids.push(
      String(
        await rpc('provision_course', {
          p_term_id: termId,
          p_subject: c.subject,
          p_number: c.number,
          p_section: c.section,
          p_title: c.title,
          p_kind: c.kind,
          p_credits: c.credits,
          p_location: c.location,
          p_schedule_text: c.schedule,
        }),
      ),
    );
  }
  return ids;
}

function useInvalidateTerms() {
  const client = useQueryClient();
  return () => {
    void client.invalidateQueries({ queryKey: termKeys.terms() });
    void client.invalidateQueries({ queryKey: queryKeys.courses() });
  };
}

export function useSaveTermAndCourses() {
  const invalidate = useInvalidateTerms();
  return useMutation({
    mutationFn: (a: { term: NewTerm; courses: NewCourse[] }) => saveTermAndCourses(a.term, a.courses),
    onSettled: invalidate,
  });
}

export function useWithdrawCourse() {
  const invalidate = useInvalidateTerms();
  return useMutation({
    mutationFn: async (courseId: string) => (await rpc('withdraw_expected_course', { p_course_id: courseId })) === true,
    onSettled: invalidate,
  });
}

export function useActivateTerm() {
  const invalidate = useInvalidateTerms();
  return useMutation({
    mutationFn: async (termId: string) => String(await rpc('activate_term', { p_term_id: termId })),
    onSettled: invalidate,
  });
}
