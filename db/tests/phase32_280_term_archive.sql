-- bb2dash :: db/tests/phase32_280_term_archive.sql
-- Sprint 4, Phase 32 (the term archive; brief 132). Tests migration 280:
--
--   0. installed and shaped: the two columns, the table with row security and its grants, the four
--      owner functions SECURITY INVOKER and closed to anon, v_my_terms' columns, term_close_date
--   1. term_figure_ok: the shapes it takes and the ones it refuses
--   2. leaving a term: archive_term (active only, twice is once, another account's term is no term);
--      248's activate_term archives the term before it, which then reads wrapping_up, not sealed
--   3. the crawl scope (the operator's): an archived term inside its window is crawled, one past its
--      window is not, reopen_term brings it back for the days asked, a sealed term leaves
--   4. seal_term: refuses a term that is not archived, a missing course, a course of another term, a
--      section shell, a course twice, a malformed figure; stores one record per display course with
--      code, title and credits read from the course row; a second seal is refused
--   5. record_official_grade: before and after the seal, the symbols, clearing, credits; a seal
--      keeps a grade entered before it; reopen_term unseals term and records and keeps the figures
--   6. two accounts: B reads none of A's records, cannot seal, grade or reopen A's term, cannot write
--      a record that points at A's course or A's term, and no signed-in account can delete a record
--
-- RUN IT where the session may create accounts: scripts/archive-localdb/run.sh (a stub of the schema
-- after 249), or the full local chain (scripts/tenancy-localdb/test.sh phase32_280_term_archive.sql
-- after EXTRA=db/migrations/280_term_archive.sql). On prod as db_test_runner, which cannot create
-- accounts by design, only checks 0 and 1 run, and the result row says so.
-- NOTHING IS COMMITTED: the last statement is `rollback`.

begin;
-- The runners act as the owner for every unit (249); this one names every account itself.
select set_config('bb2dash.acting_owner', '', true);

-- ------------------------------------------------------------------------------------------
-- helpers (the shape of phase28_tenancy_isolation's)
-- ------------------------------------------------------------------------------------------
create function pg_temp.t32_as(p_sub uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_sub::text, ''), true);
  perform set_config('request.jwt.claims',
                     case when p_sub is null then '{"role":"anon"}'
                          else json_build_object('sub', p_sub, 'role', 'authenticated')::text end, true);
end $$;

-- Run p_sql as `authenticated` with sub p_sub: 'ok:<rows>' or '<sqlstate> <message>'.
create function pg_temp.t32_try(p_sub uuid, p_sql text) returns text language plpgsql as $$
declare n bigint; v text;
begin
  perform pg_temp.t32_as(p_sub);
  set local role authenticated;
  begin
    execute p_sql;
    get diagnostics n = row_count;
    v := 'ok:' || n;
  exception when others then
    v := sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  perform pg_temp.t32_as(null);
  return v;
end $$;

-- A scalar read as `authenticated` with sub p_sub.
create function pg_temp.t32_val(p_sub uuid, p_sql text) returns text language plpgsql as $$
declare v text;
begin
  perform pg_temp.t32_as(p_sub);
  set local role authenticated;
  begin
    execute p_sql into v;
  exception when others then
    v := 'ERR ' || sqlstate || ' ' || sqlerrm;
  end;
  reset role;
  perform pg_temp.t32_as(null);
  return v;
end $$;

-- Checks 2 to 6 create accounts. A session that cannot (prod as db_test_runner) runs 0 and 1 only,
-- and the last row says so.
create function pg_temp.t32_full() returns boolean language plpgsql as $$
begin
  if not has_schema_privilege(session_user, 'auth', 'usage') then return false; end if;
  return has_table_privilege(session_user, 'auth.users', 'insert')
     and has_table_privilege(session_user, 'public.terms', 'insert');
exception when others then
  return false;
end $$;

create function pg_temp.t32_fig(p_percent numeric) returns jsonb language sql as $$
  select jsonb_build_object('state', 'figure', 'percent', p_percent, 'letter', 'A-',
                            'pointsEarned', 91.5, 'pointsPossible', 100,
                            'countedParts', jsonb_build_array('Homework', 'Exams'),
                            'leftOutParts', jsonb_build_array('Final'),
                            'unlinkedColumns', '[]'::jsonb, 'asOf', '2098-12-20T15:00:00Z');
$$;

-- =============================================================================================
-- 0. Installed and shaped
-- =============================================================================================
do $$
begin
  if to_regclass('public.term_course_records') is null
     or to_regprocedure('public.seal_term(text, jsonb)') is null then
    raise exception 'FAIL phase32_280: migration 280 is not applied';
  end if;
  if (select count(*) from information_schema.columns
       where table_schema = 'public' and table_name = 'term_enrollments'
         and column_name in ('sealed_at', 'wrap_up_until')) <> 2 then
    raise exception 'FAIL 0: term_enrollments lacks sealed_at or wrap_up_until';
  end if;
  if not (select c.relrowsecurity from pg_class c where c.oid = 'public.term_course_records'::regclass)
     or has_table_privilege('anon', 'public.term_course_records', 'select')
     or has_table_privilege('authenticated', 'public.term_course_records', 'delete')
     or not has_table_privilege('authenticated', 'public.term_course_records', 'select')
     or not has_table_privilege('tenant_job', 'public.term_course_records', 'select') then
    raise exception 'FAIL 0: term_course_records has the wrong row security or grants';
  end if;
  if exists (select 1 from pg_policies
              where schemaname = 'public' and tablename = 'term_course_records' and 'anon' = any (roles)) then
    raise exception 'FAIL 0: term_course_records has a policy for anon';
  end if;
  if exists (select 1 from pg_proc p
              where p.oid in ('public.archive_term(text)'::regprocedure, 'public.seal_term(text, jsonb)'::regprocedure,
                              'public.reopen_term(text, integer)'::regprocedure,
                              'public.record_official_grade(text, text, text, numeric)'::regprocedure)
                and (p.prosecdef or has_function_privilege('anon', p.oid, 'execute')
                     or not has_function_privilege('authenticated', p.oid, 'execute'))) then
    raise exception 'FAIL 0: an owner function is SECURITY DEFINER, open to anon or closed to a signed-in account';
  end if;
  if has_function_privilege('authenticated', 'public.sync_crawl_scope()', 'execute')
     or not has_function_privilege('sync_runner', 'public.sync_crawl_scope()', 'execute') then
    raise exception 'FAIL 0: sync_crawl_scope has the wrong grants';
  end if;
  if (select string_agg(a.attname, ',' order by a.attnum) from pg_attribute a
       where a.attrelid = 'public.v_my_terms'::regclass and a.attnum > 0 and not a.attisdropped)
     <> 'id,name,start_date,end_date,status,bb_term_name,bb_term_code,activated_at,archived_at,sealed_at,wrap_up_until,archive_state' then
    raise exception 'FAIL 0: v_my_terms does not have 248''s nine columns and 280''s three';
  end if;
  if term_close_date(date '2026-12-15') <> date '2027-01-31'       -- Fall: 31 January
     or term_close_date(date '2027-05-04') <> date '2027-06-30'    -- Spring: 30 June
     or term_close_date(date '2027-08-13') <> date '2027-09-30'    -- Summer: 30 September
     or term_close_date(date '2027-12-31') <> date '2028-01-31'
     or term_close_date(date '2028-01-01') <> date '2028-02-29' then  -- a leap February
    raise exception 'FAIL 0: term_close_date is not the last day of the month after the term ends';
  end if;
end $$;

-- =============================================================================================
-- 1. term_figure_ok
-- =============================================================================================
do $$
declare v_big jsonb;
begin
  if not term_figure_ok(null)
     or not term_figure_ok(pg_temp.t32_fig(91.5))
     or not term_figure_ok('{"state":"figure","percent":104.2,"letter":null}')      -- extra credit, no letter
     or not term_figure_ok('{"state":"nothing_graded"}')
     or not term_figure_ok('{"state":"not_computable","reason":"qualitative_method"}') then
    raise exception 'FAIL 1: term_figure_ok refused a real graded-so-far result';
  end if;
  select jsonb_build_object('state', 'figure', 'percent', 90, 'countedParts',
                            (select jsonb_agg(repeat('x', 200)) from generate_series(1, 100))) into v_big;
  if term_figure_ok('"figure"') or term_figure_ok('[]')
     or term_figure_ok('{"state":"figure"}')                                  -- no percent
     or term_figure_ok('{"state":"figure","percent":"91.5"}')                 -- a string
     or term_figure_ok('{"state":"figure","percent":-1}')
     or term_figure_ok('{"state":"figure","percent":1001}')
     or term_figure_ok('{"state":"figure","percent":90,"countedParts":"Homework"}')
     or term_figure_ok('{"state":"figure","percent":90,"note":"anything"}')   -- an unknown key
     or term_figure_ok('{"state":"projected","percent":90}')                  -- an unknown state
     or term_figure_ok('{"state":"not_computable"}')                          -- no reason
     or term_figure_ok('{"state":"not_computable","reason":"because"}')
     or term_figure_ok('{"percent":90}')
     or term_figure_ok(v_big) then                                            -- over 16 KB
    raise exception 'FAIL 1: term_figure_ok took a value that is not a graded-so-far result';
  end if;
end $$;

-- =============================================================================================
-- Fixture: accounts A and B, the operator; terms whose dates are relative to today so that the
-- window checks hold on any day (a term that ended yesterday closes at the end of next month; one
-- that ended 100 days ago closed at least five weeks ago).
-- =============================================================================================
create temp table _t32 (k text primary key, v uuid) on commit drop;
insert into _t32 values ('a', 'a32a0000-0000-4000-8000-00000000000a'),
                        ('b', 'a32a0000-0000-4000-8000-00000000000b');

do $$
declare
  v_a  uuid := 'a32a0000-0000-4000-8000-00000000000a';
  v_b  uuid := 'a32a0000-0000-4000-8000-00000000000b';
  v_op uuid;
begin
  if not pg_temp.t32_full() then return; end if;
  insert into public.invite_codes (code, max_uses) values ('PHASE32TEST', 2);
  update public.tenancy_settings set single_tenant_bridge = false where id;
  insert into auth.users (id, email, aud, role, raw_user_meta_data) values
    (v_a, 'alice32@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE32TEST"}'),
    (v_b, 'bob32@syr.edu',   'authenticated', 'authenticated', '{"invite_code":"PHASE32TEST"}');
  select p.id into v_op from public.profiles p where p.is_operator order by p.created_at, p.id limit 1;
  if v_op is null then
    raise exception 'FAIL fixture: no operator account in this database';
  end if;
  insert into _t32 values ('op', v_op);

  insert into public.terms (id, name, start_date, end_date, bb_term_name, bb_term_code) values
    ('T32OLD', 'Fall 2098 (t32)',   current_date - 120, current_date - 1,   'Fall 2098 (t32)',   'FALLZZ98'),
    ('T32NEW', 'Spring 2099 (t32)', current_date + 20,  current_date + 140, 'Spring 2099 (t32)', 'SPRINGZZ99'),
    ('T32GONE', 'Fall 2097 (t32)',  current_date - 220, current_date - 100, 'Fall 2097 (t32)',   'FALLZZ97');

  -- A: T32OLD active, four shells in it (a lecture with its recitation, a second course, one entered
  -- and never bound), and one course of T32NEW.
  insert into public.term_enrollments (owner_id, term_id, status, activated_at) values
    (v_a, 'T32OLD', 'active', now()), (v_a, 'T32NEW', 'planned', null);
  insert into public.courses (owner_id, id, term_id, bb_course_id, subject, number, section, title_bb,
                              title_short, credits, parent_course_id, provisioning) values
    (v_a, 'T32.101',     'T32OLD', 'TZZ.101.M001.FALLZZ98', 'TZZ', '101', 'M001', 'Archives I', 'Archives I', 3, null, 'bound'),
    (v_a, 'T32.101.rec', 'T32OLD', 'TZZ.101.M002.FALLZZ98', 'TZZ', '101', 'M002', 'Archives I', 'Archives I recitation', 0, 'T32.101', 'bound'),
    (v_a, 'T32.202',     'T32OLD', 'TZZ.202.M001.FALLZZ98', 'TZZ', '202', 'M001', 'Records',    'Records',    null, null, 'bound'),
    (v_a, 'T32.303',     'T32OLD', 'TZZ.303.M001.FALLZZ98', 'TZZ', '303', 'M001', 'Never opened', 'Never opened', 3, null, 'expected'),
    (v_a, 'T32.404',     'T32NEW', 'TZZ.404.M001.SPRINGZZ99', 'TZZ', '404', 'M001', 'Next term', 'Next term', 3, null, 'bound');

  -- B: the same course id as A's (keys are per account, 246), T32OLD active and T32NEW planned.
  insert into public.term_enrollments (owner_id, term_id, status, activated_at) values
    (v_b, 'T32OLD', 'active', now()), (v_b, 'T32NEW', 'planned', null);
  insert into public.courses (owner_id, id, term_id, bb_course_id, subject, number, section, title_bb,
                              title_short, credits, parent_course_id, provisioning) values
    (v_b, 'T32.101', 'T32OLD', 'TZZ.101.M001.FALLZZ98', 'TZZ', '101', 'M001', 'Archives I', 'Archives I', 3, null, 'bound');

  -- The operator: one archived term inside its window, one whose window is over.
  insert into public.term_enrollments (owner_id, term_id, status, activated_at, archived_at) values
    (v_op, 'T32OLD',  'archived', now() - interval '120 days', now()),
    (v_op, 'T32GONE', 'archived', now() - interval '220 days', now() - interval '100 days');
end $$;

-- =============================================================================================
-- 2. Leaving a term
-- =============================================================================================
do $$
declare
  v_a uuid := (select v from _t32 where k = 'a');
  v_b uuid := (select v from _t32 where k = 'b');
  r text;
begin
  if not pg_temp.t32_full() then return; end if;
  r := pg_temp.t32_try(v_a, $q$select archive_term('T32NEW')$q$);
  if r not like '55000%' then raise exception 'FAIL 2: archive_term took a planned term: %', r; end if;
  r := pg_temp.t32_try(v_a, $q$select archive_term('T32NOPE')$q$);
  if r not like '22023%' then raise exception 'FAIL 2: archive_term took an unknown term: %', r; end if;
  r := pg_temp.t32_try(v_a, $q$select archive_term('T32GONE')$q$);   -- the operator's, not A's
  if r not like '22023%' then raise exception 'FAIL 2: archive_term saw another account''s term: %', r; end if;
  r := pg_temp.t32_try(null, $q$select archive_term('T32OLD')$q$);
  if r not like '42501%' then raise exception 'FAIL 2: archive_term ran with no account: %', r; end if;

  r := pg_temp.t32_try(v_a, $q$select archive_term('T32OLD')$q$);
  if r not like 'ok:%' then raise exception 'FAIL 2: archive_term refused the active term: %', r; end if;
  r := pg_temp.t32_try(v_a, $q$select archive_term('T32OLD')$q$);
  if r not like 'ok:%' then raise exception 'FAIL 2: archive_term twice is not once: %', r; end if;
  if pg_temp.t32_val(v_a, $q$select status || '/' || archive_state || '/' || (sealed_at is null)::text
                                 || '/' || (wrap_up_until = term_close_date(end_date))::text
                               from v_my_terms where id = 'T32OLD'$q$)
     is distinct from 'archived/wrapping_up/true/true' then
    raise exception 'FAIL 2: A''s ended term does not read archived, wrapping up, unsealed, closing by the rule';
  end if;
  if pg_temp.t32_val(v_a, $q$select coalesce(archive_state, 'none') || '/' || coalesce(wrap_up_until::text, 'none')
                               from v_my_terms where id = 'T32NEW'$q$) is distinct from 'none/none' then
    raise exception 'FAIL 2: a planned term carries an archive state';
  end if;
  -- B's term is untouched by A's call.
  if (select status from term_enrollments where owner_id = v_b and term_id = 'T32OLD') <> 'active' then
    raise exception 'FAIL 2: A''s archive_term reached B''s term';
  end if;

  -- 248's activate_term: the term before it wraps up; it is not sealed and not dropped at once.
  r := pg_temp.t32_try(v_b, $q$select activate_term('T32NEW')$q$);
  if r not like 'ok:%' then raise exception 'FAIL 2: activate_term failed: %', r; end if;
  if pg_temp.t32_val(v_b, $q$select string_agg(id || '=' || status || '/' || coalesce(archive_state, 'none'), ' ' order by id)
                               from v_my_terms$q$)
     is distinct from 'T32NEW=active/none T32OLD=archived/wrapping_up' then
    raise exception 'FAIL 2: after activate_term the old term does not read wrapping up';
  end if;
end $$;

-- =============================================================================================
-- 3. The crawl scope (the operator's terms)
-- =============================================================================================
do $$
declare
  v_op uuid := (select v from _t32 where k = 'op');
  v jsonb;
  r text;
begin
  if not pg_temp.t32_full() then return; end if;
  set local role sync_runner;
  v := sync_crawl_scope();
  reset role;
  if not v->'terms' ? 'Fall 2098 (t32)' then
    raise exception 'FAIL 3: an archived term inside its window is not crawled: %', v->'terms';
  end if;
  if v->'terms' ? 'Fall 2097 (t32)' then
    raise exception 'FAIL 3: an archived term past its window is still crawled';
  end if;
  if pg_temp.t32_val(v_op, $q$select archive_state from v_my_terms where id = 'T32GONE'$q$) <> 'ready_to_seal' then
    raise exception 'FAIL 3: a term past its window does not read ready_to_seal';
  end if;

  -- reopen: crawled again, for the days asked
  r := pg_temp.t32_try(v_op, $q$select reopen_term('T32GONE', 0)$q$);
  if r not like '22023%' then raise exception 'FAIL 3: reopen_term took 0 days: %', r; end if;
  r := pg_temp.t32_try(v_op, $q$select reopen_term('T32GONE', 61)$q$);
  if r not like '22023%' then raise exception 'FAIL 3: reopen_term took 61 days: %', r; end if;
  r := pg_temp.t32_val(v_op, $q$select reopen_term('T32GONE', 14)::text$q$);
  if r::date <> (now() at time zone 'America/New_York')::date + 14 then
    raise exception 'FAIL 3: reopen_term returned %, not today plus 14', r;
  end if;
  set local role sync_runner;
  v := sync_crawl_scope();
  reset role;
  if not v->'terms' ? 'Fall 2097 (t32)' then
    raise exception 'FAIL 3: a reopened term is not crawled';
  end if;
  if pg_temp.t32_val(v_op, $q$select archive_state || '/' || wrap_up_until::text from v_my_terms where id = 'T32GONE'$q$)
     <> 'wrapping_up/' || ((now() at time zone 'America/New_York')::date + 14)::text then
    raise exception 'FAIL 3: a reopened term does not read wrapping up until today plus 14';
  end if;
  -- inside the school's own window a reopen stores no date of its own
  perform pg_temp.t32_try(v_op, $q$select reopen_term('T32OLD', 1)$q$);
  if (select wrap_up_until from term_enrollments where owner_id = v_op and term_id = 'T32OLD') is not null then
    raise exception 'FAIL 3: reopen_term shortened the school''s window';
  end if;

  -- sealed: out of the crawl (the operator has no course in the term, so the record list is empty)
  r := pg_temp.t32_try(v_op, $q$select seal_term('T32OLD', '[]'::jsonb)$q$);
  if r not like 'ok:%' then raise exception 'FAIL 3: sealing a term with no course failed: %', r; end if;
  set local role sync_runner;
  v := sync_crawl_scope();
  reset role;
  if v->'terms' ? 'Fall 2098 (t32)' then
    raise exception 'FAIL 3: a sealed term is still crawled';
  end if;
  if pg_temp.t32_val(v_op, $q$select archive_state from v_my_terms where id = 'T32OLD'$q$) <> 'sealed' then
    raise exception 'FAIL 3: a sealed term does not read sealed';
  end if;
end $$;

-- =============================================================================================
-- 4. seal_term
-- =============================================================================================
do $$
declare
  v_a uuid := (select v from _t32 where k = 'a');
  v_b uuid := (select v from _t32 where k = 'b');
  r text;
  v_good jsonb := jsonb_build_array(
    jsonb_build_object('course_id', 'T32.101', 'figure', pg_temp.t32_fig(91.5),
                       'bb_total', jsonb_build_object('score', 915, 'possible', 1000, 'grade', 'A-', 'seenAt', '2098-12-20T15:00:00Z'),
                       'item_count', 22, 'graded_item_count', 21, 'synced_at', '2098-12-20T15:00:00Z', 'engine', 'graded-so-far@12b'),
    jsonb_build_object('course_id', 'T32.202', 'figure', '{"state":"nothing_graded"}'::jsonb,
                       'bb_total', null, 'item_count', 4, 'graded_item_count', 0, 'synced_at', null, 'engine', 'graded-so-far@12b'));
begin
  if not pg_temp.t32_full() then return; end if;
  -- B's old term is archived and B's new term active (check 2); A's is archived too.
  r := pg_temp.t32_try(v_b, format($q$select seal_term('T32NEW', %L::jsonb)$q$, '[]'));
  if r not like '55000%' then raise exception 'FAIL 4: seal_term took an active term: %', r; end if;
  r := pg_temp.t32_try(v_a, format($q$select seal_term('T32OLD', %L::jsonb)$q$, '{}'));
  if r not like '22023%' then raise exception 'FAIL 4: seal_term took a json object: %', r; end if;
  r := pg_temp.t32_try(v_a, format($q$select seal_term('T32OLD', %L::jsonb)$q$, v_good - 1));
  if r not like '23514%T32.202%' then raise exception 'FAIL 4: seal_term let a course go unrecorded: %', r; end if;
  r := pg_temp.t32_try(v_a, format($q$select seal_term('T32OLD', %L::jsonb)$q$,
         v_good || jsonb_build_object('course_id', 'T32.404', 'figure', pg_temp.t32_fig(80))));
  if r not like '23514%T32.404%' then raise exception 'FAIL 4: seal_term took a course of another term: %', r; end if;
  r := pg_temp.t32_try(v_a, format($q$select seal_term('T32OLD', %L::jsonb)$q$,
         v_good || jsonb_build_object('course_id', 'T32.101.rec', 'figure', pg_temp.t32_fig(80))));
  if r not like '23514%T32.101.rec%' then raise exception 'FAIL 4: seal_term took a section shell: %', r; end if;
  r := pg_temp.t32_try(v_a, format($q$select seal_term('T32OLD', %L::jsonb)$q$,
         v_good || jsonb_build_object('course_id', 'T32.303', 'figure', pg_temp.t32_fig(80))));
  if r not like '23514%T32.303%' then raise exception 'FAIL 4: seal_term took a course Blackboard never had: %', r; end if;
  r := pg_temp.t32_try(v_a, format($q$select seal_term('T32OLD', %L::jsonb)$q$, v_good || (v_good -> 0)));
  if r not like '23514%twice%' then raise exception 'FAIL 4: seal_term took a course twice: %', r; end if;
  r := pg_temp.t32_try(v_a, format($q$select seal_term('T32OLD', %L::jsonb)$q$,
         jsonb_set(v_good, '{0,figure}', '{"state":"figure","percent":"high"}')));
  if r not like '23514%' then raise exception 'FAIL 4: seal_term took a malformed figure: %', r; end if;
  r := pg_temp.t32_try(v_a, format($q$select seal_term('T32OLD', %L::jsonb)$q$, jsonb_set(v_good, '{1,figure}', 'null')));
  if r not like '23514%' then raise exception 'FAIL 4: seal_term took a record with no figure: %', r; end if;
  if exists (select 1 from term_course_records where owner_id = v_a)
     or (select sealed_at from term_enrollments where owner_id = v_a and term_id = 'T32OLD') is not null then
    raise exception 'FAIL 4: a refused seal left something behind';
  end if;

  r := pg_temp.t32_val(v_a, format($q$select seal_term('T32OLD', %L::jsonb)::text$q$, v_good));
  if r <> '2' then raise exception 'FAIL 4: seal_term did not store two records: %', r; end if;
  if pg_temp.t32_val(v_a, $q$select string_agg(course_id || ':' || code || ':' || title || ':' || coalesce(credits::text, '-')
                                     || ':' || (figure->>'state') || ':' || (sealed_at is not null)::text, ' | ' order by course_id)
                               from term_course_records where term_id = 'T32OLD'$q$)
     is distinct from 'T32.101:TZZ 101:Archives I:3.0:figure:true | T32.202:TZZ 202:Records:-:nothing_graded:true' then
    raise exception 'FAIL 4: the stored records are not the two courses with their own code, title and credits';
  end if;
  if pg_temp.t32_val(v_a, $q$select (figure->>'percent') || '/' || (bb_total->>'grade') || '/' || item_count || '/'
                                     || graded_item_count || '/' || engine
                               from term_course_records where course_id = 'T32.101'$q$)
     is distinct from '91.5/A-/22/21/graded-so-far@12b' then
    raise exception 'FAIL 4: the record does not hold the figure, Blackboard''s total, the counts and the engine';
  end if;
  if pg_temp.t32_val(v_a, $q$select archive_state from v_my_terms where id = 'T32OLD'$q$) <> 'sealed' then
    raise exception 'FAIL 4: the sealed term does not read sealed';
  end if;
  r := pg_temp.t32_try(v_a, format($q$select seal_term('T32OLD', %L::jsonb)$q$, v_good));
  if r not like '55000%already sealed%' then raise exception 'FAIL 4: a second seal was taken: %', r; end if;
end $$;

-- =============================================================================================
-- 5. Official grades, and reopening
-- =============================================================================================
do $$
declare
  v_a uuid := (select v from _t32 where k = 'a');
  v_b uuid := (select v from _t32 where k = 'b');
  r text;
begin
  if not pg_temp.t32_full() then return; end if;
  -- B: a grade before any seal creates the row; the seal then keeps it and its credits.
  r := pg_temp.t32_try(v_b, $q$select record_official_grade('T32NEW', 'T32.101', 'A')$q$);
  if r not like '55000%' then raise exception 'FAIL 5: a grade was taken for a term that is not over: %', r; end if;
  r := pg_temp.t32_val(v_b, $q$select record_official_grade('T32OLD', 'T32.101', ' b+ ', 4)$q$);
  if r <> 'B+' then raise exception 'FAIL 5: record_official_grade did not store B+: %', r; end if;
  if pg_temp.t32_val(v_b, $q$select official_grade || '/' || credits || '/' || (figure is null)::text || '/' || (sealed_at is null)::text
                               from term_course_records where course_id = 'T32.101'$q$) <> 'B+/4.0/true/true' then
    raise exception 'FAIL 5: the row before the seal is not a grade and credits alone';
  end if;
  r := pg_temp.t32_try(v_b, format($q$select seal_term('T32OLD', %L::jsonb)$q$,
         jsonb_build_array(jsonb_build_object('course_id', 'T32.101', 'figure', pg_temp.t32_fig(88)))));
  if r not like 'ok:%' then raise exception 'FAIL 5: B''s seal failed: %', r; end if;
  if pg_temp.t32_val(v_b, $q$select official_grade || '/' || credits || '/' || (figure->>'percent') || '/' || (sealed_at is not null)::text
                               from term_course_records where course_id = 'T32.101'$q$) <> 'B+/4.0/88/true' then
    raise exception 'FAIL 5: the seal lost the grade or the credits entered before it';
  end if;

  -- A: after the seal; symbols, clearing, credits
  r := pg_temp.t32_try(v_a, $q$select record_official_grade('T32OLD', 'T32.101', 'A+')$q$);
  if r not like '22023%' then raise exception 'FAIL 5: A+ is not a Syracuse grade and was taken: %', r; end if;
  r := pg_temp.t32_try(v_a, $q$select record_official_grade('T32OLD', 'T32.101', 'A', 13)$q$);
  if r not like '22023%' then raise exception 'FAIL 5: 13 credits was taken: %', r; end if;
  r := pg_temp.t32_try(v_a, $q$select record_official_grade('T32OLD', 'T32.101.rec', 'A')$q$);
  if r not like '22023%' then raise exception 'FAIL 5: a grade was taken for a section shell: %', r; end if;
  r := pg_temp.t32_try(v_a, $q$select record_official_grade('T32OLD', 'T32.404', 'A')$q$);
  if r not like '22023%' then raise exception 'FAIL 5: a grade was taken for a course of another term: %', r; end if;
  perform pg_temp.t32_try(v_a, $q$select record_official_grade('T32OLD', 'T32.101', 'A-')$q$);
  perform pg_temp.t32_try(v_a, $q$select record_official_grade('T32OLD', 'T32.202', 'WD', 3)$q$);
  if pg_temp.t32_val(v_a, $q$select string_agg(course_id || '=' || official_grade || '/' || credits || '/' || (figure->>'state')
                                     || '/' || (official_grade_at is not null)::text, ' ' order by course_id)
                               from term_course_records where term_id = 'T32OLD'$q$)
     is distinct from 'T32.101=A-/3.0/figure/true T32.202=WD/3.0/nothing_graded/true' then
    raise exception 'FAIL 5: grades after the seal did not land beside the frozen figures';
  end if;
  perform pg_temp.t32_try(v_a, $q$select record_official_grade('T32OLD', 'T32.202', null)$q$);
  if pg_temp.t32_val(v_a, $q$select (official_grade is null)::text || '/' || (official_grade_at is null)::text || '/' || credits
                               from term_course_records where course_id = 'T32.202'$q$) <> 'true/true/3.0' then
    raise exception 'FAIL 5: clearing a grade did not clear it, or took the credits with it';
  end if;

  -- reopen: unsealed, the figures stay, a new seal replaces them
  r := pg_temp.t32_try(v_a, $q$select reopen_term('T32OLD')$q$);
  if r not like 'ok:%' then raise exception 'FAIL 5: reopen_term failed: %', r; end if;
  if pg_temp.t32_val(v_a, $q$select (select archive_state from v_my_terms where id = 'T32OLD') || '/'
                                     || count(*) filter (where sealed_at is null) || '/' || count(*) filter (where figure is not null)
                               from term_course_records where term_id = 'T32OLD'$q$) <> 'wrapping_up/2/2' then
    raise exception 'FAIL 5: a reopened term is not wrapping up with its two figures kept and unsealed';
  end if;
  r := pg_temp.t32_try(v_a, format($q$select seal_term('T32OLD', %L::jsonb)$q$, jsonb_build_array(
         jsonb_build_object('course_id', 'T32.101', 'figure', pg_temp.t32_fig(93)),
         jsonb_build_object('course_id', 'T32.202', 'figure', pg_temp.t32_fig(71)))));
  if r not like 'ok:%' then raise exception 'FAIL 5: sealing again after a reopen failed: %', r; end if;
  if pg_temp.t32_val(v_a, $q$select string_agg(course_id || '=' || (figure->>'percent') || '/' || coalesce(official_grade, '-'), ' ' order by course_id)
                               from term_course_records where term_id = 'T32OLD' and sealed_at is not null$q$)
     is distinct from 'T32.101=93/A- T32.202=71/-' then
    raise exception 'FAIL 5: the second seal did not replace the figures and keep the grade';
  end if;
  r := pg_temp.t32_try(v_a, $q$select activate_term('T32OLD')$q$);
  if r not like '55000%' then raise exception 'FAIL 5: an archived term was made active again: %', r; end if;
end $$;

-- =============================================================================================
-- 6. Two accounts
-- =============================================================================================
do $$
declare
  v_a uuid := (select v from _t32 where k = 'a');
  v_b uuid := (select v from _t32 where k = 'b');
  r text;
begin
  if not pg_temp.t32_full() then return; end if;
  -- B reads its own one record and none of A's two; anon reads nothing.
  if pg_temp.t32_val(v_b, $q$select count(*) || '/' || count(*) filter (where owner_id <> auth.uid()) from term_course_records$q$) <> '1/0' then
    raise exception 'FAIL 6: B does not read exactly its own record';
  end if;
  perform pg_temp.t32_as(null);
  set local role anon;
  begin
    perform 1 from term_course_records;
    raise exception 'FAIL 6: anon may read term_course_records';
  exception when insufficient_privilege then null;
  end;
  reset role;

  -- B's calls land on B's rows only: B's T32OLD is already sealed, and none of A's rows moves.
  r := pg_temp.t32_try(v_b, $q$select record_official_grade('T32OLD', 'T32.202', 'F')$q$);   -- A's course id
  if r not like '22023%' then raise exception 'FAIL 6: B graded a course it does not have: %', r; end if;
  perform pg_temp.t32_try(v_b, $q$select record_official_grade('T32OLD', 'T32.101', 'F')$q$);
  perform pg_temp.t32_try(v_b, $q$select reopen_term('T32OLD', 30)$q$);
  if (select official_grade from term_course_records where owner_id = v_a and course_id = 'T32.101') <> 'A-'
     or (select sealed_at from term_enrollments where owner_id = v_a and term_id = 'T32OLD') is null
     or exists (select 1 from term_course_records where owner_id = v_a and sealed_at is null) then
    raise exception 'FAIL 6: B''s calls changed A''s term or records';
  end if;

  -- Direct writes: B cannot write a row owned by A, cannot move its row to A, cannot point a record
  -- at a course or a term it does not have, and nobody signed in can delete a record.
  r := pg_temp.t32_try(v_b, format($q$insert into term_course_records (owner_id, term_id, course_id, code, title)
                                      values (%L, 'T32OLD', 'T32.202', 'X', 'X')$q$, v_a));
  if r like 'ok:%' then raise exception 'FAIL 6: B inserted a record owned by A'; end if;
  r := pg_temp.t32_try(v_b, format($q$update term_course_records set owner_id = %L where course_id = 'T32.101'$q$, v_a));
  if r like 'ok:%' and r <> 'ok:0' then raise exception 'FAIL 6: B moved a record to A: %', r; end if;
  r := pg_temp.t32_try(v_b, $q$insert into term_course_records (term_id, course_id, code, title) values ('T32OLD', 'T32.202', 'X', 'X')$q$);
  if r like 'ok:%' then raise exception 'FAIL 6: B recorded a course only A has'; end if;
  r := pg_temp.t32_try(v_b, $q$insert into term_course_records (term_id, course_id, code, title) values ('T32GONE', 'T32.101', 'X', 'X')$q$);
  if r like 'ok:%' then raise exception 'FAIL 6: B recorded a term it is not enrolled in'; end if;
  -- The row trigger: a record names a display course of its own term, on a direct write too.
  r := pg_temp.t32_try(v_a, $q$insert into term_course_records (term_id, course_id, code, title) values ('T32OLD', 'T32.404', 'X', 'X')$q$);
  if r not like '23514%' then raise exception 'FAIL 6: a direct write recorded a course of another term: %', r; end if;
  r := pg_temp.t32_try(v_a, $q$insert into term_course_records (term_id, course_id, code, title) values ('T32OLD', 'T32.101.rec', 'X', 'X')$q$);
  if r not like '23514%' then raise exception 'FAIL 6: a direct write recorded a section shell: %', r; end if;
  r := pg_temp.t32_try(v_a, $q$update term_course_records set course_id = 'T32.404' where course_id = 'T32.202'$q$);
  if r not like '23514%' then raise exception 'FAIL 6: a direct write moved a record to a course of another term: %', r; end if;
  r := pg_temp.t32_try(v_a, $q$update term_course_records set figure = '{"state":"figure","percent":"100"}' where course_id = 'T32.101'$q$);
  if r not like '23514%' then raise exception 'FAIL 6: a direct write stored a malformed figure: %', r; end if;
  r := pg_temp.t32_try(v_a, $q$update term_course_records set official_grade = 'A+' where course_id = 'T32.101'$q$);
  if r not like '23514%' then raise exception 'FAIL 6: a direct write stored a symbol that is not a grade: %', r; end if;
  r := pg_temp.t32_try(v_a, $q$delete from term_course_records where course_id = 'T32.101'$q$);
  if r not like '42501%' then raise exception 'FAIL 6: a signed-in account deleted a record: %', r; end if;

  -- tenant_job, acting for B, sees B's record alone (contract 4b).
  perform set_config('bb2dash.acting_owner', v_b::text, true);
  set local role tenant_job;
  if (select count(*) from term_course_records) <> 1 then
    raise exception 'FAIL 6: tenant_job acting for B does not read exactly B''s record';
  end if;
  reset role;
  perform set_config('bb2dash.acting_owner', '', true);

  -- Deleting account A takes its records with it and leaves B's.
  delete from auth.users where id = v_a;
  if exists (select 1 from term_course_records where owner_id = v_a)
     or (select count(*) from term_course_records where owner_id = v_b) <> 1 then
    raise exception 'FAIL 6: deleting A did not delete exactly A''s records';
  end if;
end $$;

select case when pg_temp.t32_full() then 'phase32_280_term_archive: PASS'
            else 'phase32_280_term_archive (checks 0 and 1 only: this session cannot create accounts): PASS'
       end as result;

rollback;
