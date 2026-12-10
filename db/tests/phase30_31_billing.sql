-- bb2dash :: db/tests/phase30_31_billing.sql
-- Phase 30's AI routing (260-264) read against Phase 31's real billing (270-273), not a stub: plans
-- Free / Student / Owner as 270 seeds them, a subscription and a comp as 270's tables hold them, and
-- billing_entitlements() (272) called from the runner's tenant_job functions. Three users: O the operator
-- (comped on the Owner plan), S a Student subscriber, F on Free.
--
-- What it proves:
--   1. Free: byok only; app_key refused; with a valid key of F's own the route is byok and every tier
--      (Free names no tier: those bound the app's key only).
--   2. Student: app_key by default, the plan's US$ 3.00 cap and Haiku and Sonnet; the month spent at list
--      price refuses with usage_limit; a canceled subscription drops to Free and the route refuses.
--   3. Owner (a comp): subscription_cli for the operator, every tier, no cap; the settings view lists it.
--
-- RED until both 260-264 and 270-272 are applied (section 0 says which is missing). RUN IT: as
-- supabase_admin (it may SET ROLE workspace_runner) on Phase 28's local chain with EXTRA = 260-264 and
-- Phase 31's 270-273. One transaction, rolled back.

begin;

do $$ begin
  if to_regprocedure('public.workspace_ai_route(text, bigint, uuid)') is null then
    raise exception 'FAIL phase30_31 (0): migrations 260-264 are not applied';
  end if;
  if to_regclass('public.billing_plans') is null or to_regprocedure('public.billing_entitlements(uuid)') is null then
    raise exception 'FAIL phase30_31 (0): Phase 31''s 270-272 are not applied';
  end if;
  if to_regclass('public.tenancy_settings') is not null then
    execute 'update public.tenancy_settings set single_tenant_bridge = false';
  end if;
  if to_regclass('public.invite_codes') is not null then
    execute $q$insert into public.invite_codes (code, max_uses) values ('PHASE3031TEST', 3)$q$;
  end if;
end $$;

insert into auth.users (id, email, aud, role, raw_user_meta_data)
values ('00000000-0000-4000-8000-0000000003a1', 'operator3031@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE3031TEST"}'),
       ('00000000-0000-4000-8000-0000000003b1', 'student3031@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE3031TEST"}'),
       ('00000000-0000-4000-8000-0000000003c1', 'free3031@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE3031TEST"}')
on conflict (id) do nothing;

create temp table _t (k text primary key, v text) on commit drop;
grant all on _t to authenticated, service_role, workspace_runner;

-- O is the operator and comped on Owner; S subscribes to Student (the fake provider); F has nothing: Free.
delete from public.ai_operator_cli_owners;
insert into public.ai_operator_cli_owners (owner_id, note) values ('00000000-0000-4000-8000-0000000003a1', 'phase30_31 operator');
insert into public.billing_grants (owner_id, plan_id, reason)
values ('00000000-0000-4000-8000-0000000003a1', 'owner', 'phase30_31 test') on conflict (owner_id) do update set plan_id = 'owner';
insert into public.billing_subscriptions (owner_id, provider, provider_subscription_id, provider_customer_id, plan_id, status,
                                          current_period_start, current_period_end, last_event_at)
values ('00000000-0000-4000-8000-0000000003b1', 'fake', 'sub_phase3031s', 'cus_phase3031s', 'student', 'active',
        now() - interval '1 day', now() + interval '29 days', now());

-- The workspace rows each route reads its owner from.
insert into public.workspace_conversations (id, owner_id, title) values
  ('00000000-0000-4000-8000-0000000d3a01', '00000000-0000-4000-8000-0000000003a1', 'phase30_31 O'),
  ('00000000-0000-4000-8000-0000000d3b01', '00000000-0000-4000-8000-0000000003b1', 'phase30_31 S'),
  ('00000000-0000-4000-8000-0000000d3c01', '00000000-0000-4000-8000-0000000003c1', 'phase30_31 F');
insert into public.workspace_messages (id, owner_id, conversation_id, role, content) values
  ('00000000-0000-4000-8000-0000000e3a01', '00000000-0000-4000-8000-0000000003a1', '00000000-0000-4000-8000-0000000d3a01', 'user', 'q'),
  ('00000000-0000-4000-8000-0000000e3b01', '00000000-0000-4000-8000-0000000003b1', '00000000-0000-4000-8000-0000000d3b01', 'user', 'q'),
  ('00000000-0000-4000-8000-0000000e3c01', '00000000-0000-4000-8000-0000000003c1', '00000000-0000-4000-8000-0000000d3c01', 'user', 'q');
with x as (insert into public.workspace_requests (owner_id, conversation_id, user_message_id, state, claimed_by)
  values ('00000000-0000-4000-8000-0000000003a1', '00000000-0000-4000-8000-0000000d3a01', '00000000-0000-4000-8000-0000000e3a01', 'claimed', 'workspace@test-3031') returning id)
  insert into _t select 'req_o', id::text from x;
with x as (insert into public.workspace_requests (owner_id, conversation_id, user_message_id, state, claimed_by)
  values ('00000000-0000-4000-8000-0000000003b1', '00000000-0000-4000-8000-0000000d3b01', '00000000-0000-4000-8000-0000000e3b01', 'claimed', 'workspace@test-3031') returning id)
  insert into _t select 'req_s', id::text from x;
with x as (insert into public.workspace_requests (owner_id, conversation_id, user_message_id, state, claimed_by)
  values ('00000000-0000-4000-8000-0000000003c1', '00000000-0000-4000-8000-0000000d3c01', '00000000-0000-4000-8000-0000000e3c01', 'claimed', 'workspace@test-3031') returning id)
  insert into _t select 'req_f', id::text from x;

-- =============================================================================================
-- 1. Free
-- =============================================================================================
do $$ begin
  if public.ai_effective_mode('00000000-0000-4000-8000-0000000003c1') is not null then
    raise exception 'FAIL 1a: F has a mode with no key: %', public.ai_effective_mode('00000000-0000-4000-8000-0000000003c1');
  end if;
end $$;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000003c1","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000003c1', true);
do $$ begin
  begin
    perform public.ai_settings_set_mode('app_key');
    raise exception 'FAIL 1b: Free chose app_key';
  exception when insufficient_privilege then null; end;
  if (select public.ai_settings_view() -> 'modes') <> '["byok"]'::jsonb then
    raise exception 'FAIL 1c: F''s view offers %', public.ai_settings_view() -> 'modes';
  end if;
end $$;
reset role;

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('request.jwt.claim.sub', '', true);
insert into _t select 'f_key', public.user_secret_store('00000000-0000-4000-8000-0000000003c1', 'anthropic_api_key', 'ai-v1',
  decode(repeat('ef', 120), 'hex'), 'f00d', 'unverified')::text;
select public.user_secret_mark((select v::uuid from _t where k = 'f_key'), '00000000-0000-4000-8000-0000000003c1', 'valid');
reset role;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000003c1","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000003c1', true);
select public.ai_settings_set_mode('byok');
reset role;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000003a1","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000003a1', true);
select public.ai_settings_set_mode('subscription_cli');
reset role;

-- =============================================================================================
-- 2, 3. Routes, as the runner (no JWT: the acting owner is the one its functions act for)
-- =============================================================================================
select set_config('request.jwt.claims', '', true);
select set_config('request.jwt.claim.sub', '', true);
set local role workspace_runner;
do $$
declare
  r jsonb;
begin
  r := public.workspace_ai_route('workspace@test-3031', (select v::bigint from _t where k = 'req_f'), null);
  if r ->> 'mode' <> 'byok' or r ->> 'refusal' is not null or r -> 'model_tiers' <> '["haiku", "sonnet", "opus"]'::jsonb
     or r -> 'secret' ->> 'id' <> (select v from _t where k = 'f_key') then
    raise exception 'FAIL 1d: F''s route is %', r - 'secret';
  end if;

  r := public.workspace_ai_route('workspace@test-3031', (select v::bigint from _t where k = 'req_s'), null);
  if r ->> 'mode' <> 'app_key' or r ->> 'refusal' is not null or (r ->> 'cap_remaining_usd_micros')::bigint <> 3000000
     or r -> 'model_tiers' <> '["haiku", "sonnet"]'::jsonb or r -> 'secret' <> 'null'::jsonb then
    raise exception 'FAIL 2a: S''s route is %', r;
  end if;

  r := public.workspace_ai_route('workspace@test-3031', (select v::bigint from _t where k = 'req_o'), null);
  if r ->> 'mode' <> 'subscription_cli' or r ->> 'refusal' is not null or r -> 'model_tiers' <> '["haiku", "sonnet", "opus"]'::jsonb
     or r -> 'cap_remaining_usd_micros' <> 'null'::jsonb then
    raise exception 'FAIL 3a: O''s route is %', r;
  end if;

  -- S spends the month: 1,000,000 Sonnet input tokens + 100,000 output = 2,000,000 + 1,000,000 micros.
  perform public.workspace_ai_usage_put('workspace@test-3031', (select v::bigint from _t where k = 'req_s'), null,
    '{"billing_mode":"app_key","provider":"frontier-api","model":"claude-sonnet-5-5","turn_kind":"answer","input_tokens":1000000,"output_tokens":100000}');
  r := public.workspace_ai_route('workspace@test-3031', (select v::bigint from _t where k = 'req_s'), null);
  if r ->> 'refusal' is distinct from 'usage_limit' or (r ->> 'cap_remaining_usd_micros')::bigint <> 0 then
    raise exception 'FAIL 2b: S''s spent month routes as %', r;
  end if;
end $$;
reset role;

do $$ begin
  if (select cost_usd_micros from public.ai_usage_events where owner_id = '00000000-0000-4000-8000-0000000003b1') <> 3000000 then
    raise exception 'FAIL 2c: S''s usage row is not US$ 3.00';
  end if;
  if (select app_key_cost_usd_micros from public.ai_usage_month('00000000-0000-4000-8000-0000000003b1')) <> 3000000 then
    raise exception 'FAIL 2d: ai_usage_month does not show S''s app-key spend';
  end if;
end $$;

-- S's subscription ends: the plan lapses to Free, which pays for no app key.
update public.billing_subscriptions set status = 'canceled', canceled_at = now(), ended_at = now()
 where provider_subscription_id = 'sub_phase3031s';
select set_config('request.jwt.claims', '', true);
select set_config('request.jwt.claim.sub', '', true);
set local role workspace_runner;
do $$
declare
  r jsonb := public.workspace_ai_route('workspace@test-3031', (select v::bigint from _t where k = 'req_s'), null);
begin
  if r ->> 'refusal' is distinct from 'provider_not_configured' then
    raise exception 'FAIL 2e: S''s lapsed plan routes as %', r;
  end if;
end $$;
reset role;

-- O's own view lists the operator path.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000003a1","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000003a1', true);
do $$
declare
  v jsonb := public.ai_settings_view();
begin
  if not (v -> 'modes') ? 'subscription_cli' or v ->> 'mode' <> 'subscription_cli' or not (v ->> 'plan_known')::boolean
     or v -> 'cap_usd_micros' <> 'null'::jsonb then
    raise exception 'FAIL 3b: O''s view is %', v;
  end if;
end $$;
reset role;

select 'phase30_31_billing: PASS' as result;
rollback;
