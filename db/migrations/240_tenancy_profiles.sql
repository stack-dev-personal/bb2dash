-- bb2dash :: 240_tenancy_profiles.sql
-- Phase 28 (tenancy foundation), first of the 240-249 block. Built and proven on a test database
-- (local supabase/postgres 17, see scripts/tenancy-localdb.sh); NOT applied to prod. Prod cut-over
-- waits until Fall 2026 grades post (Stack, 2026-12-10).
--
-- ---------------------------------------------------------------------------------------------
-- WHAT THIS MIGRATION ADDS
-- ---------------------------------------------------------------------------------------------
--   1. public.profiles: one row per auth user (id = auth.users.id = every table's owner_id).
--   2. public.invite_codes and a sign-up gate: a new auth.users row must have an @syr.edu email and
--      redeem an unused invite code (raw_user_meta_data.invite_code). No open sign-up.
--   3. public.tenancy_settings.single_tenant_bridge and private.acting_owner(): the owner a row
--      gets when the writer names none (section "THE BRIDGE").
--   4. The guard: while the bridge is on, a second account cannot be created at all.
--
-- ---------------------------------------------------------------------------------------------
-- THE BRIDGE (why acting_owner() exists, and why it is safe)
-- ---------------------------------------------------------------------------------------------
-- 241 gives every owned table `owner_id uuid not null default private.acting_owner()`. Today ~90
-- SECURITY DEFINER functions (the transforms under pg_cron, the sync, apply, workspace and ingest
-- runners) insert rows with no user in the session, so auth.uid() is null for them. Until each of
-- those job entry points names its tenant (the second half of Phase 28), a null default would break
-- every sync. acting_owner() resolves, in order:
--   (a) auth.uid()                         a signed-in user (browser, PostgREST, invoker RPC);
--   (b) the setting bb2dash.acting_owner   a job that read its owner from the job row it claimed
--                                          and called set_config('bb2dash.acting_owner', ..., true);
--   (c) app_owner(), ONLY while tenancy_settings.single_tenant_bridge is true.
-- (c) is the bridge: with one account in existence, "no owner named" can only mean Stack. The guard
-- in section 4 makes that true by construction: while the bridge is on, the auth.users trigger
-- refuses every new account, so no row can ever default to Stack on behalf of someone else. The
-- bridge is switched off (249) only after every job entry point sets (b); from then on a job that
-- forgets its owner fails on `not null` instead of writing as anyone.
--
-- acting_owner() is never used by a row security policy. Policies use `(select auth.uid())` only
-- (240-243), so the setting in (b) cannot widen what a signed-in user sees or writes: a user's
-- session always has auth.uid(), and with check (owner_id = auth.uid()) rejects any other owner.
--
-- It lives in schema `private` (113's pattern): outside PostgREST's exposed schemas, so it has no
-- /rest/v1/rpc endpoint.
--
-- Additive: new tables, functions and one trigger on auth.users. No existing object changes.

-- ---------------------------------------------------------------------------------------------
-- 1. profiles
-- ---------------------------------------------------------------------------------------------
create table if not exists public.profiles (
  id                uuid primary key references auth.users(id) on delete cascade,
  display_name      text check (display_name is null or char_length(display_name) between 1 and 80),
  school            text not null default 'syracuse' check (school in ('syracuse')),
  timezone          text not null default 'America/New_York'
                    check (timezone ~ '^[A-Za-z_]+(/[A-Za-z0-9_+-]+)*$'),
  onboarding_state  text not null default 'new'
                    check (onboarding_state in ('new', 'in_progress', 'complete')),
  is_operator       boolean not null default false,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);

comment on table public.profiles is
  'One row per account (240). id = auth.users.id = the owner_id on every owned table. Created by the '
  'auth.users insert trigger. is_operator marks the account that runs the service (Stack); only the '
  'service role or a migration sets it.';

alter table public.profiles enable row level security;

drop policy if exists profiles_owner_select on public.profiles;
create policy profiles_owner_select on public.profiles for select to authenticated
  using (id = (select auth.uid()));
drop policy if exists profiles_owner_update on public.profiles;
create policy profiles_owner_update on public.profiles for update to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()));

-- A user may change their name, time zone and onboarding state, never is_operator, id or school.
revoke all on public.profiles from anon, authenticated;
grant select on public.profiles to authenticated;
grant update (display_name, timezone, onboarding_state) on public.profiles to authenticated;

drop trigger if exists profiles_set_updated_at on public.profiles;
create trigger profiles_set_updated_at before update on public.profiles
  for each row execute function public.set_updated_at();

-- ---------------------------------------------------------------------------------------------
-- 2. invite codes
-- ---------------------------------------------------------------------------------------------
create table if not exists public.invite_codes (
  code        text primary key check (code ~ '^[A-Z0-9]{8,32}$'),
  max_uses    int  not null default 1 check (max_uses between 1 and 100),
  used_count  int  not null default 0 check (used_count >= 0),
  expires_at  timestamptz,
  note        text,
  created_at  timestamptz not null default now(),
  check (used_count <= max_uses)
);

comment on table public.invite_codes is
  'Sign-up is by invite only (240). The auth.users insert trigger redeems one use of the code given '
  'in raw_user_meta_data.invite_code. Codes are made by the service role; no policy, so no signed-in '
  'user can list or mint them.';

alter table public.invite_codes enable row level security;
revoke all on public.invite_codes from anon, authenticated;

create table if not exists public.invite_redemptions (
  user_id      uuid primary key references auth.users(id) on delete cascade,
  code         text not null references public.invite_codes(code),
  redeemed_at  timestamptz not null default now()
);
alter table public.invite_redemptions enable row level security;
revoke all on public.invite_redemptions from anon, authenticated;

-- ---------------------------------------------------------------------------------------------
-- 3. the bridge setting and acting_owner()
-- ---------------------------------------------------------------------------------------------
create table if not exists public.tenancy_settings (
  id                     boolean primary key default true check (id),
  single_tenant_bridge   boolean not null default true,
  allowed_email_domain   text not null default 'syr.edu',
  updated_at             timestamptz not null default now()
);
insert into public.tenancy_settings (id) values (true) on conflict (id) do nothing;

comment on table public.tenancy_settings is
  'One row (240). single_tenant_bridge: while true, a row written with no owner named belongs to '
  'app_owner() and no second account can be created; switched off by 249 once every job names its '
  'owner. allowed_email_domain: the sign-up gate. No policy: service role and migrations only.';

alter table public.tenancy_settings enable row level security;
revoke all on public.tenancy_settings from anon, authenticated;

create or replace function private.acting_owner() returns uuid
  language sql stable security definer set search_path = '' as $$
  select coalesce(
    auth.uid(),
    nullif(current_setting('bb2dash.acting_owner', true), '')::uuid,
    case when (select s.single_tenant_bridge from public.tenancy_settings s where s.id)
         then public.app_owner() end)
$$;

comment on function private.acting_owner() is
  'The owner a new row gets when the writer names none (240): auth.uid(), else the job''s '
  'bb2dash.acting_owner setting, else app_owner() while the single-tenant bridge is on, else null '
  '(so not null fails). Column default only; never used by a policy.';

revoke all on function private.acting_owner() from public, anon;
grant execute on function private.acting_owner() to authenticated, service_role;
-- Of the runner roles only inbox_apply_runner writes tables as itself (its policies call
-- acting_owner(), 243); the others reach data only through SECURITY DEFINER functions, where the
-- function's owner evaluates the default, so they get nothing here.
do $$
declare r text;
begin
  foreach r in array array['inbox_apply_runner', 'db_test_runner'] loop
    if exists (select 1 from pg_roles where rolname = r) then
      execute format('grant usage on schema private to %I', r);
      execute format('grant execute on function private.acting_owner() to %I', r);
    end if;
  end loop;
end $$;

-- A job names its owner for the rest of its transaction. Checks the owner is a real account, so a
-- typo fails here and not as a row nobody can see.
create or replace function private.act_for(p_owner uuid) returns void
  language plpgsql security definer set search_path = '' as $$
begin
  if p_owner is null or not exists (select 1 from public.profiles p where p.id = p_owner) then
    raise exception 'act_for: % is not an account', p_owner using errcode = '42704';
  end if;
  perform set_config('bb2dash.acting_owner', p_owner::text, true);
end $$;

comment on function private.act_for(uuid) is
  'Sets bb2dash.acting_owner for the current transaction (240). Called by a job entry point with the '
  'owner_id of the job row it claimed, never with a value from a request body.';
revoke all on function private.act_for(uuid) from public, anon, authenticated;
grant execute on function private.act_for(uuid) to service_role;

-- ---------------------------------------------------------------------------------------------
-- 4. the sign-up gate and profile creation (trigger on auth.users)
-- ---------------------------------------------------------------------------------------------
create or replace function private.on_auth_user_created() returns trigger
  language plpgsql security definer set search_path = '' as $$
declare
  v_settings public.tenancy_settings;
  v_code     text;
  v_hit      int;
begin
  select * into v_settings from public.tenancy_settings where id;

  -- The bridge guard: one account only while rows without an owner default to app_owner().
  if v_settings.single_tenant_bridge and exists (select 1 from public.profiles) then
    raise exception 'sign-up is closed: the single-tenant bridge is on (tenancy_settings, 240)'
      using errcode = '42501';
  end if;

  if new.email is null
     or lower(split_part(new.email, '@', 2)) <> lower(v_settings.allowed_email_domain) then
    raise exception 'sign-up needs an @% email', v_settings.allowed_email_domain
      using errcode = '42501';
  end if;

  -- The first account (the operator) is created before any invite exists; every later one redeems.
  if exists (select 1 from public.profiles) then
    v_code := upper(nullif(btrim(new.raw_user_meta_data ->> 'invite_code'), ''));
    update public.invite_codes c
       set used_count = c.used_count + 1
     where c.code = v_code
       and c.used_count < c.max_uses
       and (c.expires_at is null or c.expires_at > now());
    get diagnostics v_hit = row_count;
    if v_hit = 0 then
      raise exception 'sign-up needs a valid invite code' using errcode = '42501';
    end if;
    insert into public.invite_redemptions (user_id, code) values (new.id, v_code);
  end if;

  insert into public.profiles (id, display_name, is_operator)
  values (new.id,
          nullif(left(btrim(coalesce(new.raw_user_meta_data ->> 'display_name', '')), 80), ''),
          not exists (select 1 from public.profiles));
  return new;
end $$;

revoke all on function private.on_auth_user_created() from public, anon, authenticated;

drop trigger if exists bb2dash_on_auth_user_created on auth.users;
create trigger bb2dash_on_auth_user_created after insert on auth.users
  for each row execute function private.on_auth_user_created();

-- Back-fill: the existing owner gets a profile and is the operator.
insert into public.profiles (id, is_operator)
select u.id, true from auth.users u where u.id = public.app_owner()
on conflict (id) do nothing;

do $$
begin
  if not exists (select 1 from public.profiles where id = public.app_owner() and is_operator) then
    raise exception 'FAIL 240: no operator profile for app_owner()';
  end if;
  if (select count(*) from public.profiles) <> 1 then
    raise exception 'FAIL 240: expected exactly one profile (the owner), found %',
      (select count(*) from public.profiles);
  end if;
  if private.acting_owner() is distinct from public.app_owner() then
    raise exception 'FAIL 240: acting_owner() with no user and the bridge on is not app_owner()';
  end if;
end $$;
