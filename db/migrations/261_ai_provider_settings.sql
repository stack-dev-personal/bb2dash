-- bb2dash :: db/migrations/261_ai_provider_settings.sql
-- Phase 30 (AI providers), sprint 4. Block 260-269.
--
-- WHY. Each user picks how their AI answers are paid for (intake section 3, Phase 30; Stack's answers of
-- 2026-12-10, question 5 = Anthropic only, and "route thru api key"):
--   'byok'              the user's own Anthropic API key (sealed in user_secrets, 260); the user pays Anthropic.
--   'app_key'           the app's own Anthropic API key, as an app expense, under the plan's monthly cap.
--   'subscription_cli'  the existing `claude -p` path on the operator's Claude subscription. Anthropic's
--                       Claude Code terms forbid routing other people's requests through a subscription
--                       ("may not ... route requests through Free, Pro, Max ... plan credentials on behalf
--                       of their users"), so this mode is for the operator's own account only, and the
--                       database holds that rule, not the UI: an allow-list no plan and no user can change.
--
-- WHAT
--   1. ai_operator_cli_owners     the allow-list for subscription_cli. No grant to any API role; seeded once
--                                 with app_owner() (Stack) as the Phase 28 contract permits.
--   2. ai_provider_settings       one row per owner: the mode they chose. Owner reads it; writes go through 3.
--   3. ai_settings_set_mode(text) the owner's choice, checked: subscription_cli only on the allow-list; byok
--                                 only with a live, valid key; app_key only when the plan allows it.
--   4. ai_entitlement(uuid)       internal: the plan's AI modes, monthly app-key cap and model tiers, read from
--                                 Phase 31's billing_entitlements() when it exists, a closed default when not.
--   5. ai_effective_mode(uuid)    internal: the mode a request of this owner runs under (the row, else the
--                                 default: subscription_cli for the operator, app_key when entitled, else null).
--   6. privileges and a guard.
--
-- Additive. No key or DSN in this file.

do $$
begin
  if to_regclass('public.user_secrets') is null then
    raise exception '261: apply 260_user_secrets first';
  end if;
  if to_regprocedure('public.app_owner()') is null then
    raise exception '261: public.app_owner() does not exist (Phase 28 keeps it defined through every 2xx file)';
  end if;
  if not exists (select 1 from pg_roles where rolname = 'tenant_job')
     or to_regprocedure('private.acting_owner()') is null then
    raise exception '261: role tenant_job / private.acting_owner() missing; apply Phase 28 (247) first';
  end if;
end $$;

-- =============================================================================================
-- 1. The operator allow-list for subscription_cli
-- =============================================================================================
create table public.ai_operator_cli_owners (
  owner_id  uuid primary key references auth.users (id) on delete cascade,
  note      text not null,
  added_at  timestamptz not null default now()
);

comment on table public.ai_operator_cli_owners is
  'Owners whose AI may run on the operator''s Claude subscription through the claude CLI (261). Anthropic''s '
  'terms allow that only for the subscriber''s own use, so this is the operator alone. No API role reads or '
  'writes it; a change is a migration or a postgres session.';

alter table public.ai_operator_cli_owners enable row level security;
-- No policy: with row security on and no grant, only the table owner (postgres) and SECURITY DEFINER
-- functions owned by it see a row.

insert into public.ai_operator_cli_owners (owner_id, note)
select public.app_owner(), 'the operator (Stack): his own subscription, his own use; seeded by 261'
 where public.app_owner() is not null
on conflict (owner_id) do nothing;

-- =============================================================================================
-- 2. ai_provider_settings
-- =============================================================================================
create table public.ai_provider_settings (
  owner_id    uuid primary key default auth.uid() references auth.users (id) on delete cascade,
  mode        text not null
              constraint ai_provider_settings_mode_known
              check (mode in ('byok', 'app_key', 'subscription_cli')),
  updated_at  timestamptz not null default now()
);

comment on table public.ai_provider_settings is
  'How each owner''s AI turns are paid for (261): byok (their own Anthropic key), app_key (the app''s key, '
  'under the plan''s cap) or subscription_cli (the operator only). No row means the default '
  '(ai_effective_mode). Written only by ai_settings_set_mode.';

alter table public.ai_provider_settings enable row level security;
create policy ai_provider_settings_owner_read on public.ai_provider_settings
  for select to authenticated
  using (owner_id = (select auth.uid()));

-- =============================================================================================
-- 4. ai_entitlement (before 3, which calls it)
-- =============================================================================================
-- Phase 31 owns plans and public.billing_entitlements(p_user uuid) returning one row of
-- (plan_id text, ai_modes text[], ai_monthly_cap_usd_micros bigint, allowed_model_tiers text[],
--  max_courses int, status text); agreed between the two threads on 2026-12-10. This wrapper reads it
-- through dynamic SQL so the two blocks apply in either order. Until it exists, the default is closed:
-- byok only, no app-key spending, every tier (a user paying their own key may use any model).
create or replace function public.ai_entitlement(p_owner uuid)
  returns table (ai_modes text[], cap_usd_micros bigint, model_tiers text[], from_billing boolean)
  language plpgsql stable security definer set search_path = '' as $$
declare
  v_modes text[];
  v_cap   bigint;
  v_tiers text[];
begin
  if to_regprocedure('public.billing_entitlements(uuid)') is null then
    return query select array['byok']::text[], 0::bigint, array['haiku', 'sonnet', 'opus']::text[], false;
    return;
  end if;
  execute 'select e.ai_modes, e.ai_monthly_cap_usd_micros, e.allowed_model_tiers
             from public.billing_entitlements($1) e limit 1'
     into v_modes, v_cap, v_tiers
    using p_owner;
  return query select coalesce(v_modes, array[]::text[]), v_cap,
                      coalesce(v_tiers, array['haiku']::text[]), true;
end $$;

comment on function public.ai_entitlement(uuid) is
  'The AI side of an owner''s plan (261): modes allowed, the monthly app-key cap in micro-dollars (null = no '
  'cap, 0 = none) and the model tiers. Read from Phase 31''s billing_entitlements() when it exists; until '
  'then byok only, cap 0, every tier. Internal: no API role executes it.';

-- =============================================================================================
-- 5. ai_effective_mode
-- =============================================================================================
create or replace function public.ai_effective_mode(p_owner uuid)
  returns text
  language plpgsql stable security definer set search_path = '' as $$
declare
  v_mode     text;
  v_operator boolean;
  v_modes    text[];
begin
  v_operator := exists (select 1 from public.ai_operator_cli_owners o where o.owner_id = p_owner);
  select s.mode into v_mode from public.ai_provider_settings s where s.owner_id = p_owner;
  -- A stored subscription_cli for someone no longer on the allow-list never runs.
  if v_mode = 'subscription_cli' and not v_operator then
    return null;
  end if;
  if v_mode is not null then
    return v_mode;
  end if;
  if v_operator then
    return 'subscription_cli';
  end if;
  select e.ai_modes into v_modes from public.ai_entitlement(p_owner) e;
  if 'app_key' = any (v_modes) then
    return 'app_key';
  end if;
  return null;
end $$;

comment on function public.ai_effective_mode(uuid) is
  'The mode an owner''s AI turns run under (261): their chosen mode; with none chosen, subscription_cli for '
  'the operator, app_key when the plan allows it, else null (the runner then refuses with '
  'provider_not_configured). subscription_cli is returned only for an owner on ai_operator_cli_owners. '
  'Internal: no API role executes it.';

-- =============================================================================================
-- 3. ai_settings_set_mode
-- =============================================================================================
create or replace function public.ai_settings_set_mode(p_mode text)
  returns text
  language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid := auth.uid();
  v_modes text[];
begin
  if v_owner is null then
    raise exception 'ai_settings_set_mode: not signed in' using errcode = '42501';
  end if;
  if p_mode is null or p_mode not in ('byok', 'app_key', 'subscription_cli') then
    raise exception 'ai_settings_set_mode: mode must be byok, app_key or subscription_cli' using errcode = '22023';
  end if;

  if p_mode = 'subscription_cli' then
    if not exists (select 1 from public.ai_operator_cli_owners o where o.owner_id = v_owner) then
      raise exception 'ai_settings_set_mode: subscription_cli is the operator''s own mode' using errcode = '42501';
    end if;
  else
    select e.ai_modes into v_modes from public.ai_entitlement(v_owner) e;
    if not (p_mode = any (coalesce(v_modes, array[]::text[]))) then
      raise exception 'ai_settings_set_mode: the plan does not include %', p_mode using errcode = '42501';
    end if;
  end if;

  if p_mode = 'byok' and not exists (
       select 1 from public.user_secrets s
        where s.owner_id = v_owner and s.kind = 'anthropic_api_key' and s.status = 'valid') then
    raise exception 'ai_settings_set_mode: add and test an Anthropic API key first' using errcode = '22023';
  end if;

  insert into public.ai_provider_settings (owner_id, mode, updated_at)
  values (v_owner, p_mode, now())
  on conflict (owner_id) do update set mode = excluded.mode, updated_at = now();
  return p_mode;
end $$;

comment on function public.ai_settings_set_mode(text) is
  'The caller''s own choice of AI mode (261). subscription_cli only for the operator allow-list; byok only '
  'with a live key marked valid; byok and app_key only when the plan allows them. authenticated only.';

-- =============================================================================================
-- 6. Privileges
-- =============================================================================================
revoke all on public.ai_operator_cli_owners, public.ai_provider_settings from public, anon, authenticated, service_role;
grant select on public.ai_provider_settings to authenticated;
grant select on public.ai_provider_settings to service_role;

revoke all on function
  public.ai_entitlement(uuid),
  public.ai_effective_mode(uuid),
  public.ai_settings_set_mode(text)
from public, anon, authenticated, service_role;
grant execute on function public.ai_settings_set_mode(text) to authenticated;

-- Phase 28's job role (contract v3, 4b): the runner's functions (263) read the acting owner's mode and
-- whether that owner is on the allow-list; nothing else, and they write neither.
create policy ai_operator_cli_owners_tenant_job on public.ai_operator_cli_owners for select to tenant_job
  using (owner_id = (select private.acting_owner()));
create policy ai_provider_settings_tenant_job on public.ai_provider_settings for select to tenant_job
  using (owner_id = (select private.acting_owner()));
grant select on public.ai_operator_cli_owners, public.ai_provider_settings to tenant_job;
grant execute on function public.ai_entitlement(uuid), public.ai_effective_mode(uuid) to tenant_job;

do $$
begin
  if has_table_privilege('authenticated', 'public.ai_operator_cli_owners', 'select, insert, update, delete')
     or has_table_privilege('service_role', 'public.ai_operator_cli_owners', 'select, insert, update, delete')
     or has_table_privilege('anon', 'public.ai_operator_cli_owners', 'select') then
    raise exception 'FAIL 261: an API role can reach ai_operator_cli_owners';
  end if;
  if has_table_privilege('authenticated', 'public.ai_provider_settings', 'insert, update, delete')
     or has_table_privilege('anon', 'public.ai_provider_settings', 'select') then
    raise exception 'FAIL 261: a browser role can write ai_provider_settings, or anon can read it';
  end if;
  if has_function_privilege('authenticated', 'public.ai_effective_mode(uuid)', 'execute')
     or has_function_privilege('authenticated', 'public.ai_entitlement(uuid)', 'execute')
     or has_function_privilege('anon', 'public.ai_settings_set_mode(text)', 'execute') then
    raise exception 'FAIL 261: an internal function is executable by a browser role';
  end if;
end $$;
