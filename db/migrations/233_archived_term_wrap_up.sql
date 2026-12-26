-- bb2dash :: db/migrations/233_archived_term_wrap_up.sql
-- Sprint 4, Phase 27 (new-semester onboarding). Block 230-239. Follows 230; independent of 231 and 232.
--
-- WHY. 230's activate_term archives the old term, and 230's sync_crawl_scope() names planned and active
-- terms only, so pressing "Make active" on Spring 2027 stops the Fall 2026 sync in the same moment. Fall
-- grades are due from faculty on 30 December and later scores do arrive, while Blackboard keeps the Fall
-- shells open to students until 31 January. "Make active" cannot be undone from the screen.
-- Migration 280 (Phase 32, the term archive) solves this in full, but it needs 248 and so the whole tenancy
-- cut-over. Stack (2026-12-26) chose this small step instead, so Spring can be made active on any day.
--
-- WHAT
--   1. term_close_date(date): Syracuse's rule, the last day of the month after the month the term ends in
--      (Fall, ending 15 December: 31 January). The same name, argument, body and volatility as 280's, whose
--      `create or replace` therefore still applies.
--   2. sync_crawl_scope(): 230's body plus one arm: an archived term is still crawled up to and including
--      its close date, by the New York calendar. Same return shape, same grants, so the sync container needs
--      no change.
--   3. Comments that said an archived term is no longer crawled.
--   4. A guard block.
--
-- WHAT IT DOES NOT DO. No term is activated or archived here, and no row is written. There is no "seal":
-- until 280, an archived term simply stops being crawled the day after its close date. After that date
-- Blackboard locks the shell, and 231 already keeps a locked course's stored rows as they were.
--
-- LATER. 248 drops sync_crawl_scope() and creates its own without this arm; 280 puts the arm back (and adds
-- the seal). Between those two an archived term is not crawled: apply 240 to 249 and 280 in one sitting if
-- that happens before the close date.
--
-- Additive: one function added, one body replaced in place; nothing dropped, no grant widened.

do $$
begin
  if to_regprocedure('public.sync_crawl_scope()') is null
     or (select md5(prosrc) from pg_proc where oid = to_regprocedure('public.sync_crawl_scope()'))
        <> '19f3a7e33738faaa416a470c347c2542' then
    raise exception '233: sync_crawl_scope is not 230''s body; apply 230 first, and nothing since may replace it';
  end if;
end $$;

-- =============================================================================================
-- 1. The day Blackboard closes a term's shells to students
-- =============================================================================================
create or replace function public.term_close_date(p_end date)
  returns date
  immutable
  language sql set search_path = '' as $$
  select (make_date(extract(year from p_end)::int, extract(month from p_end)::int, 1)
          + interval '2 months' - interval '1 day')::date;
$$;

comment on function public.term_close_date(date) is
  'Syracuse''s course duration rule: a shell closes to students on the last day of the month after the month the term ends in (Fall: 31 January). The last day an archived term is crawled (233).';

revoke all on function public.term_close_date(date) from public, anon;
grant execute on function public.term_close_date(date) to authenticated, service_role, db_test_runner;

-- =============================================================================================
-- 2. sync_crawl_scope: 230's body, and an archived term until its close date
-- =============================================================================================
create or replace function public.sync_crawl_scope()
  returns jsonb
  stable
  language sql security definer set search_path = public, pg_temp as $$
  -- since = the earliest start minus 23 days, until = the latest end plus 31 days, at 04:00Z (New
  -- York midnight in EDT): for FALL26 alone exactly the window the crawler had hard-coded
  -- (2026-08-01 to 2027-01-15).
  -- 233: an archived term stays in scope through its close date, so its last grades still arrive.
  select jsonb_build_object(
    'terms', coalesce(jsonb_agg(t.bb_term_name order by t.start_date), '[]'::jsonb),
    'since', to_char(min(t.start_date) - 23, 'YYYY-MM-DD') || 'T04:00:00.000Z',
    'until', to_char(max(t.end_date) + 31, 'YYYY-MM-DD') || 'T04:00:00.000Z')
    from terms t
   where t.bb_term_name is not null
     and (t.status in ('planned', 'active')
          or (t.status = 'archived'
              and (now() at time zone 'America/New_York')::date <= term_close_date(t.end_date)));
$$;

comment on function public.sync_crawl_scope() is
  'The crawl''s scope for the sync container: the Blackboard names of every planned and active term, and of '
  'an archived term up to its close date (term_close_date, 233), and one date window around them for the '
  'calendar read. Returns {terms, since, until}; terms is empty and the dates null when no term qualifies. '
  'SECURITY DEFINER; sync_runner (230, 233).';

-- =============================================================================================
-- 3. The comments that said otherwise
-- =============================================================================================
comment on column public.terms.status is
  'planned: entered ahead of Blackboard, crawled for its shells; active: the term the planner shows (one at most); archived: read-only history, still crawled until term_close_date(end_date), then no longer (230, 233).';
comment on function public.activate_term(text) is
  'Make a planned term the active one; the term active before it is archived (kept read-only, and still crawled until Blackboard closes it: 233). SECURITY INVOKER (230).';

-- =============================================================================================
-- 4. Guard
-- =============================================================================================
do $$
declare
  v_scope jsonb;
  v_missing text;
begin
  if term_close_date('2026-12-15') <> '2027-01-31' or term_close_date('2027-05-04') <> '2027-06-30'
     or term_close_date('2027-08-13') <> '2027-09-30' or term_close_date('2028-01-31') <> '2028-02-29' then
    raise exception 'FAIL 233: term_close_date is not the last day of the month after';
  end if;
  if not (select p.prosecdef from pg_proc p where p.oid = 'public.sync_crawl_scope()'::regprocedure)
     or not has_function_privilege('sync_runner', 'public.sync_crawl_scope()', 'execute')
     or has_function_privilege('authenticated', 'public.sync_crawl_scope()', 'execute')
     or has_function_privilege('anon', 'public.sync_crawl_scope()', 'execute')
     or has_function_privilege('anon', 'public.term_close_date(date)', 'execute') then
    raise exception 'FAIL 233: a function has the wrong security or the wrong rights';
  end if;
  -- Nothing that was crawled before this file may have left the scope.
  v_scope := sync_crawl_scope();
  select string_agg(t.bb_term_name, ', ') into v_missing
    from terms t
   where t.status in ('planned', 'active') and t.bb_term_name is not null
     and not (v_scope->'terms') ? t.bb_term_name;
  if v_missing is not null then
    raise exception 'FAIL 233: planned or active terms left the crawl scope: %', v_missing;
  end if;
end $$;
