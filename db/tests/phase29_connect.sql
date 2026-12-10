-- bb2dash :: db/tests/phase29_connect.sql
-- Phase 29 (250-252) on Phase 28's chain (240-249) and Phase 30's 260: the credential put, the sign-in job
-- and relay, the worker's functions, disconnect, the sweep, and who may do what. One transaction, rolled back.
-- Local: scripts/phase29-localdb.sh. Users: Stack (app_owner(), allow-listed by 250), f1 the seeded fake
-- student, b1 a student who is not allow-listed; f1 and b1 sign up through 240's invite gate here.
-- No real credential: ciphertexts are random bytes.
\set ON_ERROR_STOP on
begin;

-- Fixture: two accounts through the sign-up gate (240; the bridge is off, 249), the worker's key, and the
-- fake student on the allow-list.
insert into public.invite_codes (code, max_uses) values ('PHASE29TEST', 5) on conflict do nothing;
insert into auth.users (id, email, aud, role, raw_user_meta_data) values
  ('00000000-0000-4000-8000-0000000000f1', 'fakestudent1@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE29TEST"}'),
  ('00000000-0000-4000-8000-0000000000b1', 'studentb@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE29TEST"}')
on conflict (id) do nothing;
insert into public.bb_credential_keys (key_id, public_key, active) values ('bb-v1', extensions.gen_random_bytes(32), true);
insert into public.bb_connect_allowlist (owner_id, reason) values ('00000000-0000-4000-8000-0000000000f1', 'seeded fake student');
insert into public.terms (id, name, start_date, end_date) values ('TEST29', 'Phase 29 test term', current_date - 10, current_date + 100);

do $$ begin
  assert (select count(*) from public.bb_connect_allowlist where owner_id = public.app_owner()) = 1,
    '250 allow-lists Stack by email';
  assert length((select fingerprint from public.bb_credential_keys)) = 16, 'fingerprint is 16 hex';
end $$;

create temp table t (k text primary key, v text);
grant all on t to public;

-- ---------------------------------------------------------------- f1 stores a password
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000f1"}', true);
set local role authenticated;
insert into t select 'job1', public.bb_credential_put(extensions.gen_random_bytes(120), 'bb-v1', 'fa***')::text;
do $$ begin
  assert (select status from public.bb_connections) = 'connecting', 'connection is connecting';
  assert (select password_expires_at::date from public.bb_connections) = current_date + 114, 'expiry = term end + 14 (before 120 days)';
  assert (select count(*) from public.bb_login_jobs where state = 'queued' and kind = 'sign_in') = 1, 'one queued sign-in';
  assert (select event from public.bb_credential_events) = 'stored', 'stored event';
  assert (select status from public.user_secrets where kind = 'blackboard_password') = 'unverified', 'secret unverified';
  -- A second put while a job is open reuses the job (one open per kind).
  assert public.bb_credential_put(extensions.gen_random_bytes(120), 'bb-v1', 'fa***')::text = (select v from t where k = 'job1'),
    'second put reuses the open job';
  assert (select count(*) from public.user_secrets where status = 'revoked') = 1, 'the first ciphertext was revoked';
end $$;
-- The browser can read neither a ciphertext nor a typed code.
do $$ begin
  begin perform ciphertext from public.user_secrets; assert false, 'ciphertext readable';
  exception when insufficient_privilege then null; end;
  begin perform mfa_code from public.bb_login_jobs; assert false, 'mfa_code readable';
  exception when insufficient_privilege then null; end;
  begin insert into public.bb_login_jobs (kind) values ('sign_in'); assert false, 'direct insert allowed';
  exception when insufficient_privilege then null; end;
  begin perform public.connect_claim('evil'); assert false, 'browser can claim';
  exception when insufficient_privilege then null; end;
  begin perform public.bb_credential_put(extensions.gen_random_bytes(120), 'bb-v9', null); assert false, 'inactive key accepted';
  exception when sqlstate '22023' then null; end;
  begin perform public.bb_credential_put(extensions.gen_random_bytes(120), 'bb-v1', 'fakestu1'); assert false, 'full netid accepted as hint';
  exception when sqlstate '22023' then null; end;
end $$;
reset role;

-- ---------------------------------------------------------------- b1: not allow-listed, sees nothing of f1
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000b1"}', true);
set local role authenticated;
do $$ begin
  begin perform public.bb_credential_put(extensions.gen_random_bytes(120), 'bb-v1', null); assert false, 'b1 not on the allow-list';
  exception when insufficient_privilege then null; end;
  assert (select count(*) from public.bb_connections) = 0, 'b1 sees no connection';
  assert (select count(*) from public.bb_login_jobs) = 0, 'b1 sees no job';
  assert (select count(*) from public.bb_credential_events) = 0, 'b1 sees no event';
  assert (select count(*) from public.user_secrets) = 0, 'b1 sees no secret row';
  assert not public.bb_login_submit_code((select v::uuid from t where k = 'job1'), '123456'), 'b1 cannot answer f1''s prompt';
  begin perform public.bb_signin_request(); assert false, 'b1 has no password';
  exception when sqlstate 'P0002' then null; end;
end $$;
reset role;

-- ---------------------------------------------------------------- the worker
set local role connect_runner;
do $$
declare
  v_job uuid := (select v::uuid from t where k = 'job1');
  r record;
begin
  begin perform count(*) from public.bb_login_jobs; assert false, 'runner reads a table';
  exception when insufficient_privilege then null; end;
  select * into r from public.connect_claim('w1@test');
  assert r.job_id = v_job and r.owner_id = '00000000-0000-4000-8000-0000000000f1' and r.kind = 'sign_in', 'claims f1''s job';
  assert (select count(*) from public.connect_claim('w2@test')) = 0, 'nothing else queued';
  select * into r from public.connect_credential(v_job, 'w1@test');
  assert r.key_id = 'bb-v1' and octet_length(r.ciphertext) = 120 and r.owner_id = '00000000-0000-4000-8000-0000000000f1', 'hands over the sealed box';
  begin perform public.connect_credential(v_job, 'w2@test'); assert false, 'another runner got the credential';
  exception when sqlstate 'P0002' then null; end;
  begin perform public.connect_publish(v_job, 'w1@test', 'mfa_number', null); assert false, 'mfa_number without a number';
  exception when sqlstate '22023' then null; end;
  begin perform public.connect_publish(v_job, 'w1@test', 'mfa_push', '42'); assert false, 'a number on the wrong state';
  exception when sqlstate '22023' then null; end;
  perform public.connect_publish(v_job, 'w1@test', 'mfa_code_needed');
end $$;
reset role;

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000f1"}', true);
set local role authenticated;
do $$ begin
  begin perform public.bb_login_submit_code((select v::uuid from t where k = 'job1'), '12345'); assert false, 'five digits accepted';
  exception when sqlstate '22023' then null; end;
  assert public.bb_login_submit_code((select v::uuid from t where k = 'job1'), '123456'), 'f1 answers the code prompt';
  assert (select state from public.bb_login_jobs where kind = 'sign_in') = 'mfa_code_needed', 'state visible to f1';
end $$;
reset role;

set local role connect_runner;
do $$
declare v_job uuid := (select v::uuid from t where k = 'job1');
begin
  assert public.connect_take_code(v_job, 'w1@test') = '123456', 'the worker takes the code';
  assert public.connect_take_code(v_job, 'w1@test') is null, 'once';
  perform public.connect_publish(v_job, 'w1@test', 'mfa_number', '42');
  perform public.connect_publish(v_job, 'w1@test', 'connected');
  begin perform public.connect_publish(v_job, 'w1@test', 'error'); assert false, 'published to a finished job';
  exception when sqlstate 'P0002' then null; end;
end $$;
reset role;

do $$ begin
  assert (select status from public.user_secrets where owner_id = '00000000-0000-4000-8000-0000000000f1' and status <> 'revoked') = 'valid', 'secret now valid';
  assert (select status from public.bb_connections where owner_id = '00000000-0000-4000-8000-0000000000f1') = 'connected', 'connected';
  assert (select count(*) from public.user_secret_uses where owner_id = '00000000-0000-4000-8000-0000000000f1') = 1, 'one use logged';
  assert (select array_agg(event order by id)::text from public.bb_credential_events where owner_id = '00000000-0000-4000-8000-0000000000f1')
    = '{stored,stored,used,signin_ok}', 'event trail';
  assert (select mfa_number from public.bb_login_jobs where id = (select v::uuid from t where k = 'job1')) is null, 'number cleared at the end';
end $$;

-- ---------------------------------------------------------------- bad password, then the sweep
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000f1"}', true);
set local role authenticated;
insert into t select 'job2', public.bb_signin_request()::text;
reset role;
set local role connect_runner;
do $$ begin
  perform public.connect_claim('w1@test');
  perform public.connect_publish((select v::uuid from t where k = 'job2'), 'w1@test', 'bad_password');
end $$;
reset role;
do $$ begin
  assert (select status from public.user_secrets where owner_id = '00000000-0000-4000-8000-0000000000f1' and status <> 'revoked') = 'invalid', 'marked invalid';
  assert (select status from public.bb_connections where owner_id = '00000000-0000-4000-8000-0000000000f1') = 'bad_password', 'shows bad password';
  assert (select expired + invalid_revoked from public.bb_connect_sweep()) = 0, 'an invalid password is kept 7 days';
  update public.user_secrets set updated_at = now() - interval '8 days' where status = 'invalid';
  assert (select invalid_revoked from public.bb_connect_sweep()) = 1, 'then revoked';
  assert (select count(*) from public.user_secrets where owner_id = '00000000-0000-4000-8000-0000000000f1' and status <> 'revoked') = 0, 'nothing live';
end $$;

-- Expiry, a stale code and an abandoned job.
select set_config('request.jwt.claims', json_build_object('sub', public.app_owner())::text, true);
set local role authenticated;
insert into t select 'job3', public.bb_credential_put(extensions.gen_random_bytes(80), 'bb-v1', 'em***')::text;
reset role;
set local role connect_runner;
do $$ begin
  perform public.connect_claim('w1@test');
  perform public.connect_publish((select v::uuid from t where k = 'job3'), 'w1@test', 'mfa_code_needed');
end $$;
reset role;
select set_config('request.jwt.claims', json_build_object('sub', public.app_owner())::text, true);
set local role authenticated;
select public.bb_login_submit_code((select v::uuid from t where k = 'job3'), '654321');
reset role;
do $$
declare r record;
begin
  update public.bb_login_jobs set mfa_code_expires_at = now() - interval '1 second', claimed_at = now() - interval '11 minutes'
   where id = (select v::uuid from t where k = 'job3');
  update public.bb_connections set password_expires_at = now() - interval '1 minute' where owner_id = public.app_owner();
  select * into r from public.bb_connect_sweep();
  assert r.expired = 1 and r.codes_cleared = 1 and r.jobs_abandoned = 1, format('sweep counts %s', r);
  assert (select state from public.bb_login_jobs where id = (select v::uuid from t where k = 'job3')) = 'error', 'abandoned job closed';
  assert (select status from public.bb_connections where owner_id = public.app_owner()) = 'needs_signin', 'asks to sign in';
  assert (select ciphertext from public.user_secrets where owner_id = public.app_owner() order by created_at desc limit 1) is null,
    'expired ciphertext dropped';
end $$;

-- ---------------------------------------------------------------- disconnect
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000f1"}', true);
set local role authenticated;
select public.bb_credential_put(extensions.gen_random_bytes(120), 'bb-v1', 'fa***');
insert into t select 'wipe', public.bb_disconnect()::text;
do $$ begin
  assert (select status from public.bb_connections) = 'disconnected', 'disconnected';
  assert (select count(*) from public.user_secrets where status <> 'revoked') = 0, 'password revoked';
  assert (select count(*) from public.bb_login_jobs where kind = 'sign_in' and finished_at is null) = 0, 'open sign-in cancelled';
  assert (select count(*) from public.bb_login_jobs where kind = 'profile_wipe' and state = 'queued') = 1, 'wipe queued';
end $$;
reset role;
set local role connect_runner;
do $$
declare r record; v_wipe uuid := (select v::uuid from t where k = 'wipe');
begin
  select * into r from public.connect_claim('w1@test');
  assert r.job_id = v_wipe and r.kind = 'profile_wipe', 'claims the wipe';
  begin perform public.connect_credential(v_wipe, 'w1@test'); assert false, 'a wipe job handed out a credential';
  exception when sqlstate '22023' then null; end;
  perform public.connect_profile_wiped(v_wipe, 'w1@test');
end $$;
reset role;
do $$ begin
  assert (select state from public.bb_login_jobs where id = (select v::uuid from t where k = 'wipe')) = 'done', 'wipe done';
  assert exists (select 1 from public.bb_credential_events where owner_id = '00000000-0000-4000-8000-0000000000f1' and event = 'profile_wiped'), 'wipe logged';
  assert not has_function_privilege('anon', 'public.bb_disconnect()', 'execute'), 'anon cannot disconnect anyone';
end $$;

-- ---------------------------------------------------------------- account deletion cascades
delete from auth.users where id = '00000000-0000-4000-8000-0000000000f1';
do $$ begin
  assert (select count(*) from public.bb_connections where owner_id = '00000000-0000-4000-8000-0000000000f1') = 0, 'connection gone';
  assert (select count(*) from public.bb_login_jobs where owner_id = '00000000-0000-4000-8000-0000000000f1') = 0, 'jobs gone';
  assert (select count(*) from public.user_secrets where owner_id = '00000000-0000-4000-8000-0000000000f1') = 0, 'secrets gone';
  assert (select count(*) from public.bb_credential_events where owner_id = '00000000-0000-4000-8000-0000000000f1') = 0, 'events gone';
end $$;

\echo 'phase29_connect: PASS'
rollback;
