-- bb2dash :: db/tests/phase27_232_term_from_memberships.sql
-- Sprint 4, Phase 27. Tests migration 232 (a new term and its courses from Blackboard's memberships), on a
-- copy of Stack's real memberships list of 2026-12-17 (names, ids and term names only; trimmed to the
-- terms it needs: Spring 2027, Fall 2026, Summer, Winter and Spring 2026, two entries with no term):
--
--   1. one sync's memberships row creates SPRING27 planned (name "Spring 2027", dates estimated), and no
--      older term (SPRING26, SUMMER26, WINTER26); its eight shells become bound courses (source
--      blackboard, titles from the shells, the two EAR pairs as their own courses); the active term's
--      courses are untouched; no "matches no course" question for a Spring shell
--   2. sync_crawl_scope now names Spring 2027
--   3. the next sync, every Spring shell locked: transform_tick folds it, each course reads locked, and
--      nothing is created twice
--   4. a course a person entered by hand in a term they created keeps their title and kind when its
--      shell appears, and is bound from the memberships row alone
--   5. changing an estimated term's dates clears dates_estimated
--   6. a Spring course that opens is crawled like any course and reads open; the others stay locked
--
-- RUN IT: `node scripts/db-test.mjs --only phase27_232_term_from_memberships.sql`.
-- NOTHING IS COMMITTED: the last statement is `rollback`.

begin;

create temp table _t32_mem as select '[
 {"id": "_584390_1", "name": "PSC.332.M001.SPRING27.AI Ethics and Governance", "role": "S", "termName": "Spring 2027"},
 {"id": "_583702_1", "name": "IST.342.M001.SPRING27.Cybersecurity Policy", "role": "S", "termName": "Spring 2027"},
 {"id": "_582368_1", "name": "IST.402.M001.SPRING27.Digital Forensics", "role": "S", "termName": "Spring 2027"},
 {"id": "_582257_1", "name": "EAR.111.M008.SPRING27.Climate Change:Past and Present", "role": "S", "termName": "Spring 2027"},
 {"id": "_582250_1", "name": "EAR.111.M001.SPRING27.Climate Change:Past and Present", "role": "S", "termName": "Spring 2027"},
 {"id": "_581604_1", "name": "IST.425.M001.SPRING27.Enterprise Risk Management", "role": "S", "termName": "Spring 2027"},
 {"id": "_579381_1", "name": "EAR.105.M023.SPRING27.Earth Science", "role": "S", "termName": "Spring 2027"},
 {"id": "_579378_1", "name": "EAR.105.M020.SPRING27.Earth Science", "role": "S", "termName": "Spring 2027"},
 {"id": "_574472_1", "name": "Microsoft Project Bayfield - Security", "role": "S", "termName": null},
 {"id": "_570161_1", "name": "IST.471.M800.FALL26.Internship in Info Mgmt and Tech", "role": "S", "termName": "Fall 2026"},
 {"id": "_571529_1", "name": "IST.323.M002.FALL26.Intro to Cybersecurity", "role": "S", "termName": "Fall 2026"},
 {"id": "_566295_1", "name": "WRT.307.M805.SUMMER26.Adv Studio: Professional Wrtng", "role": "S", "termName": "Summer 2026"},
 {"id": "_563461_1", "name": "IST.387.Merged.WINTER26.Intro to Applied Data Science", "role": "S", "termName": "Winter 2026"},
 {"id": "_561607_1", "name": "IST.343.M008.SPRING26.Data in Society", "role": "S", "termName": "Spring 2026"},
 {"id": "_497378_1", "name": "Placement Exams", "role": "S", "termName": "Fall 2023"}
]'::jsonb as results;

create temp table _t32_before as
  select (select count(*) from courses c join terms t on t.id = c.term_id where t.status = 'active') as active_courses,
         (select count(*) from terms) as terms;

-- =============================================================================================
-- 1. One memberships row stands the term up
-- =============================================================================================
create temp table _t32_runs (step int, run_id uuid, sync_run_id bigint);

do $$
declare v_run uuid := gen_random_uuid();
begin
  if exists (select 1 from terms where id = 'SPRING27') then
    raise notice 'SKIP phase27_232: SPRING27 already exists in this database';
  end if;
  insert into agent_requests (kind, scope, state, claimed_by, claimed_at, run_id)
  values ('sync', 'all', 'claimed', 'sync-runner', now(), v_run);
  insert into bb_raw (run_id, bb_course_id, kind, payload)
  values (v_run, null, 'memberships', jsonb_build_object('results', (select results from _t32_mem)));
  insert into _t32_runs values (1, v_run, run_transform(v_run, 'manual'));
end $$;

do $$
declare v_t record; v_cnt jsonb;
begin
  select * into v_t from terms where id = 'SPRING27';
  if v_t.id is null or v_t.status <> 'planned' or v_t.name <> 'Spring 2027' or v_t.bb_term_name <> 'Spring 2027'
     or v_t.bb_term_code <> 'SPRING27' or not v_t.dates_estimated
     or v_t.start_date <> date '2027-01-12' or v_t.end_date <> date '2027-05-09' then
    raise exception 'FAIL 1: SPRING27 reads %', row_to_json(v_t);
  end if;
  if exists (select 1 from terms where id in ('SPRING26', 'SUMMER26', 'WINTER26')) then
    raise exception 'FAIL 1: an older term was created';
  end if;
  if (select count(*) from terms) <> (select terms from _t32_before) + 1 then
    raise exception 'FAIL 1: % terms created, expected 1', (select count(*) from terms) - (select terms from _t32_before);
  end if;
  if (select count(*) from courses where term_id = 'SPRING27' and provisioning = 'bound' and bb_id is not null
         and source = 'blackboard' and bound_at is not null) <> 8 then
    raise exception 'FAIL 1: Spring courses read %',
      (select json_agg(json_build_object('id', id, 'bb', bb_id, 'p', provisioning, 's', source)) from courses where term_id = 'SPRING27');
  end if;
  if (select title_bb from courses where bb_id = '_582257_1') <> 'Climate Change:Past and Present'
     or (select bb_course_id from courses where bb_id = '_579378_1') <> 'EAR.105.M020.SPRING27'
     or (select count(distinct id) from courses where bb_id in ('_582257_1', '_582250_1')) <> 2 then
    raise exception 'FAIL 1: a Spring course''s title, code or the EAR pair';
  end if;
  if (select count(*) from courses c join terms t on t.id = c.term_id where t.status = 'active')
     <> (select active_courses from _t32_before) then
    raise exception 'FAIL 1: the active term''s courses changed';
  end if;
  if exists (select 1 from attention_items where ref like 'shell:%'
               and ref in (select 'shell:' || (e->>'id') from _t32_mem, jsonb_array_elements(results) e
                            where e->>'termName' = 'Spring 2027')) then
    raise exception 'FAIL 1: a Spring shell raised "matches no course"';
  end if;
  select counts into v_cnt from sync_stage_runs
   where sync_run_id = (select sync_run_id from _t32_runs where step = 1) and stage = 'bind_courses' and status = 'ok';
  if (v_cnt->>'terms_created')::int <> 1 or (v_cnt->>'courses_created')::int <> 8 or (v_cnt->>'bound')::int <> 8 then
    raise exception 'FAIL 1: bind_courses counts read %', v_cnt;
  end if;
end $$;

-- =============================================================================================
-- 2. The crawl scope names the new term
-- =============================================================================================
do $$
begin
  if not (sync_crawl_scope()->'terms') ? 'Spring 2027' then
    raise exception 'FAIL 2: the crawl scope reads %', sync_crawl_scope();
  end if;
end $$;

-- =============================================================================================
-- 3. The next sync: every Spring shell locked
-- =============================================================================================
do $$
declare v_run uuid := gen_random_uuid();
begin
  insert into agent_requests (kind, scope, state, claimed_by, claimed_at, run_id)
  values ('sync', 'all', 'claimed', 'sync-runner', now(), v_run);
  insert into bb_raw (run_id, bb_course_id, kind, payload)
  values (v_run, null, 'memberships', jsonb_build_object('results', (select results from _t32_mem)));
  insert into bb_raw (run_id, bb_course_id, kind, payload)
  select v_run, e->>'id', 'course_locked',
         jsonb_build_object('locked', true, 'reason', 'content 403', 'course', jsonb_build_object('id', e->>'id', 'name', e->>'name'))
    from _t32_mem, jsonb_array_elements(results) e
   where e->>'termName' = 'Spring 2027';
  insert into bb_raw (run_id, bb_course_id, kind, payload)
  values (v_run, null, 'calendar', '{"calendars": [], "items": []}'::jsonb);
  insert into _t32_runs values (3, v_run, null);
  perform transform_tick();
end $$;

do $$
declare v_cnt jsonb;
begin
  select st.counts into v_cnt
    from sync_runs s join sync_stage_runs st on st.sync_run_id = s.id and st.stage = 'bind_courses'
   where s.run_id = (select run_id from _t32_runs where step = 3) and s.status <> 'running';
  if v_cnt is null then raise exception 'FAIL 3: transform_tick did not fold the all-locked crawl'; end if;
  if (v_cnt->>'terms_created')::int <> 0 or (v_cnt->>'courses_created')::int <> 0 or (v_cnt->>'locked')::int <> 8 then
    raise exception 'FAIL 3: bind_courses counts read %', v_cnt;
  end if;
  if (select count(*) from courses where term_id = 'SPRING27' and bb_access = 'locked') <> 8
     or (select count(*) from courses where term_id = 'SPRING27') <> 8 then
    raise exception 'FAIL 3: Spring courses are not all locked, or were created twice';
  end if;
end $$;

-- =============================================================================================
-- 4. A course entered by hand keeps what the person typed
-- =============================================================================================
select onboard_term('FALL27', 'Fall 2027', '2027-08-30', '2027-12-17');
select provision_course('FALL27', 'IST', '998', 'M001', 'My Own Title', 'seminar');

do $$
declare v_run uuid := gen_random_uuid();
begin
  insert into agent_requests (kind, scope, state, claimed_by, claimed_at, run_id)
  values ('sync', 'all', 'claimed', 'sync-runner', now(), v_run);
  insert into bb_raw (run_id, bb_course_id, kind, payload)
  values (v_run, null, 'memberships', jsonb_build_object('results',
            (select results from _t32_mem) || jsonb_build_array(jsonb_build_object(
              'id', '_999998_1', 'name', 'IST.998.M001.FALL27.Shell Title', 'role', 'S', 'termName', 'Fall 2027'))));
  perform run_transform(v_run, 'manual');
end $$;

do $$
declare v_c record;
begin
  select * into v_c from courses where bb_course_id = 'IST.998.M001.FALL27';
  if v_c.bb_id is distinct from '_999998_1' or v_c.provisioning <> 'bound'
     or v_c.title_short <> 'My Own Title' or v_c.kind <> 'seminar' or v_c.source <> 'manual' then
    raise exception 'FAIL 4: the hand-entered course reads %', row_to_json(v_c);
  end if;
  if (select dates_estimated from terms where id = 'FALL27') then
    raise exception 'FAIL 4: a term a person entered reads estimated';
  end if;
end $$;

-- =============================================================================================
-- 5. Changing estimated dates clears the mark
-- =============================================================================================
update terms set start_date = date '2027-01-19' where id = 'SPRING27';

do $$
begin
  if (select dates_estimated from terms where id = 'SPRING27') then
    raise exception 'FAIL 5: the dates were changed and still read estimated';
  end if;
end $$;

-- =============================================================================================
-- 6. A Spring course opens: crawled in full, reads open
-- =============================================================================================
do $$
declare v_run uuid := gen_random_uuid(); v_id bigint;
begin
  insert into agent_requests (kind, scope, state, claimed_by, claimed_at, run_id)
  values ('sync', 'all', 'claimed', 'sync-runner', now(), v_run);
  insert into bb_raw (run_id, bb_course_id, kind, payload)
  values (v_run, null, 'memberships', jsonb_build_object('results', (select results from _t32_mem))),
         (v_run, '_583702_1', 'course', jsonb_build_object('course', jsonb_build_object(
            'id', '_583702_1', 'name', 'IST.342.M001.SPRING27.Cybersecurity Policy', 'courseId', '36218.1272')));
  v_id := run_transform(v_run, 'manual');
  if (select bb_access from courses where bb_id = '_583702_1') is distinct from 'open'
     or (select count(*) from courses where term_id = 'SPRING27' and bb_access = 'locked') <> 7 then
    raise exception 'FAIL 6: the opened course reads %', (select bb_access from courses where bb_id = '_583702_1');
  end if;
  if exists (select 1 from attention_items where ref = 'shell:_583702_1') then
    raise exception 'FAIL 6: the opened course raised "matches no course"';
  end if;
end $$;

select 'phase27_232_term_from_memberships: PASS' as result;

rollback;
