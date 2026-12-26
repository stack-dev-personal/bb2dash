-- bb2dash :: db/tests/phase27_233_archived_term_wrap_up.sql
-- Sprint 4, Phase 27. Tests migration 233 (an archived term is crawled until its close date):
--
--   0. installed: the body, the rights
--   1. term_close_date: the last day of the month after, across a year end and a leap February
--   2. the rollover: activate_term archives the old term, and the old term stays in the crawl scope beside
--      the new one, with a window that covers both
--   3. the edge, by the New York calendar: a term whose close date is the end of this month is crawled, one
--      whose close date was the end of last month is not; an archived term with no Blackboard name never is;
--      an active term is crawled however old its dates are
--   4. what it is for: a score that posts after the rollover, in a course of the archived term, is folded
--   5. nothing in scope: an empty list and a null window, as 230 returned
--
-- RUN IT as postgres (db_test_runner cannot write terms, so scripts/db-test.mjs cannot run this unit, or 230 to
-- 232's): the file as it is, on a database with 233.
-- NOTHING IS COMMITTED: the last statement is `rollback`.

begin;

-- =============================================================================================
-- 0. Installed
-- =============================================================================================
do $$
begin
  if to_regprocedure('public.term_close_date(date)') is null
     or position('term_close_date' in (select prosrc from pg_proc
                                        where oid = to_regprocedure('public.sync_crawl_scope()'))) = 0 then
    raise exception 'FAIL phase27_233: migration 233 is not applied';
  end if;
  if not has_function_privilege('sync_runner', 'public.sync_crawl_scope()', 'execute')
     or has_function_privilege('authenticated', 'public.sync_crawl_scope()', 'execute')
     or has_function_privilege('anon', 'public.sync_crawl_scope()', 'execute')
     or has_function_privilege('anon', 'public.term_close_date(date)', 'execute') then
    raise exception 'FAIL 0: a function has the wrong rights';
  end if;
end $$;

-- =============================================================================================
-- 1. term_close_date
-- =============================================================================================
do $$
begin
  if term_close_date('2026-12-15') <> '2027-01-31' then raise exception 'FAIL 1: Fall 2026 closes on %', term_close_date('2026-12-15'); end if;
  if term_close_date('2027-05-04') <> '2027-06-30' then raise exception 'FAIL 1: a May term closes on %', term_close_date('2027-05-04'); end if;
  if term_close_date('2028-01-31') <> '2028-02-29' then raise exception 'FAIL 1: a leap February reads %', term_close_date('2028-01-31'); end if;
  if term_close_date(null) is not null then raise exception 'FAIL 1: no end date gave a close date'; end if;
end $$;

-- The fixture: the active term, whichever it is, ends on the last day of last month (New York), so it closes
-- on the last day of this month. The planned term is SPRING99.
create temp table _t33 as
  select (select id from terms where status = 'active') as old_id,
         (now() at time zone 'America/New_York')::date as today;

do $$
declare v_old text; v_today date;
begin
  select old_id, today into v_old, v_today from _t33;
  if v_old is null then raise exception 'FAIL setup: no active term'; end if;
  update terms set start_date = date_trunc('month', v_today)::date - 110,
                   end_date   = date_trunc('month', v_today)::date - 1
   where id = v_old;
  perform onboard_term('SPRING99', 'Spring 2099', '2099-01-12', '2099-05-08');
end $$;

-- =============================================================================================
-- 2. The rollover keeps the old term in scope
-- =============================================================================================
do $$
declare v_old terms%rowtype; v_s jsonb;
begin
  perform activate_term('SPRING99');
  select t.* into v_old from terms t join _t33 f on f.old_id = t.id;
  if v_old.status <> 'archived' then raise exception 'FAIL 2: the old term reads %', v_old.status; end if;
  v_s := sync_crawl_scope();
  if v_s->'terms' <> jsonb_build_array(v_old.bb_term_name, 'Spring 2099') then
    raise exception 'FAIL 2: after the rollover the scope reads %', v_s;
  end if;
  if v_s->>'since' <> to_char(v_old.start_date - 23, 'YYYY-MM-DD') || 'T04:00:00.000Z'
     or v_s->>'until' <> '2099-06-08T04:00:00.000Z' then
    raise exception 'FAIL 2: the window does not cover both terms: %', v_s;
  end if;
end $$;

-- =============================================================================================
-- 3. The edge
-- =============================================================================================
do $$
declare v_old text; v_name text; v_today date; v_last date;
begin
  select f.old_id, t.bb_term_name, f.today into v_old, v_name, v_today from _t33 f join terms t on t.id = f.old_id;

  -- One day earlier in the month before last: it closed on the last day of last month.
  v_last := (date_trunc('month', v_today) - interval '1 month')::date - 1;
  update terms set start_date = v_last - 100, end_date = v_last where id = v_old;
  if term_close_date(v_last) <> date_trunc('month', v_today)::date - 1 then
    raise exception 'FAIL 3: the fixture''s close date is %', term_close_date(v_last);
  end if;
  if (sync_crawl_scope()->'terms') ? v_name then
    raise exception 'FAIL 3: a term past its close date is still crawled';
  end if;

  -- The next day it ends one month later, and is crawled again.
  update terms set end_date = v_last + 1 where id = v_old;
  if not (sync_crawl_scope()->'terms') ? v_name then
    raise exception 'FAIL 3: a term that closes at the end of this month is not crawled';
  end if;

  -- No Blackboard name: nothing the crawler could match, so it is left out.
  update terms set bb_term_name = null where id = v_old;
  if sync_crawl_scope()->'terms' <> '["Spring 2099"]'::jsonb then
    raise exception 'FAIL 3: a term with no Blackboard name changed the scope: %', sync_crawl_scope();
  end if;
  update terms set bb_term_name = v_name where id = v_old;

  -- An active term does not depend on its dates.
  update terms set start_date = '2019-01-14', end_date = '2019-05-07' where id = 'SPRING99';
  if not (sync_crawl_scope()->'terms') ? 'Spring 2099' then
    raise exception 'FAIL 3: an active term with old dates left the scope';
  end if;
  update terms set start_date = '2099-01-12', end_date = '2099-05-08' where id = 'SPRING99';
end $$;

-- =============================================================================================
-- 4. A score that posts after the rollover lands
-- =============================================================================================
do $$
declare v_run uuid := gen_random_uuid(); v_course record; v_sync bigint; v_score numeric; v_state text;
begin
  select c.id, c.bb_id into v_course
    from courses c join _t33 f on f.old_id = c.term_id
   where c.bb_id is not null and c.parent_course_id is null order by c.id limit 1;
  if v_course.id is null then raise exception 'FAIL setup 4: the archived term has no bound course'; end if;

  insert into agent_requests (kind, scope, state, claimed_by, claimed_at, run_id)
  values ('sync', 'all', 'claimed', 'sync-runner', now(), v_run);
  insert into bb_raw (run_id, bb_course_id, kind, payload)
  values (v_run, v_course.bb_id, 'course', jsonb_build_object(
            'course', jsonb_build_object('id', v_course.bb_id, 'name', 'Fixture'),
            'gradebook', jsonb_build_array(jsonb_build_object(
              'columnId', '_t33_col_1', 'name', 'Phase 27 fixture final', 'possible', 100,
              'effectiveScore', 91, 'manualScore', 91, 'visible', true, 'gradesReleased', true,
              'displayGrade', jsonb_build_object('score', 91)))));
  v_sync := run_transform(v_run, 'manual');

  select status into v_state from sync_stage_runs where sync_run_id = v_sync and stage = 'gradebook';
  select g.effective_score into v_score from bb_gradebook g
   where g.course_id = v_course.id and g.column_id = '_t33_col_1' order by g.seen_at desc limit 1;
  if v_state is distinct from 'ok' or v_score is distinct from 91 then
    raise exception 'FAIL 4: a late score in the archived term did not land (stage %, score %)', v_state, v_score;
  end if;
  if (select t.status from terms t join _t33 f on f.old_id = t.id) <> 'archived'
     or (select count(*) from terms where status = 'active') <> 1 then
    raise exception 'FAIL 4: folding the archived term''s crawl changed a term''s state';
  end if;
end $$;

-- =============================================================================================
-- 5. Nothing in scope
-- =============================================================================================
do $$
declare v_s jsonb;
begin
  update terms set status = 'archived', start_date = '2019-01-14', end_date = '2019-05-07';
  v_s := sync_crawl_scope();
  if v_s->'terms' <> '[]'::jsonb or v_s->'since' <> 'null'::jsonb or v_s->'until' <> 'null'::jsonb then
    raise exception 'FAIL 5: with every term closed the scope reads %', v_s;
  end if;
end $$;

select 'phase27_233_archived_term_wrap_up: PASS' as result;

rollback;
