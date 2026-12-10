-- bb2dash :: 254_connect_ingest.sql
-- Phase 29 (sprint 4). A student's Blackboard crawl: the first ingest after onboarding, and every sync
-- after it. Built on Phase 28's tenancy (contract v3 §4b, migrations 240-249); NOT applied anywhere.
--
-- WHY: the sync container is the operator's (247): it holds Stack's Blackboard login, and its sync_*
-- functions act for the operator only, so it can never claim or crawl another account's sync. A
-- student's crawl runs in the connect worker (connect/), in that student's own Chromium profile, the
-- one the sign-in job (251) left signed in. This file gives it its own entry points:
--
--   student (authenticated)
--     bb_ingest_request()                queue a sync for yourself; needs a connected Blackboard and an
--                                        active term. Returns the open request if one is queued or
--                                        claimed already. (A student's own Sync button may also insert
--                                        the agent_requests row directly, under 243's owner policy; the
--                                        worker serves both.)
--   connect worker (role connect_runner)
--     connect_ingest_claim(runner)       the next queued sync of an account that is not the operator
--                                        and whose Blackboard is connected; across accounts, by id, so
--                                        postgres-owned (§4b: a queue claim reads no account data).
--     connect_ingest_context(id, runner) the account's active term: Blackboard's name for it and its
--                                        dates, which the crawler filters and windows by.
--     connect_ingest_register(id, runner, run_id)
--                                        register-first (135): sets the run id on the claimed request,
--                                        which opens the running sync_runs row as that account.
--     connect_ingest_outcome(id, runner) the run's status, polled while the transform folds it.
--     connect_ingest_close(id, runner, state, report)
--                                        done or failed, the report's lines into the run's summary.
--   pg_cron
--     connect_ingest_sweep()             a claim older than 30 minutes with no finished run is failed
--                                        (the operator's sync_sweep_stale sees only the operator's).
--
-- The crawl itself lands only through Phase 28's bb_raw_put (244), under the run id registered here, and
-- each row takes the request's owner. The fold is the scheduled transform's (transform_tick_account,
-- 247), which acts for the run's owner. Nothing here reads or writes the password: the worker reaches
-- Blackboard through the profile's cookie, and if the session has lapsed it fails the request as
-- `signin_needed` and the student signs in again from Connections (a fresh sign-in needs their phone).
--
-- Every worker function names the runner and checks the claim is the connect worker's
-- (claimed_by = 'connect-runner'); the four that read or write account rows are owned by tenant_job and
-- act for the request's owner first (§4b), so row security scopes them. claimed_by stays the constant
-- 'connect-runner' (as the sync container's is 'sync-runner'); which worker process held it is in the
-- report.

-- ---------------------------------------------------------------------------------------------
-- 1. The student's request
-- ---------------------------------------------------------------------------------------------
create or replace function public.bb_ingest_request() returns bigint
  language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid := auth.uid();
  v_id    bigint;
begin
  if v_owner is null then
    raise exception 'bb_ingest_request: not signed in' using errcode = '42501';
  end if;
  if not exists (select 1 from public.bb_connections c where c.owner_id = v_owner and c.status = 'connected') then
    raise exception 'bb_ingest_request: connect Blackboard first' using errcode = '55000';
  end if;
  if not exists (select 1 from public.term_enrollments e where e.owner_id = v_owner and e.status = 'active') then
    raise exception 'bb_ingest_request: pick your term first' using errcode = '55000';
  end if;

  -- One open sync per account; two clicks never queue two.
  perform pg_advisory_xact_lock(hashtextextended('bb_ingest_request:' || v_owner::text, 0));
  select a.id into v_id from public.agent_requests a
   where a.owner_id = v_owner and a.kind = 'sync' and a.state in ('queued', 'claimed')
   order by a.created_at, a.id limit 1;
  if found then
    return v_id;
  end if;

  insert into public.agent_requests (owner_id, kind, scope, state, params, note)
  values (v_owner, 'sync', 'all', 'queued', jsonb_build_object('trigger', 'connect'),
          'queued from Connections (254)')
  returning id into v_id;
  return v_id;
end $$;

comment on function public.bb_ingest_request() is
  'A signed-in student queues a Blackboard sync for themselves (254): needs bb_connections.status = '
  'connected and an active term_enrollments row; returns the open request when one exists.';

-- ---------------------------------------------------------------------------------------------
-- 2. The worker's claim (postgres: picks across accounts by id, reads no account data beyond the
--    connection status it gates on)
-- ---------------------------------------------------------------------------------------------
create or replace function public.connect_ingest_claim(p_runner text)
  returns table (request_id bigint, owner_id uuid)
  language plpgsql security definer set search_path = '' as $$
declare
  v_id    bigint;
  v_owner uuid;
begin
  if p_runner is null or p_runner !~ '^[a-z0-9@._-]{1,80}$' then
    raise exception 'connect_ingest_claim: bad runner name' using errcode = '22023';
  end if;
  select a.id, a.owner_id into v_id, v_owner
    from public.agent_requests a
    join public.bb_connections c on c.owner_id = a.owner_id and c.status = 'connected'
   where a.kind = 'sync' and a.state = 'queued'
     and a.owner_id is distinct from private.operator_id()
   order by a.created_at, a.id
   limit 1
     for update of a skip locked;
  if v_id is null then
    return;
  end if;
  update public.agent_requests a
     set state = 'claimed', claimed_at = now(), claimed_by = 'connect-runner',
         claim_attempts = a.claim_attempts + 1
   where a.id = v_id;
  request_id := v_id;
  owner_id := v_owner;
  return next;
end $$;

comment on function public.connect_ingest_claim(text) is
  'The connect worker claims the next queued sync of a non-operator account whose Blackboard is '
  'connected (254). Queue claim across accounts: postgres-owned, as 247 keeps the other claims.';

-- ---------------------------------------------------------------------------------------------
-- 3. Acting for the request's owner (tenant_job, §4b)
-- ---------------------------------------------------------------------------------------------
create or replace function public.connect_ingest_context(p_id bigint, p_runner text)
  returns table (owner_id uuid, bb_term_name text, start_date date, end_date date)
  language plpgsql security definer set search_path = '' as $$
begin
  perform private.act_for_request(p_id);
  return query
    select a.owner_id, t.bb_term_name, t.start_date, t.end_date
      from public.agent_requests a
      left join public.v_my_terms t on t.status = 'active'
     where a.id = p_id and a.kind = 'sync' and a.state = 'claimed' and a.claimed_by = 'connect-runner'
     limit 1;
end $$;

-- Whether a run id is on any other request, across accounts. connect_ingest_register runs under row
-- security (tenant_job), where another account's rows are invisible, so the check it needs (bb_raw_put,
-- 244, takes a run's owner from the claimed request carrying that run id) is made here, as postgres.
create or replace function private.connect_run_id_taken(p_run_id uuid, p_id bigint) returns boolean
  language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.agent_requests a where a.run_id = p_run_id and a.id <> p_id)
$$;
revoke all on function private.connect_run_id_taken(uuid, bigint) from public, anon, authenticated, service_role;
grant execute on function private.connect_run_id_taken(uuid, bigint) to tenant_job;

create or replace function public.connect_ingest_register(p_id bigint, p_runner text, p_run_id uuid)
  returns boolean
  language plpgsql security definer set search_path = '' as $$
begin
  perform private.act_for_request(p_id);
  if p_id is null or p_run_id is null then
    return false;
  end if;
  -- One run id, one request, across accounts (a run id names one owner's crawl).
  if private.connect_run_id_taken(p_run_id, p_id) then
    return false;
  end if;
  -- Fires agent_requests_open_sync_run (135): the running sync_runs row opens as this account
  -- (its owner_id default is acting_owner(), set above).
  update public.agent_requests a
     set run_id = p_run_id
   where a.id = p_id and a.kind = 'sync' and a.state = 'claimed'
     and a.claimed_by = 'connect-runner' and a.run_id is null;
  return found;
end $$;

create or replace function public.connect_ingest_outcome(p_id bigint, p_runner text)
  returns table (sync_run_id bigint, status text, summary jsonb)
  language plpgsql security definer set search_path = '' as $$
begin
  perform private.act_for_request(p_id);
  return query
    select s.id, s.status, s.summary
      from public.agent_requests a
      join public.sync_runs s on s.run_id = a.run_id and s.scope is distinct from 'unregistered'
     where a.id = p_id and a.kind = 'sync' and a.claimed_by = 'connect-runner'
     order by s.id desc
     limit 1;
end $$;

create or replace function public.connect_ingest_close(p_id bigint, p_runner text, p_state text, p_report jsonb)
  returns void
  language plpgsql security definer set search_path = '' as $$
declare
  v_req    record;
  v_run_id bigint;
begin
  perform private.act_for_request(p_id);
  if p_state is null or p_state not in ('done', 'failed') then
    raise exception 'connect_ingest_close: state must be done or failed' using errcode = '22023';
  end if;
  if p_report is null or jsonb_typeof(p_report) <> 'object'
     or jsonb_typeof(p_report -> 'lines') is distinct from 'array'
     or exists (select 1 from jsonb_array_elements(p_report -> 'lines') l where jsonb_typeof(l) <> 'string') then
    raise exception 'connect_ingest_close: the report must be an object whose lines is an array of text'
      using errcode = '22023';
  end if;

  select a.id, a.state, a.claimed_by, a.run_id into v_req
    from public.agent_requests a where a.id = p_id and a.kind = 'sync' for update;
  if not found or v_req.state <> 'claimed' or v_req.claimed_by is distinct from 'connect-runner' then
    raise exception 'connect_ingest_close: % is not a sync this worker holds', p_id using errcode = '22023';
  end if;

  if v_req.run_id is not null then
    select s.id into v_run_id from public.sync_runs s
     where s.run_id = v_req.run_id and s.scope is distinct from 'unregistered'
     order by s.id desc limit 1;
  end if;

  update public.agent_requests a
     set state = p_state, finished_at = now(),
         result = p_report || jsonb_build_object('runner', left(p_runner, 80)),
         sync_run_id = coalesce(v_run_id, a.sync_run_id)
   where a.id = p_id;

  if p_state = 'failed' and v_run_id is not null then
    update public.sync_runs s
       set status = 'failed', finished_at = coalesce(s.finished_at, now()),
           notes = btrim(coalesce(s.notes || ' | ', '')
                         || left('connect-runner: ' || coalesce(p_report ->> 'error', 'failed'), 500))
     where s.id = v_run_id and s.status = 'running';
  end if;

  if v_run_id is not null and jsonb_array_length(p_report -> 'lines') > 0 then
    update public.sync_runs s
       set summary = jsonb_set(coalesce(s.summary, '{}'::jsonb), '{changes}',
                               case when jsonb_typeof(s.summary -> 'changes') = 'array'
                                    then s.summary -> 'changes' else '[]'::jsonb end
                               || (p_report -> 'lines'))
     where s.id = v_run_id;
  end if;
end $$;

-- A session that lapsed between sign-in and crawl: the connection goes back to needs_signin so the
-- Connections page asks the student to sign in again. postgres-owned: it writes bb_connections, which
-- tenant_job has no grant on.
create or replace function public.connect_ingest_signin_lapsed(p_id bigint, p_runner text) returns void
  language plpgsql security definer set search_path = '' as $$
declare v_owner uuid;
begin
  select a.owner_id into v_owner from public.agent_requests a
   where a.id = p_id and a.kind = 'sync' and a.state = 'claimed' and a.claimed_by = 'connect-runner';
  if v_owner is null then
    raise exception 'connect_ingest_signin_lapsed: % is not a sync this worker holds', p_id using errcode = '22023';
  end if;
  update public.bb_connections c set status = 'needs_signin', updated_at = now()
   where c.owner_id = v_owner and c.status = 'connected';
  perform public.bb_event(v_owner, 'session_lapsed', 'worker');
end $$;

-- ---------------------------------------------------------------------------------------------
-- 4. The sweep
-- ---------------------------------------------------------------------------------------------
create or replace function public.connect_ingest_sweep() returns integer
  language plpgsql security definer set search_path = '' as $$
declare v_n integer;
begin
  with stale as (
    update public.agent_requests a
       set state = 'failed', finished_at = now(),
           result = jsonb_build_object('lines', '[]'::jsonb, 'error', 'stale_claim', 'by', 'connect_ingest_sweep')
     where a.kind = 'sync' and a.state = 'claimed' and a.claimed_by = 'connect-runner'
       and a.claimed_at < now() - interval '30 minutes'
       and not exists (select 1 from public.sync_runs s
                        where s.run_id = a.run_id and s.status <> 'running'
                          and s.scope is distinct from 'unregistered')
    returning a.run_id)
  update public.sync_runs s
     set status = 'failed', finished_at = coalesce(s.finished_at, now()),
         notes = btrim(coalesce(s.notes || ' | ', '') || 'connect_ingest_sweep: claim older than 30 minutes')
    from stale
   where s.run_id = stale.run_id and s.status = 'running';
  select count(*) into v_n from public.agent_requests a
   where a.kind = 'sync' and a.claimed_by = 'connect-runner' and a.result ->> 'by' = 'connect_ingest_sweep'
     and a.finished_at > now() - interval '1 second';
  return v_n;
end $$;

-- ---------------------------------------------------------------------------------------------
-- 5. Ownership, grants, schedule
-- ---------------------------------------------------------------------------------------------

do $$
declare f text;
begin
  foreach f in array array[
    'public.bb_ingest_request()',
    'public.connect_ingest_claim(text)',
    'public.connect_ingest_context(bigint, text)',
    'public.connect_ingest_register(bigint, text, uuid)',
    'public.connect_ingest_outcome(bigint, text)',
    'public.connect_ingest_close(bigint, text, text, jsonb)',
    'public.connect_ingest_signin_lapsed(bigint, text)',
    'public.connect_ingest_sweep()'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('revoke all on function %s from service_role', f);
    end if;
  end loop;
end $$;
grant execute on function public.bb_ingest_request() to authenticated;
grant execute on function public.connect_ingest_claim(text), public.connect_ingest_context(bigint, text),
  public.connect_ingest_register(bigint, text, uuid), public.connect_ingest_outcome(bigint, text),
  public.connect_ingest_close(bigint, text, text, jsonb), public.connect_ingest_signin_lapsed(bigint, text)
  to connect_runner;

-- After the grants: postgres cannot change the grants of a function tenant_job owns.
-- ALTER ... OWNER needs CREATE on the schema for the new owner (as in 247 and 248); taken back below.
grant create on schema public to tenant_job;
alter function public.connect_ingest_context(bigint, text) owner to tenant_job;
alter function public.connect_ingest_register(bigint, text, uuid) owner to tenant_job;
alter function public.connect_ingest_outcome(bigint, text) owner to tenant_job;
alter function public.connect_ingest_close(bigint, text, text, jsonb) owner to tenant_job;
revoke create on schema public from tenant_job;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('connect-ingest-sweep', '*/5 * * * *', 'select public.connect_ingest_sweep()');
  end if;
end $$;

-- Guards: the student function is the only one a browser can call; the worker's four account-reading
-- functions run under row security.
do $$
begin
  if has_function_privilege('anon', 'public.bb_ingest_request()', 'execute')
     or has_function_privilege('authenticated', 'public.connect_ingest_claim(text)', 'execute')
     or has_function_privilege('authenticated', 'public.connect_ingest_close(bigint, text, text, jsonb)', 'execute') then
    raise exception 'FAIL 254: a worker entry point is callable from a browser';
  end if;
  if (select count(*) from pg_proc p where p.proowner = 'tenant_job'::regrole
        and p.proname in ('connect_ingest_context', 'connect_ingest_register', 'connect_ingest_outcome',
                          'connect_ingest_close')) <> 4 then
    raise exception 'FAIL 254: the account-reading worker functions are not owned by tenant_job';
  end if;
  if has_schema_privilege('tenant_job', 'public', 'create') then
    raise exception 'FAIL 254: tenant_job kept create on schema public';
  end if;
end $$;
