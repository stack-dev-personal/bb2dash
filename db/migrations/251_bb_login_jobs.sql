-- 251_bb_login_jobs.sql: Phase 29, sign-in jobs, the 2FA relay, and the functions around them (brief 129 §3-4).
--
-- A sign-in job is one attempt by the `connect` worker to sign one user in to Blackboard with their stored
-- password. Its row is the relay: the worker writes the state (and, for number matching, the two-digit
-- number Microsoft shows), the student's page reads it over Realtime, and for a code prompt the student
-- writes the six digits back, which the worker takes once.
--
-- Who calls what:
--   student (authenticated, owner = auth.uid(), never an argument):
--     bb_credential_put(ciphertext, key_id, netid_hint)  store a sealed password, open a sign-in job
--     bb_signin_request()                                open a sign-in job with the stored password
--     bb_login_submit_code(job, code)                    the six digits for a code prompt
--     bb_disconnect()                                    revoke the password, wipe the browser profile
--   worker (login role connect_runner, no table grants; owner read from the claimed job, never an argument):
--     connect_claim(runner), connect_credential(job, runner), connect_publish(job, runner, state, number),
--     connect_take_code(job, runner), connect_profile_wiped(job, runner)
-- Depends on 250 and on Phase 30's 260 (user_secrets, user_secret_store, user_secret_expire,
-- user_secret_mark).

-- ---------------------------------------------------------------------------------------------
-- 1. bb_login_jobs
-- ---------------------------------------------------------------------------------------------
create table public.bb_login_jobs (
  id              uuid primary key default gen_random_uuid(),
  owner_id        uuid not null default auth.uid() references auth.users (id) on delete cascade,
  kind            text not null check (kind in ('sign_in', 'profile_wipe')),
  state           text not null default 'queued' check (state in (
                    'queued', 'starting', 'signing_in', 'mfa_number', 'mfa_push', 'mfa_code_needed',
                    'mfa_code_wrong', 'finishing',
                    -- terminal (connect/src/driver.ts Outcome, plus a wipe's 'done' and a cancel)
                    'already_signed_in', 'connected', 'bad_username', 'bad_password', 'mfa_denied',
                    'mfa_timeout', 'needs_window', 'error', 'done', 'cancelled')),
  -- The number to match: Microsoft shows it on the sign-in page; it is useless without the student's phone.
  mfa_number      text check (mfa_number ~ '^[0-9]{2,3}$'),
  -- The six digits the student typed, held for at most 120 seconds and cleared when the worker takes them.
  -- Not selectable by the browser (column grants below).
  mfa_code        text check (mfa_code ~ '^[0-9]{6}$'),
  mfa_code_expires_at timestamptz,
  claimed_by      text,
  claimed_at      timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  finished_at     timestamptz,
  constraint bb_login_jobs_owner_id_key unique (owner_id, id),
  constraint bb_login_jobs_code_shape check ((mfa_code is null) = (mfa_code_expires_at is null)),
  constraint bb_login_jobs_finished_shape check (
    (finished_at is not null) = (state in ('already_signed_in', 'connected', 'bad_username', 'bad_password',
      'mfa_denied', 'mfa_timeout', 'needs_window', 'error', 'done', 'cancelled')))
);
-- One open job of each kind per user.
create unique index bb_login_jobs_one_open on public.bb_login_jobs (owner_id, kind) where finished_at is null;
create index bb_login_jobs_queue on public.bb_login_jobs (created_at) where state = 'queued';

alter table public.bb_login_jobs enable row level security;
create policy bb_login_jobs_owner_read on public.bb_login_jobs for select to authenticated
  using (owner_id = (select auth.uid()));
revoke all on public.bb_login_jobs from public, anon, authenticated;
grant select (id, owner_id, kind, state, mfa_number, claimed_at, created_at, updated_at, finished_at)
  on public.bb_login_jobs to authenticated;

-- Realtime, so the onboarding and Connections pages see the number the moment the worker reads it.
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.bb_login_jobs;
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 2. Helpers (not callable from outside)
-- ---------------------------------------------------------------------------------------------
-- Q5 (a): the active term's end plus 14 days, or 120 days from now, whichever is first. The term is the
-- one that contains today (terms are the university's, the same for every student).
create or replace function public.bb_password_expiry() returns timestamptz
  language sql stable security definer set search_path = '' as $$
  select least(
    now() + interval '120 days',
    coalesce((select (max(t.end_date) + 14)::timestamptz from public.terms t
               where current_date between t.start_date and t.end_date), now() + interval '120 days'))
$$;

create or replace function public.bb_event(p_owner uuid, p_event text, p_actor text) returns void
  language sql security definer set search_path = '' as $$
  insert into public.bb_credential_events (owner_id, event, actor) values (p_owner, p_event, p_actor)
$$;

-- Opens a job of p_kind for p_owner, or returns the open one.
create or replace function public.bb_open_job(p_owner uuid, p_kind text) returns uuid
  language plpgsql security definer set search_path = '' as $$
declare
  v_id uuid;
begin
  select j.id into v_id from public.bb_login_jobs j
   where j.owner_id = p_owner and j.kind = p_kind and j.finished_at is null;
  if v_id is null then
    insert into public.bb_login_jobs (owner_id, kind) values (p_owner, p_kind) returning id into v_id;
  end if;
  return v_id;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 3. The student's functions
-- ---------------------------------------------------------------------------------------------
create or replace function public.bb_credential_put(p_ciphertext bytea, p_key_id text, p_netid_hint text)
  returns uuid
  language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid := auth.uid();
  v_job   uuid;
begin
  if v_owner is null then
    raise exception 'bb_credential_put: not signed in' using errcode = '42501';
  end if;
  if not exists (select 1 from public.bb_connect_allowlist a where a.owner_id = v_owner) then
    raise exception 'bb_credential_put: stored Blackboard passwords are not enabled for this account'
      using errcode = '42501';
  end if;
  if not exists (select 1 from public.bb_credential_keys k where k.key_id = p_key_id and k.active) then
    raise exception 'bb_credential_put: % is not the active key', coalesce(p_key_id, 'null') using errcode = '22023';
  end if;
  if p_netid_hint is not null and p_netid_hint !~ '^[a-z0-9]{1,2}\*{3}$' then
    raise exception 'bb_credential_put: netid hint must be one or two characters and ***' using errcode = '22023';
  end if;

  perform public.user_secret_store(v_owner, 'blackboard_password', p_key_id, p_ciphertext, null, 'unverified');
  perform public.bb_event(v_owner, 'stored', 'user');

  insert into public.bb_connections (owner_id, status, netid_hint, password_expires_at)
  values (v_owner, 'connecting', p_netid_hint, public.bb_password_expiry())
  on conflict (owner_id) do update
    set status = 'connecting', netid_hint = excluded.netid_hint,
        password_expires_at = excluded.password_expires_at, updated_at = now();

  v_job := public.bb_open_job(v_owner, 'sign_in');
  return v_job;
end $$;

create or replace function public.bb_signin_request() returns uuid
  language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid := auth.uid();
begin
  if v_owner is null then
    raise exception 'bb_signin_request: not signed in' using errcode = '42501';
  end if;
  if not exists (select 1 from public.user_secrets s
                  where s.owner_id = v_owner and s.kind = 'blackboard_password' and s.status in ('unverified', 'valid')) then
    raise exception 'bb_signin_request: no stored password to sign in with' using errcode = 'P0002';
  end if;
  update public.bb_connections c set status = 'connecting', updated_at = now() where c.owner_id = v_owner;
  return public.bb_open_job(v_owner, 'sign_in');
end $$;

create or replace function public.bb_login_submit_code(p_job uuid, p_code text) returns boolean
  language plpgsql security definer set search_path = '' as $$
declare
  v_n integer;
begin
  if auth.uid() is null then
    raise exception 'bb_login_submit_code: not signed in' using errcode = '42501';
  end if;
  if p_code is null or p_code !~ '^[0-9]{6}$' then
    raise exception 'bb_login_submit_code: the code is six digits' using errcode = '22023';
  end if;
  update public.bb_login_jobs j
     set mfa_code = p_code, mfa_code_expires_at = now() + interval '120 seconds', updated_at = now()
   where j.id = p_job and j.owner_id = auth.uid() and j.kind = 'sign_in'
     and j.state in ('mfa_code_needed', 'mfa_code_wrong') and j.finished_at is null;
  get diagnostics v_n = row_count;
  return v_n > 0;
end $$;

create or replace function public.bb_disconnect() returns uuid
  language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid := auth.uid();
  v_secret uuid;
begin
  if v_owner is null then
    raise exception 'bb_disconnect: not signed in' using errcode = '42501';
  end if;
  select s.id into v_secret from public.user_secrets s
   where s.owner_id = v_owner and s.kind = 'blackboard_password' and s.status <> 'revoked';
  if v_secret is not null then
    perform public.user_secret_expire(v_secret, v_owner);
    perform public.bb_event(v_owner, 'revoked', 'user');
  end if;
  update public.bb_login_jobs j
     set state = 'cancelled', finished_at = now(), mfa_code = null, mfa_code_expires_at = null, updated_at = now()
   where j.owner_id = v_owner and j.kind = 'sign_in' and j.finished_at is null;
  insert into public.bb_connections (owner_id, status) values (v_owner, 'disconnected')
  on conflict (owner_id) do update
    set status = 'disconnected', netid_hint = null, password_expires_at = null, updated_at = now();
  return public.bb_open_job(v_owner, 'profile_wipe');
end $$;

-- ---------------------------------------------------------------------------------------------
-- 4. The worker's functions (role connect_runner)
-- ---------------------------------------------------------------------------------------------
-- The job p_job if p_runner holds it open; raises otherwise. The one place a worker call is checked.
create or replace function public.connect_held_job(p_job uuid, p_runner text) returns public.bb_login_jobs
  language plpgsql security definer set search_path = '' as $$
declare
  v public.bb_login_jobs;
begin
  select * into v from public.bb_login_jobs j
   where j.id = p_job and j.claimed_by = p_runner and j.finished_at is null
   for update;
  if not found then
    raise exception 'connect: job % is not open and held by this runner', p_job using errcode = 'P0002';
  end if;
  return v;
end $$;

create or replace function public.connect_claim(p_runner text)
  returns table (job_id uuid, owner_id uuid, kind text)
  language plpgsql security definer set search_path = '' as $$
begin
  if p_runner is null or p_runner !~ '^[a-z0-9@._-]{1,80}$' then
    raise exception 'connect_claim: bad runner name' using errcode = '22023';
  end if;
  return query
  update public.bb_login_jobs j
     set claimed_by = p_runner, claimed_at = now(), state = 'starting', updated_at = now()
   where j.id = (select q.id from public.bb_login_jobs q
                  where q.state = 'queued' order by q.created_at limit 1 for update skip locked)
  returning j.id, j.owner_id, j.kind;
end $$;

-- The sealed password for the job's owner, and a 'used' line in both logs. Never the plaintext: there is
-- none in the database. The worker checks the payload's owner and kind against owner_id itself.
create or replace function public.connect_credential(p_job uuid, p_runner text)
  returns table (key_id text, ciphertext bytea, owner_id uuid)
  language plpgsql security definer set search_path = '' as $$
declare
  v public.bb_login_jobs := public.connect_held_job(p_job, p_runner);
  v_secret public.user_secrets;
begin
  if v.kind <> 'sign_in' then
    raise exception 'connect_credential: job % is not a sign-in', p_job using errcode = '22023';
  end if;
  select * into v_secret from public.user_secrets s
   where s.owner_id = v.owner_id and s.kind = 'blackboard_password' and s.status in ('unverified', 'valid');
  if not found then
    raise exception 'connect_credential: no live password for this job' using errcode = 'P0002';
  end if;
  insert into public.user_secret_uses (owner_id, secret_id, used_by, purpose)
  values (v.owner_id, v_secret.id, p_runner, 'blackboard sign-in job ' || p_job::text);
  update public.user_secrets s set last_used_at = now() where s.id = v_secret.id;
  update public.bb_connections c set password_expires_at = public.bb_password_expiry(), updated_at = now()
   where c.owner_id = v.owner_id;
  perform public.bb_event(v.owner_id, 'used', 'worker');
  return query select v_secret.key_id, v_secret.ciphertext, v.owner_id;
end $$;

create or replace function public.connect_publish(p_job uuid, p_runner text, p_state text, p_number text default null)
  returns void
  language plpgsql security definer set search_path = '' as $$
declare
  v public.bb_login_jobs := public.connect_held_job(p_job, p_runner);
  v_terminal boolean := p_state in ('already_signed_in', 'connected', 'bad_username', 'bad_password',
                                    'mfa_denied', 'mfa_timeout', 'needs_window', 'error');
  v_secret uuid;
begin
  if v.kind <> 'sign_in' then
    raise exception 'connect_publish: job % is not a sign-in', p_job using errcode = '22023';
  end if;
  if p_state not in ('starting', 'signing_in', 'mfa_number', 'mfa_push', 'mfa_code_needed', 'mfa_code_wrong',
                     'finishing') and not v_terminal then
    raise exception 'connect_publish: unknown state %', p_state using errcode = '22023';
  end if;
  if (p_state = 'mfa_number') <> (p_number is not null) then
    raise exception 'connect_publish: a number goes with mfa_number and nothing else' using errcode = '22023';
  end if;

  update public.bb_login_jobs j
     set state = p_state,
         mfa_number = case when p_state = 'mfa_number' then p_number end,
         mfa_code = null, mfa_code_expires_at = null,
         finished_at = case when v_terminal then now() end,
         updated_at = now()
   where j.id = p_job;

  if not v_terminal then return; end if;

  select s.id into v_secret from public.user_secrets s
   where s.owner_id = v.owner_id and s.kind = 'blackboard_password' and s.status <> 'revoked';
  perform public.bb_event(v.owner_id, case p_state
      when 'connected' then 'signin_ok' when 'error' then 'signin_error' else p_state end, 'worker');

  if p_state in ('connected', 'already_signed_in') then
    if p_state = 'connected' and v_secret is not null then
      perform public.user_secret_mark(v_secret, v.owner_id, 'valid');
    end if;
    update public.bb_connections c
       set status = 'connected', last_ok_at = now(),
           last_signin_at = case when p_state = 'connected' then now() else c.last_signin_at end, updated_at = now()
     where c.owner_id = v.owner_id;
  elsif p_state in ('bad_password', 'bad_username') then
    -- Never retried: Entra's lockout, and the student must type it again.
    if v_secret is not null then perform public.user_secret_mark(v_secret, v.owner_id, 'invalid'); end if;
    update public.bb_connections c set status = 'bad_password', updated_at = now() where c.owner_id = v.owner_id;
  else
    update public.bb_connections c set status = 'needs_signin', updated_at = now() where c.owner_id = v.owner_id;
  end if;
end $$;

-- The code the student typed, once. Null while there is none (or it expired).
create or replace function public.connect_take_code(p_job uuid, p_runner text) returns text
  language plpgsql security definer set search_path = '' as $$
declare
  v public.bb_login_jobs := public.connect_held_job(p_job, p_runner);
begin
  update public.bb_login_jobs j set mfa_code = null, mfa_code_expires_at = null, updated_at = now()
   where j.id = p_job and j.mfa_code is not null;
  if v.mfa_code is null or v.mfa_code_expires_at < now() then return null; end if;
  return v.mfa_code;
end $$;

create or replace function public.connect_profile_wiped(p_job uuid, p_runner text) returns void
  language plpgsql security definer set search_path = '' as $$
declare
  v public.bb_login_jobs := public.connect_held_job(p_job, p_runner);
begin
  if v.kind <> 'profile_wipe' then
    raise exception 'connect_profile_wiped: job % is not a wipe', p_job using errcode = '22023';
  end if;
  update public.bb_login_jobs j set state = 'done', finished_at = now(), updated_at = now() where j.id = p_job;
  perform public.bb_event(v.owner_id, 'profile_wiped', 'worker');
end $$;

-- The worker's own check before it opens anything: every key id it may meet, with the fingerprint the
-- database holds. A worker whose key file disagrees refuses to start.
create or replace function public.connect_key_fingerprints()
  returns table (key_id text, fingerprint text, active boolean)
  language sql stable security definer set search_path = '' as $$
  select k.key_id, k.fingerprint, k.active from public.bb_credential_keys k order by k.key_id
$$;

-- ---------------------------------------------------------------------------------------------
-- 5. Role and privileges
-- ---------------------------------------------------------------------------------------------
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'connect_runner') then
    -- Login, no password here: Stack sets it by hand (as for sync_runner and workspace_runner).
    create role connect_runner login noinherit nobypassrls;
  end if;
end $$;

revoke all on function
  public.bb_password_expiry(), public.bb_event(uuid, text, text), public.bb_open_job(uuid, text),
  public.bb_credential_put(bytea, text, text), public.bb_signin_request(),
  public.bb_login_submit_code(uuid, text), public.bb_disconnect(),
  public.connect_held_job(uuid, text), public.connect_claim(text), public.connect_credential(uuid, text),
  public.connect_publish(uuid, text, text, text), public.connect_take_code(uuid, text),
  public.connect_profile_wiped(uuid, text), public.connect_key_fingerprints()
from public, anon, authenticated;

grant execute on function public.bb_credential_put(bytea, text, text), public.bb_signin_request(),
  public.bb_login_submit_code(uuid, text), public.bb_disconnect() to authenticated;
grant execute on function public.connect_claim(text), public.connect_credential(uuid, text),
  public.connect_publish(uuid, text, text, text), public.connect_take_code(uuid, text),
  public.connect_profile_wiped(uuid, text), public.connect_key_fingerprints() to connect_runner;

-- ---------------------------------------------------------------------------------------------
-- 6. Guard
-- ---------------------------------------------------------------------------------------------
do $$
begin
  if has_column_privilege('authenticated', 'public.bb_login_jobs', 'mfa_code', 'select') then
    raise exception 'FAIL 251: the browser can read a typed MFA code back';
  end if;
  if has_table_privilege('authenticated', 'public.bb_login_jobs', 'insert, update, delete') then
    raise exception 'FAIL 251: the browser can write bb_login_jobs directly';
  end if;
  if exists (select 1 from information_schema.role_table_grants g where g.grantee = 'connect_runner') then
    raise exception 'FAIL 251: connect_runner holds a table grant';
  end if;
  if has_function_privilege('authenticated', 'public.connect_credential(uuid, text)', 'execute')
     or has_function_privilege('anon', 'public.bb_credential_put(bytea, text, text)', 'execute')
     or has_function_privilege('connect_runner', 'public.bb_credential_put(bytea, text, text)', 'execute') then
    raise exception 'FAIL 251: a function is executable by the wrong role';
  end if;
end $$;
