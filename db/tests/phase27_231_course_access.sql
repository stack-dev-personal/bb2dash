-- bb2dash :: db/tests/phase27_231_course_access.sql
-- Sprint 4, Phase 27. Tests migration 231 (a course visible on Blackboard but locked):
--
--   0. installed: the columns, the check, the step still before stage_courses
--   1. a locked shell binds: a run carrying only a 'course_locked' row for IST.997.M001.SPRING99 binds
--      it to its expected course and records bb_access 'locked'; no "matches no course" question for
--      it, and a locked shell nobody entered raises none either (it asks once it opens)
--   2. the course opens: a later run's 'course' row turns it 'open', and the count says so; the same
--      run again changes nothing
--   3. the other path, open first: an expected course whose first row is a full 'course' row binds and
--      reads 'open' at once, never 'locked'
--   4. a stored course that locks later: a 'course_locked' row for a bound course with content marks it
--      'locked' and leaves every bb_content row as it was (no missing_since stamped)
--   5. transform_tick folds a registered crawl whose only course row is 'course_locked' (memberships,
--      one locked course, calendar); before 231 it would wait forever
--
-- RUN IT: `node scripts/db-test.mjs --only phase27_231_course_access.sql`.
-- NOTHING IS COMMITTED: the last statement is `rollback`.

begin;

-- =============================================================================================
-- 0. Installed
-- =============================================================================================
do $$
declare v_src text;
begin
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'courses' and column_name = 'bb_access') then
    raise exception 'FAIL phase27_231: migration 231 is not applied';
  end if;
  select p.prosrc into v_src from pg_proc p where p.oid = 'public.run_transform(uuid, text)'::regprocedure;
  if position('bind_expected_courses(p_run_id)' in v_src) = 0
     or position('bind_expected_courses(p_run_id)' in v_src) > position('stage_courses(p_run_id, v_id)' in v_src) then
    raise exception 'FAIL 0: run_transform does not run bind_expected_courses before stage_courses';
  end if;
  begin
    update courses set bb_access = 'maybe' where id = (select id from courses limit 1);
    raise exception 'FAIL 0: bb_access took a value outside open / locked';
  exception when check_violation then null;
  end;
end $$;

-- Fixture term and courses.
select onboard_term('SPRING99', 'Spring 2099', '2099-01-12', '2099-05-08');
select provision_course('SPRING99', 'IST', '997', 'M001', 'Locked First Fixture');
select provision_course('SPRING99', 'IST', '996', 'M001', 'Open First Fixture');

-- =============================================================================================
-- 1. A locked shell binds and reads 'locked'
-- =============================================================================================
do $$
declare
  v_run uuid := gen_random_uuid();
  v_id bigint;
begin
  insert into agent_requests (kind, scope, state, claimed_by, claimed_at, run_id)
  values ('sync', 'all', 'claimed', 'sync-runner', now(), v_run);
  insert into bb_raw (run_id, bb_course_id, kind, payload)
  values (v_run, null, 'memberships', jsonb_build_object('results', jsonb_build_array(
            jsonb_build_object('id', '_t31_locked_1', 'name', 'IST.997.M001.SPRING99.Locked First Fixture', 'termName', 'Spring 2099'),
            jsonb_build_object('id', '_t31_locked_2', 'name', 'IST.995.M001.SPRING99.Nobody Entered This', 'termName', 'Spring 2099')))),
         (v_run, '_t31_locked_1', 'course_locked', jsonb_build_object('locked', true, 'status', 403, 'course', jsonb_build_object(
            'id', '_t31_locked_1', 'name', 'IST.997.M001.SPRING99.Locked First Fixture'))),
         (v_run, '_t31_locked_2', 'course_locked', jsonb_build_object('locked', true, 'status', 403, 'course', jsonb_build_object(
            'id', '_t31_locked_2', 'name', 'IST.995.M001.SPRING99.Nobody Entered This')));
  v_id := run_transform(v_run, 'manual');
  if (select counts->>'locked' from sync_stage_runs where sync_run_id = v_id and stage = 'bind_courses' and status = 'ok') <> '1' then
    raise exception 'FAIL 1: bind_courses counts read %',
      (select counts from sync_stage_runs where sync_run_id = v_id and stage = 'bind_courses');
  end if;
end $$;

do $$
declare v_c record;
begin
  select * into v_c from courses where id = 'IST.997';
  if v_c.bb_id is distinct from '_t31_locked_1' or v_c.provisioning <> 'bound'
     or v_c.bb_access is distinct from 'locked' or v_c.bb_access_at is null then
    raise exception 'FAIL 1: the locked shell did not bind as locked: %', row_to_json(v_c);
  end if;
  if exists (select 1 from attention_items where ref in ('shell:_t31_locked_1', 'shell:_t31_locked_2')) then
    raise exception 'FAIL 1: a locked shell raised "matches no course"';
  end if;
end $$;

-- =============================================================================================
-- 2. The course opens
-- =============================================================================================
do $$
declare
  v_run uuid := gen_random_uuid();
  v_id bigint;
  v_cnt jsonb;
begin
  insert into agent_requests (kind, scope, state, claimed_by, claimed_at, run_id)
  values ('sync', 'all', 'claimed', 'sync-runner', now(), v_run);
  insert into bb_raw (run_id, bb_course_id, kind, payload)
  values (v_run, '_t31_locked_1', 'course', jsonb_build_object('course', jsonb_build_object(
            'id', '_t31_locked_1', 'name', 'IST.997.M001.SPRING99.Locked First Fixture', 'courseId', '99997.1291')));
  v_id := run_transform(v_run, 'manual');
  select counts into v_cnt from sync_stage_runs where sync_run_id = v_id and stage = 'bind_courses' and status = 'ok';
  if (v_cnt->>'opened')::int <> 1 or (v_cnt->>'bound')::int <> 0 then
    raise exception 'FAIL 2: bind_courses counts read %', v_cnt;
  end if;
  if (bind_expected_courses(v_run)->>'opened')::int <> 0 then
    raise exception 'FAIL 2: the same run opened the course again';
  end if;
end $$;

do $$
begin
  if (select bb_access from courses where id = 'IST.997') is distinct from 'open' then
    raise exception 'FAIL 2: the opened course reads %', (select bb_access from courses where id = 'IST.997');
  end if;
end $$;

-- =============================================================================================
-- 3. Open first: never locked
-- =============================================================================================
do $$
declare v_run uuid := gen_random_uuid();
begin
  insert into agent_requests (kind, scope, state, claimed_by, claimed_at, run_id)
  values ('sync', 'all', 'claimed', 'sync-runner', now(), v_run);
  insert into bb_raw (run_id, bb_course_id, kind, payload)
  values (v_run, '_t31_open_1', 'course', jsonb_build_object('course', jsonb_build_object(
            'id', '_t31_open_1', 'name', 'IST.996.M001.SPRING99.Open First Fixture', 'courseId', '99996.1291')));
  perform run_transform(v_run, 'manual');
end $$;

do $$
declare v_c record;
begin
  select * into v_c from courses where id = 'IST.996';
  if v_c.bb_id is distinct from '_t31_open_1' or v_c.bb_access is distinct from 'open' then
    raise exception 'FAIL 3: the open-first course reads %', row_to_json(v_c);
  end if;
end $$;

-- =============================================================================================
-- 4. A stored course that locks later keeps its content
-- =============================================================================================
create temp table _t31_before as
  select c.id, c.bb_id, (select count(*) from bb_content b where b.course_id = c.id) as items,
         (select count(*) from bb_content b where b.course_id = c.id and b.detail ? 'missing_since') as missing
    from courses c
   where c.bb_id is not null and exists (select 1 from bb_content b where b.course_id = c.id)
   order by c.id
   limit 1;

do $$
declare
  v_run uuid := gen_random_uuid();
  v_bb text := (select bb_id from _t31_before);
begin
  if v_bb is null then
    raise notice 'SKIP 4: no stored course with content in this database';
    return;
  end if;
  insert into agent_requests (kind, scope, state, claimed_by, claimed_at, run_id)
  values ('sync', 'all', 'claimed', 'sync-runner', now(), v_run);
  insert into bb_raw (run_id, bb_course_id, kind, payload)
  values (v_run, v_bb, 'course_locked', jsonb_build_object('locked', true, 'status', 403,
            'course', jsonb_build_object('id', v_bb)));
  perform run_transform(v_run, 'manual');
end $$;

do $$
declare v_b record;
begin
  select * into v_b from _t31_before;
  if v_b.id is null then return; end if;
  if (select bb_access from courses where id = v_b.id) is distinct from 'locked' then
    raise exception 'FAIL 4: the stored course did not read locked';
  end if;
  if (select count(*) from bb_content b where b.course_id = v_b.id) <> v_b.items
     or (select count(*) from bb_content b where b.course_id = v_b.id and b.detail ? 'missing_since') <> v_b.missing then
    raise exception 'FAIL 4: a locked run changed the stored content of %', v_b.id;
  end if;
end $$;

-- =============================================================================================
-- 5. A crawl with no course row folds (every course locked)
-- =============================================================================================
create temp table _t31_run5 as select gen_random_uuid() as run_id;

do $$
declare v_run uuid := (select run_id from _t31_run5);
begin
  insert into agent_requests (kind, scope, state, claimed_by, claimed_at, run_id)
  values ('sync', 'all', 'claimed', 'sync-runner', now(), v_run);
  insert into bb_raw (run_id, bb_course_id, kind, payload)
  values (v_run, null, 'memberships', '{"results": []}'::jsonb),
         (v_run, '_t31_locked_1', 'course_locked', jsonb_build_object('locked', true, 'status', 403,
            'course', jsonb_build_object('id', '_t31_locked_1'))),
         (v_run, null, 'calendar', '{"calendars": [], "items": []}'::jsonb);
  perform transform_tick();
end $$;

do $$
begin
  if not exists (select 1 from sync_runs s, _t31_run5 r
                  where s.run_id = r.run_id and s.status <> 'running'
                    and s.scope is distinct from 'unregistered') then
    raise exception 'FAIL 5: transform_tick did not fold a crawl whose only course was locked';
  end if;
  if (select bb_access from courses where id = 'IST.997') is distinct from 'locked' then
    raise exception 'FAIL 5: the course that locked again does not read locked';
  end if;
end $$;

select 'phase27_231_course_access: PASS' as result;

rollback;
