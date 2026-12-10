-- bb2dash :: db/migrations/272_billing_entitlements.sql
-- Phase 31, the billing stub (brief 127). Block 270-279.
--
-- WHY. Feature code must never read subscriptions or plans to decide what a user may do: it asks one
-- function. Phase 30's AI cap check, Phase 27/29's course limit and every gate in the web app call
-- billing_entitlements() and nothing else (brief 127, "Entitlements in one place").
--
-- WHAT. billing_entitlements(p_user uuid default auth.uid()) returns ONE row, always:
--   plan_id, plan_name                   the plan in force
--   source                               'grant' (a comp), 'subscription', or 'default' (Free)
--   status                               'comped', Stripe's subscription status, or 'none'
--   ai_modes                             subset of byok, app_key, subscription_cli
--   ai_monthly_cap_usd_micros            what the app pays per month (null: no cap; 0: nothing)
--   allowed_model_tiers                  tiers the app pays for (byok is never tier-limited)
--   max_courses                          null: unlimited
--   current_period_end, cancel_at_period_end, provider_subscription_id   for the billing page
--
-- THE RULE (brief 127 Q4 default: a lapsed plan drops to Free, nothing is deleted):
--   1. an unexpired billing_grants row wins;
--   2. else the best subscription whose status is active, trialing or past_due. past_due keeps the plan:
--      it is Stripe's retry window (Smart Retries), and cutting a student off mid-retry for a card hiccup
--      is the wrong default. The highest plan wins (sort_order), then the latest period end;
--   3. else Free, with status 'none'.
--   incomplete, incomplete_expired, canceled, unpaid and paused grant nothing.
--
-- WHO. SECURITY INVOKER: a signed-in user reads through row security, and asking for another user
-- raises 42501. service_role and SECURITY DEFINER callers (Phase 30's runner functions, owned by
-- postgres) may ask for any user. anon may not call it. A job function owned by Phase 28's tenant_job
-- (247) reads through that role's own policies: it sees the plan of the account it acts for, and any
-- other account comes back as Free (row security hides their rows; it fails closed, never open).
--
-- Additive: one function; on a database with Phase 28's tenant_job role, its read-only access.
--

do $$
begin
  if to_regclass('public.billing_grants') is null then
    raise exception '272: billing_grants does not exist; apply 270 first';
  end if;
end $$;

create or replace function public.billing_entitlements(p_user uuid default auth.uid())
returns table (
  plan_id                    text,
  plan_name                  text,
  source                     text,
  status                     text,
  ai_modes                   text[],
  ai_monthly_cap_usd_micros  bigint,
  allowed_model_tiers        text[],
  max_courses                integer,
  current_period_end         timestamptz,
  cancel_at_period_end       boolean,
  provider_subscription_id   text
)
  language plpgsql stable security invoker set search_path = ''
as $$
begin
  if p_user is null then
    raise exception 'billing_entitlements: no user' using errcode = '22023';
  end if;
  -- A user asks only about themselves. (Inside a SECURITY DEFINER caller current_user is that
  -- function's owner, so Phase 30's runner functions pass this check by design.) Two IFs, not one AND:
  -- PL/pgSQL prepares an expression only when it reaches it, so a caller that may not use schema auth
  -- (Phase 28's tenant_job, contract v3 section 4b) never resolves auth.uid().
  if current_user in ('authenticated', 'anon') then
    if p_user is distinct from auth.uid() then
      raise exception 'billing_entitlements: not your account' using errcode = '42501';
    end if;
  end if;

  return query
  with grant_row as (
    select g.plan_id, 'grant'::text as source, 'comped'::text as status,
           null::timestamptz as period_end, false as cancel_at_end, null::text as sub_id, 1 as rank
      from public.billing_grants g
     where g.owner_id = p_user and (g.expires_at is null or g.expires_at > now())
  ),
  sub_row as (
    select s.plan_id, 'subscription'::text, s.status, s.current_period_end, s.cancel_at_period_end,
           s.provider_subscription_id, 2
      from public.billing_subscriptions s
      join public.billing_plans p on p.id = s.plan_id
     where s.owner_id = p_user and s.status in ('active', 'trialing', 'past_due')
     order by p.sort_order desc, s.current_period_end desc nulls last
     limit 1
  ),
  default_row as (
    select 'free'::text, 'default'::text, 'none'::text, null::timestamptz, false, null::text, 3
  ),
  pick as (
    select * from (select * from grant_row union all select * from sub_row union all select * from default_row) u
     order by u.rank limit 1
  )
  select p.id, p.name, k.source, k.status, p.ai_modes, p.ai_monthly_cap_usd_micros,
         p.allowed_model_tiers, p.max_courses, k.period_end, k.cancel_at_end, k.sub_id
    from pick k
    join public.billing_plans p on p.id = k.plan_id;
end $$;

comment on function public.billing_entitlements(uuid) is
  'What a user may do, from their plan (migration 272, Phase 31). The ONE place entitlements are read: '
  'grant, else the best active/trialing/past_due subscription, else Free. Always one row. A user may '
  'ask only about themselves (42501 otherwise); service_role and definer callers about anyone.';

revoke all on function public.billing_entitlements(uuid) from public, anon;
grant execute on function public.billing_entitlements(uuid) to authenticated, service_role;

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'db_test_runner') then
    execute 'grant execute on function public.billing_entitlements(uuid) to db_test_runner';
  end if;
  -- Phase 28's job role (247, contract v3 section 4b): read-only, its own rows by private.acting_owner().
  -- 247 granted tenant_job the tables that existed then; these came later, so they are granted here.
  if exists (select 1 from pg_roles where rolname = 'tenant_job')
     and to_regprocedure('private.acting_owner()') is not null then
    execute 'grant execute on function public.billing_entitlements(uuid) to tenant_job';
    execute 'grant select on public.billing_plans, public.billing_grants, public.billing_subscriptions to tenant_job';
    execute 'drop policy if exists billing_plans_tenant_job on public.billing_plans';
    execute 'create policy billing_plans_tenant_job on public.billing_plans for select to tenant_job using (true)';
    execute 'drop policy if exists billing_grants_tenant_job on public.billing_grants';
    execute 'create policy billing_grants_tenant_job on public.billing_grants for select to tenant_job
               using (owner_id = (select private.acting_owner()))';
    execute 'drop policy if exists billing_subscriptions_tenant_job on public.billing_subscriptions';
    execute 'create policy billing_subscriptions_tenant_job on public.billing_subscriptions for select to tenant_job
               using (owner_id = (select private.acting_owner()))';
  end if;
  if has_function_privilege('anon', 'public.billing_entitlements(uuid)', 'execute') then
    raise exception '272: anon can call billing_entitlements';
  end if;
end $$;
