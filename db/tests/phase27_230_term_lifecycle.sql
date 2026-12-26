-- bb2dash :: db/tests/phase27_230_term_lifecycle.sql
-- Sprint 4, Phase 27 (new-semester onboarding; intake 122). Tests migration 230:
--
--   0. installed and shaped: the columns, FALL26 active, every existing course bound, the step before
--      stage_courses, the privileges
--   1. onboard_term and provision_course: a planned term T99SP ("Spring 2099", SPRING99), two expected
--      courses (one whose number is taken in another term gets the term code), the refusals (a bad
--      code, a bad section, an archived term), entering a course again corrects it
--   2. sync_crawl_scope names the planned term with the active one, and widens the window
--   3. run_transform on a fixture crawl: a shell named IST.999.M001.SPRING99.<title> binds to its
--      expected course (bb_id, bb_url, bound, bound_at), stage_courses then resolves it (no
--      "matches no course" question for it), and the stage 'bind_courses' is recorded before
--      'courses'; a shell for a code nobody entered still raises the question
--   4. withdraw_expected_course deletes an expected course and never a bound one
--   5. activate_term archives the old active term; an archived term leaves the crawl scope after its close
--      date (233); an archived term refuses to be reactivated
--
-- RUN IT: `node scripts/db-test.mjs --only phase27_230_term_lifecycle.sql`.
-- NOTHING IS COMMITTED: the last statement is `rollback`.

begin;

-- =============================================================================================
-- 0. Installed and shaped
-- =============================================================================================
do $$
declare v_src text;
begin
  if to_regprocedure('public.bind_expected_courses(uuid)') is null
     or to_regprocedure('public.sync_crawl_scope()') is null then
    raise exception 'FAIL phase27_230: migration 230 is not applied';
  end if;
  if (select status from terms where id = 'FALL26') is distinct from 'active'
     and not exists (select 1 from terms where status = 'active') then
    raise exception 'FAIL 0: no active term';
  end if;
  if exists (select 1 from courses where provisioning = 'bound' and bb_id is null and bound_at is not null) then
    raise exception 'FAIL 0: a bound course without a shell carries bound_at';
  end if;
  select p.prosrc into v_src from pg_proc p where p.oid = 'public.run_transform(uuid, text)'::regprocedure;
  if position('bind_expected_courses(p_run_id)' in v_src) = 0
     or position('bind_expected_courses(p_run_id)' in v_src) > position('stage_courses(p_run_id, v_id)' in v_src) then
    raise exception 'FAIL 0: run_transform does not bind expected courses before stage_courses';
  end if;
  if not (select p.prosecdef from pg_proc p where p.oid = 'public.bind_expected_courses(uuid)'::regprocedure)
     or (select p.prosecdef from pg_proc p where p.oid = 'public.provision_course(text, text, text, text, text, course_kind, numeric, text, text)'::regprocedure)
     or has_function_privilege('anon', 'public.bind_expected_courses(uuid)', 'execute')
     or has_function_privilege('authenticated', 'public.bind_expected_courses(uuid)', 'execute')
     or has_function_privilege('authenticated', 'public.sync_crawl_scope()', 'execute')
     or not has_function_privilege('sync_runner', 'public.sync_crawl_scope()', 'execute')
     or has_function_privilege('sync_runner', 'public.provision_course(text, text, text, text, text, course_kind, numeric, text, text)', 'execute')
     or has_function_privilege('anon', 'public.provision_course(text, text, text, text, text, course_kind, numeric, text, text)', 'execute') then
    raise exception 'FAIL 0: a function has the wrong rights or the wrong security';
  end if;
end $$;

-- =============================================================================================
-- 1. onboard_term and provision_course
-- =============================================================================================
do $$
declare
  v_id text;
  v_id2 text;
  v_refused boolean;
begin
  if onboard_term('spring99', 'Spring 2099', '2099-01-12', '2099-05-08') <> 'SPRING99' then
    raise exception 'FAIL 1: onboard_term did not return the code';
  end if;
  if (select status from terms where id = 'SPRING99') <> 'planned'
     or (select bb_term_name from terms where id = 'SPRING99') <> 'Spring 2099' then
    raise exception 'FAIL 1: the term is not planned under its Blackboard name';
  end if;

  v_id := provision_course('SPRING99', 'ist', '999', 'm001', 'Phase 27 Fixture Seminar', 'lecture', 3,
                           'Hinds 117', 'MW 9:30-10:50 AM');
  if v_id <> 'IST.999' then raise exception 'FAIL 1: expected id IST.999, got %', v_id; end if;
  if (select bb_course_id || '|' || provisioning || '|' || coalesce(bb_id, '-') from courses where id = v_id)
     <> 'IST.999.M001.SPRING99|expected|-' then
    raise exception 'FAIL 1: the expected row reads %', (select row_to_json(c) from courses c where id = v_id);
  end if;

  -- A number already used by a Fall course takes the term code.
  v_id2 := provision_course('SPRING99', 'IST', '323', 'M005', 'Fixture Repeat', 'lecture');
  if v_id2 <> 'IST.323.SPRING99' then raise exception 'FAIL 1: expected IST.323.SPRING99, got %', v_id2; end if;

  -- Entering it again corrects it and returns the same id. (Two statements: a subquery in the
  -- same expression as the call reads the snapshot from before the call's update.)
  v_id := provision_course('SPRING99', 'IST', '999', 'M001', 'Phase 27 Fixture Seminar II');
  if v_id <> 'IST.999'
     or (select title_short from courses where id = 'IST.999') <> 'Phase 27 Fixture Seminar II' then
    raise exception 'FAIL 1: entering a course again did not correct it';
  end if;

  v_refused := false;
  begin perform onboard_term('SPRING', 'x', '2099-01-01', '2099-02-01');
  exception when sqlstate '22023' then v_refused := true; end;
  if not v_refused then raise exception 'FAIL 1: a bad term code was accepted'; end if;

  v_refused := false;
  begin perform provision_course('SPRING99', 'IST', '999', 'M-01', 'x');
  exception when sqlstate '22023' then v_refused := true; end;
  if not v_refused then raise exception 'FAIL 1: a bad section was accepted'; end if;
end $$;

-- =============================================================================================
-- 2. sync_crawl_scope
-- =============================================================================================
do $$
declare v_s jsonb;
begin
  v_s := sync_crawl_scope();
  if not (v_s->'terms') ? 'Spring 2099' then
    raise exception 'FAIL 2: the planned term is not in the crawl scope: %', v_s;
  end if;
  if v_s->>'until' <> '2099-06-08T04:00:00.000Z' then
    raise exception 'FAIL 2: the window does not reach the planned term: %', v_s;
  end if;
end $$;

-- =============================================================================================
-- 3. run_transform binds the shell
-- =============================================================================================
do $$
declare
  v_run uuid := gen_random_uuid();
  v_id  bigint;
  v_c   record;
  v_bc  timestamptz;
  v_cs  timestamptz;
  v_cnt jsonb;
begin
  insert into agent_requests (kind, scope, state, claimed_by, claimed_at, run_id)
  values ('sync', 'all', 'claimed', 'sync-runner', now(), v_run);
  insert into bb_raw (run_id, bb_course_id, kind, payload)
  values (v_run, null, 'memberships', jsonb_build_object('results', jsonb_build_array(
            jsonb_build_object('id', '_t30_shell_1', 'name', 'IST.999.M001.SPRING99.Fixture Seminar', 'termName', 'Spring 2099'),
            jsonb_build_object('id', '_t30_shell_2', 'name', 'IST.998.M001.SPRING99.Nobody Entered This', 'termName', 'Spring 2099')))),
         (v_run, '_t30_shell_1', 'course', jsonb_build_object('course', jsonb_build_object(
            'id', '_t30_shell_1', 'name', 'IST.999.M001.SPRING99.Fixture Seminar', 'courseId', '99999.1291'))),
         -- no name in the payload: the run's memberships row supplies it
         (v_run, '_t30_shell_2', 'course', '{}'::jsonb);

  v_id := run_transform(v_run, 'manual');

  select * into v_c from courses where id = 'IST.999';
  if v_c.bb_id is distinct from '_t30_shell_1' or v_c.provisioning <> 'bound' or v_c.bound_at is null
     or v_c.bb_url <> 'https://blackboard.syracuse.edu/ultra/courses/_t30_shell_1/outline' then
    raise exception 'FAIL 3: the shell did not bind: %', row_to_json(v_c);
  end if;
  if v_c.title_bb <> 'Fixture Seminar' then
    raise exception 'FAIL 3: stage_courses did not take the shell''s title (got %)', v_c.title_bb;
  end if;
  if exists (select 1 from attention_items where ref = 'shell:_t30_shell_1') then
    raise exception 'FAIL 3: the bound shell still raised "matches no course"';
  end if;
  if not exists (select 1 from attention_items where ref = 'shell:_t30_shell_2') then
    raise exception 'FAIL 3: a shell nobody entered did not raise its question';
  end if;

  select started_at, counts into v_bc, v_cnt from sync_stage_runs where sync_run_id = v_id and stage = 'bind_courses' and status = 'ok';
  select started_at into v_cs from sync_stage_runs where sync_run_id = v_id and stage = 'courses' order by started_at limit 1;
  if v_bc is null then raise exception 'FAIL 3: no ok stage bind_courses'; end if;
  if v_cs is not null and v_bc > v_cs then raise exception 'FAIL 3: bind_courses ran after courses'; end if;
  if (v_cnt->>'bound')::int <> 1 or (v_cnt->>'unmatched')::int <> 1 then
    raise exception 'FAIL 3: bind_courses counts read %', v_cnt;
  end if;

  -- Idempotent: binding the same run again binds nothing more.
  if (bind_expected_courses(v_run)->>'bound')::int <> 0 then
    raise exception 'FAIL 3: a second bind bound again';
  end if;
end $$;

-- =============================================================================================
-- 4. withdraw_expected_course
-- =============================================================================================
do $$
begin
  if withdraw_expected_course('IST.999') then
    raise exception 'FAIL 4: a bound course was withdrawn';
  end if;
  if not withdraw_expected_course('IST.323.SPRING99') then
    raise exception 'FAIL 4: an expected course was not withdrawn';
  end if;
  if exists (select 1 from courses where id = 'IST.323.SPRING99') then
    raise exception 'FAIL 4: the withdrawn course is still there';
  end if;
end $$;

-- =============================================================================================
-- 5. activate_term
-- =============================================================================================
do $$
declare
  v_old text;
  v_refused boolean := false;
begin
  select id into v_old from terms where status = 'active';
  perform activate_term('SPRING99');
  if (select status from terms where id = 'SPRING99') <> 'active'
     or (v_old is not null and (select status from terms where id = v_old) <> 'archived')
     or (select count(*) from terms where status = 'active') <> 1 then
    raise exception 'FAIL 5: activation did not leave one active term and the old one archived';
  end if;
  -- Since 233 an archived term is crawled until its close date; phase27_233 tests that edge.
  if v_old is not null
     and (sync_crawl_scope()->'terms') ? (select bb_term_name from terms where id = v_old)
         <> (select (now() at time zone 'America/New_York')::date <= term_close_date(end_date) from terms where id = v_old) then
    raise exception 'FAIL 5: an archived term is crawled past its close date, or dropped before it';
  end if;
  if v_old is not null then
    begin perform activate_term(v_old);
    exception when sqlstate '55000' then v_refused := true; end;
    if not v_refused then raise exception 'FAIL 5: an archived term was reactivated'; end if;
  end if;
end $$;

select 'phase27_230_term_lifecycle: PASS' as result;

rollback;
