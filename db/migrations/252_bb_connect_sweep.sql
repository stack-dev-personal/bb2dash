-- 252_bb_connect_sweep.sql: Phase 29, the clean-up that runs every five minutes (brief 129 §3b, Q5 (a)).
--
--   1. A stored Blackboard password past bb_connections.password_expires_at (the active term's end plus 14
--      days, or 120 days after its last use) is revoked: its ciphertext dropped through Phase 30's
--      user_secret_expire. The browser profile, and so the live Blackboard session, is kept: the student
--      did not disconnect, they only stop having a password on file. They are asked for it again on the
--      next sign-in that needs one.
--   2. A password marked invalid (Microsoft refused it) is revoked after 7 days if no new one replaced it.
--   3. A typed MFA code past its 120 seconds is cleared, whether or not the worker took it.
--   4. A job a worker claimed and left for 10 minutes is closed as 'error' (the worker died mid-run).
-- Returns how many of each, for the log line.

create or replace function public.bb_connect_sweep()
  returns table (expired integer, invalid_revoked integer, codes_cleared integer, jobs_abandoned integer)
  language plpgsql security definer set search_path = '' as $$
declare
  r record;
begin
  expired := 0; invalid_revoked := 0;

  for r in
    select s.id, s.owner_id, s.status
      from public.user_secrets s
      join public.bb_connections c on c.owner_id = s.owner_id
     where s.kind = 'blackboard_password' and s.status <> 'revoked'
       and ((c.password_expires_at is not null and c.password_expires_at <= now())
            or (s.status = 'invalid' and s.updated_at <= now() - interval '7 days'))
  loop
    perform public.user_secret_expire(r.id, r.owner_id);
    perform public.bb_event(r.owner_id, 'expired', 'sweep');
    if r.status = 'invalid' then invalid_revoked := invalid_revoked + 1; else expired := expired + 1; end if;
    update public.bb_connections c set password_expires_at = null, netid_hint = null, updated_at = now()
     where c.owner_id = r.owner_id;
  end loop;

  update public.bb_login_jobs j set mfa_code = null, mfa_code_expires_at = null, updated_at = now()
   where j.mfa_code is not null and j.mfa_code_expires_at <= now();
  get diagnostics codes_cleared = row_count;

  with gone as (
    update public.bb_login_jobs j
       set state = 'error', finished_at = now(), mfa_code = null, mfa_code_expires_at = null, updated_at = now()
     where j.finished_at is null and j.claimed_at is not null and j.claimed_at <= now() - interval '10 minutes'
    returning j.owner_id, j.kind
  ), conn as (
    update public.bb_connections c set status = 'needs_signin', updated_at = now()
      from gone g where g.kind = 'sign_in' and c.owner_id = g.owner_id
    returning 1
  )
  select count(*) into jobs_abandoned from gone;

  return next;
end $$;

revoke all on function public.bb_connect_sweep() from public, anon, authenticated;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('bb-connect-sweep', '*/5 * * * *', 'select public.bb_connect_sweep()');
  end if;
end $$;
