-- bb2dash :: db/tests/phase29_ingest.sql
-- Phase 29's tenant crawl entry points (254) on Phase 28's chain (240-249): a student queues a sync, the
-- connect worker claims only non-operator syncs, registers the run as that student, the crawl lands as
-- that student through bb_raw_put (244), and close, sweep and lapsed sign-in behave. One transaction,
-- rolled back. Local: scripts/phase29-localdb.sh.
\set ON_ERROR_STOP on
begin;

insert into public.invite_codes (code, max_uses) values ('PHASE29ING', 5) on conflict do nothing;
insert into auth.users (id, email, aud, role, raw_user_meta_data) values
  ('00000000-0000-4000-8000-0000000000f1', 'fakestudent1@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE29ING"}'),
  ('00000000-0000-4000-8000-0000000000b1', 'studentb@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE29ING"}')
on conflict (id) do nothing;
-- f1 is enrolled in Fall 2026; b1 has no term yet.
insert into public.term_enrollments (owner_id, term_id, status, activated_at)
values ('00000000-0000-4000-8000-0000000000f1', 'FALL26', 'active', now());

create temp table t (k text primary key, v text);
grant all on t to public;

-- ---------------------------------------------------------------- the student's request
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000f1"}', true);
set local role authenticated;
do $$ begin
  begin perform public.bb_ingest_request(); assert false, 'queued without a connection';
  exception when sqlstate '55000' then null; end;
end $$;
reset role;
insert into public.bb_connections (owner_id, status) values
  ('00000000-0000-4000-8000-0000000000f1', 'connected'),
  ('00000000-0000-4000-8000-0000000000b1', 'connected');

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000b1"}', true);
set local role authenticated;
do $$ begin
  begin perform public.bb_ingest_request(); assert false, 'queued with no active term';
  exception when sqlstate '55000' then null; end;
end $$;
reset role;

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000f1"}', true);
set local role authenticated;
insert into t select 'req', public.bb_ingest_request()::text;
do $$ begin
  assert public.bb_ingest_request() = (select v::bigint from t where k = 'req'), 'a second click returns the open request';
  assert (select count(*) from public.agent_requests where kind = 'sync') = 1, 'f1 sees one sync, its own';
end $$;
reset role;

-- The operator's own queued sync, which the connect worker must never take.
insert into public.agent_requests (owner_id, kind, scope, state, params, note)
values (public.app_owner(), 'sync', 'all', 'queued', '{"trigger":"just"}', 'operator sync (test)');
insert into t select 'op', max(id)::text from public.agent_requests where owner_id = public.app_owner() and kind = 'sync';
-- An old operator sync that carried a run id: invisible to f1's row security, still taken.
insert into public.agent_requests (owner_id, kind, scope, state, params, note, run_id)
values (public.app_owner(), 'sync', 'all', 'done', '{"trigger":"just"}', 'old operator sync (test)', 'aaaaaaaa-2900-4000-8000-0000000000ff');

-- ---------------------------------------------------------------- the worker
set local role connect_runner;
do $$
declare r record; v_req bigint := (select v::bigint from t where k = 'req');
begin
  select * into r from public.connect_ingest_claim('connect@test');
  assert r.request_id = v_req and r.owner_id = '00000000-0000-4000-8000-0000000000f1', 'claims f1''s sync, not the operator''s';
  assert not exists (select 1 from public.connect_ingest_claim('connect@test')), 'nothing else to claim';

  select * into r from public.connect_ingest_context(v_req, 'connect@test');
  assert r.owner_id = '00000000-0000-4000-8000-0000000000f1' and r.bb_term_name = 'Fall 2026'
     and r.start_date = '2026-08-24' and r.end_date = '2026-12-15', 'context: f1''s active term';
  assert not exists (select 1 from public.connect_ingest_context((select v::bigint from t where k = 'op'), 'connect@test')),
    'no context for the operator''s request';

  assert not public.connect_ingest_register(v_req, 'connect@test', 'aaaaaaaa-2900-4000-8000-0000000000ff'),
    'a run id on another account''s request is refused';
  begin perform private.connect_run_id_taken('aaaaaaaa-2900-4000-8000-0000000000ff', 0); assert false, 'runner called the helper';
  exception when insufficient_privilege then null; end;
  assert public.connect_ingest_register(v_req, 'connect@test', 'aaaaaaaa-2900-4000-8000-000000000001'), 'registers';
  assert not public.connect_ingest_register(v_req, 'connect@test', 'aaaaaaaa-2900-4000-8000-000000000002'), 'only once';
  assert not public.connect_ingest_register((select v::bigint from t where k = 'op'), 'connect@test',
    'aaaaaaaa-2900-4000-8000-000000000003'), 'cannot register on the operator''s request';
  assert (select status from public.connect_ingest_outcome(v_req, 'connect@test')) = 'running', 'run is open';

  begin perform 1 from public.agent_requests; assert false, 'connect_runner read agent_requests';
  exception when insufficient_privilege then null; end;
  begin perform public.bb_ingest_request(); assert false, 'connect_runner queued a sync';
  exception when insufficient_privilege then null; end;
  begin perform public.connect_ingest_close((select v::bigint from t where k = 'op'), 'connect@test', 'done', '{"lines":[]}');
    assert false, 'closed the operator''s sync';
  exception when sqlstate '22023' then null; end;
end $$;
reset role;

do $$ begin
  assert (select owner_id from public.sync_runs where run_id = 'aaaaaaaa-2900-4000-8000-000000000001')
       = '00000000-0000-4000-8000-0000000000f1', 'the run opened as f1';
  assert (select state from public.agent_requests where id = (select v::bigint from t where k = 'op')) = 'queued',
    'the operator''s sync is untouched';
end $$;

-- The crawl lands through 244's bb_raw_put under that run, as f1, from the in-page crawler (anon key).
set local role anon;
select public.bb_raw_put('aaaaaaaa-2900-4000-8000-000000000001', 'calendar', null, '{"items":[]}');
reset role;
do $$ begin
  assert (select owner_id from public.bb_raw where run_id = 'aaaaaaaa-2900-4000-8000-000000000001')
       = '00000000-0000-4000-8000-0000000000f1', 'the crawl row is f1''s';
end $$;

set local role connect_runner;
select public.connect_ingest_close((select v::bigint from t where k = 'req'), 'connect@test', 'done',
  '{"lines":["crawled 1 course"]}');
reset role;
do $$ begin
  assert (select state from public.agent_requests where id = (select v::bigint from t where k = 'req')) = 'done', 'closed done';
  assert (select summary -> 'changes' from public.sync_runs where run_id = 'aaaaaaaa-2900-4000-8000-000000000001')
       = '["crawled 1 course"]'::jsonb, 'report lines reach the run summary';
end $$;

-- ---------------------------------------------------------------- lapsed session, sweep
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000f1"}', true);
set local role authenticated;
insert into t select 'req2', public.bb_ingest_request()::text;
reset role;
set local role connect_runner;
do $$ begin
  assert (select request_id from public.connect_ingest_claim('connect@test')) = (select v::bigint from t where k = 'req2'), 'claims again';
  perform public.connect_ingest_signin_lapsed((select v::bigint from t where k = 'req2'), 'connect@test');
end $$;
reset role;
do $$ begin
  assert (select status from public.bb_connections where owner_id = '00000000-0000-4000-8000-0000000000f1') = 'needs_signin',
    'a lapsed session asks the student to sign in';
  assert exists (select 1 from public.bb_credential_events where owner_id = '00000000-0000-4000-8000-0000000000f1'
                  and event = 'session_lapsed'), 'logged';
end $$;
update public.agent_requests set claimed_at = now() - interval '31 minutes' where id = (select v::bigint from t where k = 'req2');
do $$ begin
  assert public.connect_ingest_sweep() = 1, 'sweep fails the stale claim';
  assert (select state from public.agent_requests where id = (select v::bigint from t where k = 'req2')) = 'failed', 'failed';
  assert (select state from public.agent_requests where id = (select v::bigint from t where k = 'op')) = 'queued',
    'the sweep leaves the operator''s queue alone';
end $$;

\echo 'phase29_ingest: PASS'
rollback;
