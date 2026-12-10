-- bb2dash :: db/tests/phase30_ai_providers.sql
-- Phase 30 (AI providers): 260 user_secrets, 261 provider settings, 262 usage, 263 the runner's functions.
-- Three users: A the operator (app_owner(), on the subscription allow-list), B and C two students.
--
-- What it proves, by section:
--   1. Secrets. Only service_role stores; a second store revokes the first; nobody reads a ciphertext
--      through the API (authenticated, service_role); B sees only B's rows; the owner's revoke drops the
--      ciphertext.
--   2. Modes. subscription_cli is the operator's alone; byok needs a key marked valid; app_key needs the
--      plan (closed while billing_entitlements() does not exist, open with a stub of it).
--   3. Route. A runner gets a route only for a request it holds; the owner comes from the request; byok
--      hands over the sealed key and logs the use; no mode -> provider_not_configured; the app-key month
--      spent -> usage_limit; a rejected key -> invalid, and the next route refuses.
--   4. Usage. Costed at list price; the CLI only for the operator; ai_usage_month sums by mode and refuses
--      another user's uid.
--   5. ai_settings_view (264): the caller's own facts, the key's hint and status without its ciphertext,
--      subscription_cli offered to the operator alone, nothing for anon.
--
-- RUN IT: psql -U supabase_admin -v ON_ERROR_STOP=1 -f db/tests/phase30_ai_providers.sql (a superuser, so it may SET ROLE
-- workspace_runner), on Phase 28's local chain (scripts/tenancy-localdb, with Phase 27's 230; EXTRA = 260-264). Nothing is committed:
-- one transaction, rolled back at the end. Each identity switch sets both request.jwt.claims and the older
-- request.jwt.claim.sub, so auth.uid() reads the same user under the image's old definition and the new.
-- Fixture users are inserted inside it when absent.

begin;

-- On Phase 28's chain (240+) the sign-up gate refuses new accounts while the single-tenant bridge is on,
-- and wants an @syr.edu email with an invite code once it is off (contract v2, 4a); on the stand-in there is
-- no gate. Both are handled here, inside the rolled-back transaction.
do $$ begin
  if to_regclass('public.tenancy_settings') is not null then
    execute 'update public.tenancy_settings set single_tenant_bridge = false';
  end if;
  if to_regclass('public.invite_codes') is not null then
    execute $q$insert into public.invite_codes (code, max_uses) values ('PHASE30TEST', 3)$q$;
  end if;
end $$;
insert into auth.users (id, email, aud, role, raw_user_meta_data)
values ('00000000-0000-4000-8000-0000000000a1', 'operator30@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE30TEST"}'),
       ('00000000-0000-4000-8000-0000000000b1', 'student-b30@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE30TEST"}'),
       ('00000000-0000-4000-8000-0000000000c1', 'student-c30@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE30TEST"}')
on conflict (id) do nothing;

create temp table _t (k text primary key, v text) on commit drop;
grant all on _t to authenticated, service_role, workspace_runner;

-- The operator for this test is A, whatever app_owner() seeded.
insert into public.ai_operator_cli_owners (owner_id, note)
values ('00000000-0000-4000-8000-0000000000a1', 'phase30 test operator') on conflict do nothing;
delete from public.ai_operator_cli_owners where owner_id <> '00000000-0000-4000-8000-0000000000a1';

-- 49 bytes is the smallest sealed box (48 bytes of overhead + 1); the content is opaque to the database.
create temp table _fx (owner uuid, ct bytea) on commit drop;
insert into _fx values ('00000000-0000-4000-8000-0000000000b1', decode(repeat('ab', 120), 'hex')),
                       ('00000000-0000-4000-8000-0000000000c1', decode(repeat('cd', 120), 'hex'));
grant select on _fx to service_role;

-- =============================================================================================
-- 1. Secrets
-- =============================================================================================
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('request.jwt.claim.sub', '', true);
insert into _t select 'b_key_1', public.user_secret_store('00000000-0000-4000-8000-0000000000b1', 'anthropic_api_key', 'ai-v1',
  (select ct from _fx where owner = '00000000-0000-4000-8000-0000000000b1'), 'a1B2', 'unverified')::text;
insert into _t select 'b_key_2', public.user_secret_store('00000000-0000-4000-8000-0000000000b1', 'anthropic_api_key', 'ai-v1',
  (select ct from _fx where owner = '00000000-0000-4000-8000-0000000000b1'), 'c3D4', 'unverified')::text;
insert into _t select 'c_key', public.user_secret_store('00000000-0000-4000-8000-0000000000c1', 'anthropic_api_key', 'ai-v1',
  (select ct from _fx where owner = '00000000-0000-4000-8000-0000000000c1'), 'zz99', 'unverified')::text;

do $$ begin
  begin
    perform ciphertext from public.user_secrets limit 1;
    raise exception 'FAIL 1a: service_role read a ciphertext';
  exception when insufficient_privilege then null; end;
  -- A key sealed to the sync's key is refused for an API key.
  begin
    perform public.user_secret_store('00000000-0000-4000-8000-0000000000b1', 'anthropic_api_key', 'bb-v1',
      decode(repeat('ab', 60), 'hex'), null, 'unverified');
    raise exception 'FAIL 1b: an API key sealed to bb-v1 was stored';
  exception when check_violation then null; end;
end $$;
reset role;

do $$ begin
  if (select count(*) from public.user_secrets where owner_id = '00000000-0000-4000-8000-0000000000b1' and status <> 'revoked') <> 1 then
    raise exception 'FAIL 1c: B does not have exactly one live key';
  end if;
  if (select ciphertext from public.user_secrets where id = (select v::uuid from _t where k = 'b_key_1')) is not null
     or (select status from public.user_secrets where id = (select v::uuid from _t where k = 'b_key_1')) <> 'revoked' then
    raise exception 'FAIL 1d: the first key was not revoked by the second store';
  end if;
end $$;

-- B, signed in.
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000b1","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000b1', true);
do $$ begin
  if (select count(*) from public.user_secrets) <> 2 then  -- B's revoked + B's live, never C's
    raise exception 'FAIL 1e: B sees % secret rows', (select count(*) from public.user_secrets);
  end if;
  if exists (select 1 from public.user_secrets where owner_id <> auth.uid()) then
    raise exception 'FAIL 1f: B sees another owner''s secret';
  end if;
  begin
    perform * from public.user_secrets;
    raise exception 'FAIL 1g: select * (with the ciphertext) worked for authenticated';
  exception when insufficient_privilege then null; end;
  begin
    perform public.user_secret_store(auth.uid(), 'anthropic_api_key', 'ai-v1', decode(repeat('ab', 60), 'hex'), null, 'valid');
    raise exception 'FAIL 1h: authenticated called user_secret_store';
  exception when insufficient_privilege then null; end;
  begin
    insert into public.user_secrets (kind, key_id, ciphertext, status) values ('anthropic_api_key', 'ai-v1', decode(repeat('ab', 60), 'hex'), 'valid');
    raise exception 'FAIL 1i: authenticated inserted a secret directly';
  exception when insufficient_privilege then null; end;
end $$;

-- =============================================================================================
-- 2. Modes
-- =============================================================================================
do $$ begin
  begin
    perform public.ai_settings_set_mode('subscription_cli');
    raise exception 'FAIL 2a: B chose subscription_cli';
  exception when insufficient_privilege then null; end;
  begin
    perform public.ai_settings_set_mode('byok');
    raise exception 'FAIL 2b: B chose byok with an unverified key';
  exception when invalid_parameter_value then null; end;
  begin
    perform public.ai_settings_set_mode('app_key');
    raise exception 'FAIL 2c: app_key allowed with no billing_entitlements()';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('request.jwt.claim.sub', '', true);
select public.user_secret_mark((select v::uuid from _t where k = 'b_key_2'), '00000000-0000-4000-8000-0000000000b1', 'valid');
reset role;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000b1","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000b1', true);
select public.ai_settings_set_mode('byok');
reset role;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000a1', true);
select public.ai_settings_set_mode('subscription_cli');
reset role;

do $$ begin
  if public.ai_effective_mode('00000000-0000-4000-8000-0000000000b1') <> 'byok'
     or public.ai_effective_mode('00000000-0000-4000-8000-0000000000a1') <> 'subscription_cli'
     or public.ai_effective_mode('00000000-0000-4000-8000-0000000000c1') is not null then
    raise exception 'FAIL 2d: effective modes are wrong';
  end if;
end $$;

-- A stub of Phase 31's function: C's plan allows app_key with a 1,000 micro-dollar (US$ 0.001) cap. Where
-- Phase 31's real one is applied it is dropped first, inside this rolled-back transaction
-- (phase30_31_billing.sql tests against the real one).
drop function if exists public.billing_entitlements(uuid);
create function public.billing_entitlements(p_user uuid)
  returns table (plan_id text, ai_modes text[], ai_monthly_cap_usd_micros bigint, allowed_model_tiers text[],
                 max_courses integer, status text)
  language sql stable as $$
  select 'test', array['byok', 'app_key'], 1000::bigint, array['haiku', 'sonnet'], 6, 'active'
$$;

do $$ begin
  -- With no row chosen, an entitled owner defaults to app_key.
  if public.ai_effective_mode('00000000-0000-4000-8000-0000000000c1') <> 'app_key' then
    raise exception 'FAIL 2e: C does not default to app_key once the plan allows it';
  end if;
end $$;

-- =============================================================================================
-- 3. Route
-- =============================================================================================
-- The shape Phase 28's chain has (title, a user message per request, composite keys); the stand-in
-- mirrors it. Columns not named here have defaults on both.
insert into public.workspace_conversations (id, owner_id, title) values
  ('00000000-0000-4000-8000-00000000cb01', '00000000-0000-4000-8000-0000000000b1', 'phase30 B'),
  ('00000000-0000-4000-8000-00000000cc01', '00000000-0000-4000-8000-0000000000c1', 'phase30 C'),
  ('00000000-0000-4000-8000-00000000ca01', '00000000-0000-4000-8000-0000000000a1', 'phase30 A');
insert into public.workspace_messages (id, owner_id, conversation_id, role, content) values
  ('00000000-0000-4000-8000-00000000eb01', '00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-00000000cb01', 'user', 'q'),
  ('00000000-0000-4000-8000-00000000ec01', '00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-00000000cc01', 'user', 'q'),
  ('00000000-0000-4000-8000-00000000ea01', '00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-00000000ca01', 'user', 'q');
with x as (insert into public.workspace_requests (owner_id, conversation_id, user_message_id, state, claimed_by)
  values ('00000000-0000-4000-8000-0000000000b1', '00000000-0000-4000-8000-00000000cb01', '00000000-0000-4000-8000-00000000eb01', 'claimed', 'workspace@test-1') returning id) insert into _t select 'req_b', id::text from x;
with x as (insert into public.workspace_requests (owner_id, conversation_id, user_message_id, state, claimed_by)
  values ('00000000-0000-4000-8000-0000000000c1', '00000000-0000-4000-8000-00000000cc01', '00000000-0000-4000-8000-00000000ec01', 'claimed', 'workspace@test-1') returning id) insert into _t select 'req_c', id::text from x;
with x as (insert into public.workspace_requests (owner_id, conversation_id, user_message_id, state, claimed_by)
  values ('00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-00000000ca01', '00000000-0000-4000-8000-00000000ea01', 'claimed', 'workspace@test-1') returning id) insert into _t select 'req_a', id::text from x;
insert into public.workspace_conversation_state (conversation_id, owner_id, job_claimed_by, job_claimed_at)
  values ('00000000-0000-4000-8000-00000000cc01', '00000000-0000-4000-8000-0000000000c1', 'rolling:workspace@test-1', now());

-- The runner logs in with no JWT: no auth.uid(), so the acting owner is the one its functions act for.
select set_config('request.jwt.claims', '', true);
select set_config('request.jwt.claim.sub', '', true);
set local role workspace_runner;
do $$
declare
  r jsonb;
begin
  -- B: byok, the sealed key handed over.
  r := public.workspace_ai_route('workspace@test-1', (select v::bigint from _t where k = 'req_b'), null);
  if r ->> 'mode' <> 'byok' or r ->> 'refusal' is not null or r -> 'secret' ->> 'key_id' <> 'ai-v1'
     or r -> 'secret' ->> 'id' <> (select v from _t where k = 'b_key_2')
     or decode(r -> 'secret' ->> 'ciphertext', 'base64') <> decode(repeat('ab', 120), 'hex')
     or r ->> 'owner_id' <> '00000000-0000-4000-8000-0000000000b1'
     -- B pays: every tier, though B's plan (the stub) names Haiku and Sonnet for the app's key.
     or r -> 'model_tiers' <> '["haiku", "sonnet", "opus"]'::jsonb then
    raise exception 'FAIL 3a: B''s route is %', r;
  end if;
  -- Another runner does not hold it.
  begin
    perform public.workspace_ai_route('workspace@test-2', (select v::bigint from _t where k = 'req_b'), null);
    raise exception 'FAIL 3b: a runner routed a request it does not hold';
  exception when invalid_parameter_value then null; end;
  -- Both or neither of request and conversation.
  begin
    perform public.workspace_ai_route('workspace@test-1', null, null);
    raise exception 'FAIL 3c: a route with no request and no conversation';
  exception when invalid_parameter_value then null; end;
  -- C: app_key, the cap untouched.
  r := public.workspace_ai_route('workspace@test-1', (select v::bigint from _t where k = 'req_c'), null);
  if r ->> 'mode' <> 'app_key' or r ->> 'refusal' is not null or (r ->> 'cap_remaining_usd_micros')::bigint <> 1000
     or r -> 'secret' <> 'null'::jsonb or r -> 'model_tiers' <> '["haiku", "sonnet"]'::jsonb then
    raise exception 'FAIL 3d: C''s route is %', r;
  end if;
  -- C's background job, by its lease.
  r := public.workspace_ai_route('workspace@test-1', null, '00000000-0000-4000-8000-00000000cc01');
  if r ->> 'owner_id' <> '00000000-0000-4000-8000-0000000000c1' or r ->> 'mode' <> 'app_key' then
    raise exception 'FAIL 3e: C''s job route is %', r;
  end if;
  -- A: the operator's subscription, every tier.
  r := public.workspace_ai_route('workspace@test-1', (select v::bigint from _t where k = 'req_a'), null);
  if r ->> 'mode' <> 'subscription_cli' or r -> 'model_tiers' <> '["haiku", "sonnet", "opus"]'::jsonb then
    raise exception 'FAIL 3f: A''s route is %', r;
  end if;
  -- The runner reaches no table.
  begin
    perform 1 from public.user_secrets limit 1;
    raise exception 'FAIL 3g: workspace_runner read user_secrets';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

do $$ begin
  if (select count(*) from public.user_secret_uses where secret_id = (select v::uuid from _t where k = 'b_key_2')
        and used_by = 'workspace@test-1' and purpose = 'workspace request ' || (select v from _t where k = 'req_b')) <> 1
     or (select last_used_at from public.user_secrets where id = (select v::uuid from _t where k = 'b_key_2')) is null then
    raise exception 'FAIL 3h: the hand-over of B''s key was not logged';
  end if;
end $$;

-- =============================================================================================
-- 4. Usage, the cap, the rejected key
-- =============================================================================================
-- The runner logs in with no JWT: no auth.uid(), so the acting owner is the one its functions act for.
select set_config('request.jwt.claims', '', true);
select set_config('request.jwt.claim.sub', '', true);
set local role workspace_runner;
do $$
declare
  r jsonb;
begin
  -- 9,000 Haiku input tokens + 200 output = 900 + 100 = 1,000 micro-dollars: C's whole cap.
  perform public.workspace_ai_usage_put('workspace@test-1', (select v::bigint from _t where k = 'req_c'), null,
    '{"billing_mode":"app_key","provider":"frontier-api","model":"claude-haiku-5-5","turn_kind":"answer","input_tokens":9000,"output_tokens":200}');
  r := public.workspace_ai_route('workspace@test-1', (select v::bigint from _t where k = 'req_c'), null);
  if r ->> 'refusal' is distinct from 'usage_limit' or (r ->> 'cap_remaining_usd_micros')::bigint <> 0 then
    raise exception 'FAIL 4a: C''s spent month routes as %', r;
  end if;
  -- An unknown model is refused rather than recorded at no cost.
  begin
    perform public.workspace_ai_usage_put('workspace@test-1', (select v::bigint from _t where k = 'req_b'), null,
      '{"billing_mode":"byok","provider":"frontier-api","model":"gpt-9","turn_kind":"answer","input_tokens":1}');
    raise exception 'FAIL 4b: an unpriced model was recorded';
  exception when invalid_parameter_value then null; end;
  -- The CLI is the operator's only.
  begin
    perform public.workspace_ai_usage_put('workspace@test-1', (select v::bigint from _t where k = 'req_b'), null,
      '{"billing_mode":"subscription_cli","provider":"claude-cli","model":"claude-sonnet-5-5","turn_kind":"answer","reported_cost_usd":0.01}');
    raise exception 'FAIL 4c: a claude-cli call recorded for a student';
  exception when invalid_parameter_value then null; end;
  perform public.workspace_ai_usage_put('workspace@test-1', (select v::bigint from _t where k = 'req_a'), null,
    '{"billing_mode":"subscription_cli","provider":"claude-cli","model":"claude-sonnet-5-5","turn_kind":"answer","reported_cost_usd":0.0123}');
  -- B's own key: 1M Sonnet input + 100K output = 2,000,000 + 1,000,000 micro-dollars.
  perform public.workspace_ai_usage_put('workspace@test-1', (select v::bigint from _t where k = 'req_b'), null,
    '{"billing_mode":"byok","provider":"frontier-api","model":"claude-sonnet-5-5","turn_kind":"answer","input_tokens":1000000,"output_tokens":100000,"cache_read_tokens":10}');
  -- Anthropic refuses B's key: marked invalid, and the next route refuses.
  if not public.workspace_ai_key_rejected('workspace@test-1', (select v::bigint from _t where k = 'req_b'), null,
                                          (select v::uuid from _t where k = 'b_key_2')) then
    raise exception 'FAIL 4d: the rejected key was not marked';
  end if;
  -- C's key id named on B's request changes nothing.
  if public.workspace_ai_key_rejected('workspace@test-1', (select v::bigint from _t where k = 'req_b'), null,
                                      (select v::uuid from _t where k = 'c_key')) then
    raise exception 'FAIL 4e: B''s request marked C''s key';
  end if;
  r := public.workspace_ai_route('workspace@test-1', (select v::bigint from _t where k = 'req_b'), null);
  if r ->> 'refusal' is distinct from 'provider_not_configured' then
    raise exception 'FAIL 4f: an invalid key still routes: %', r;
  end if;
end $$;
reset role;

do $$ begin
  if (select cost_usd_micros from public.ai_usage_events where request_id = (select v::bigint from _t where k = 'req_b')) <> 3000001
     or (select cost_usd_micros from public.ai_usage_events where request_id = (select v::bigint from _t where k = 'req_a')) <> 12300
     or (select cost_source from public.ai_usage_events where request_id = (select v::bigint from _t where k = 'req_a')) <> 'provider_reported' then
    raise exception 'FAIL 4g: a cost is wrong';
  end if;
  if (select status from public.user_secrets where id = (select v::uuid from _t where k = 'c_key')) <> 'unverified' then
    raise exception 'FAIL 4h: C''s key changed';
  end if;
end $$;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000b1","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000b1', true);
do $$
declare
  u record;
begin
  select * into u from public.ai_usage_month();
  if u.cost_usd_micros <> 3000001 or u.byok_cost_usd_micros <> 3000001 or u.app_key_cost_usd_micros <> 0
     or u.input_tokens <> 1000010 or u.output_tokens <> 100000 or u.calls <> 1 then
    raise exception 'FAIL 4i: B''s month is %', u;
  end if;
  begin
    perform public.ai_usage_month('00000000-0000-4000-8000-0000000000c1');
    raise exception 'FAIL 4j: B read C''s usage';
  exception when insufficient_privilege then null; end;
  if (select count(*) from public.ai_usage_events) <> 1 then
    raise exception 'FAIL 4k: B sees another owner''s usage rows';
  end if;
  -- The owner's revoke drops the ciphertext.
  if not public.user_secret_revoke('anthropic_api_key') then
    raise exception 'FAIL 4l: B''s revoke found no key';
  end if;
end $$;
reset role;

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('request.jwt.claim.sub', '', true);
do $$ begin
  if (select app_key_cost_usd_micros from public.ai_usage_month('00000000-0000-4000-8000-0000000000c1')) <> 1000 then
    raise exception 'FAIL 4m: service_role cannot read C''s month';
  end if;
end $$;
reset role;

do $$ begin
  if exists (select 1 from public.user_secrets where owner_id = '00000000-0000-4000-8000-0000000000b1' and ciphertext is not null) then
    raise exception 'FAIL 4n: a revoked key kept its ciphertext';
  end if;
end $$;

-- =============================================================================================
-- 5. The settings page's one read (264): own facts only, no ciphertext
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000b1","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000b1', true);
do $$
declare
  v jsonb := public.ai_settings_view();
begin
  if v ->> 'chosen_mode' <> 'byok' or v -> 'modes' <> '["byok", "app_key"]'::jsonb
     or v -> 'model_tiers' <> '["haiku", "sonnet"]'::jsonb or (v ->> 'cap_usd_micros')::bigint <> 1000
     or not (v ->> 'plan_known')::boolean then
    raise exception 'FAIL 5a: B''s view is %', v;
  end if;
  -- B revoked the key in section 4: no key, and the month still shows B's spend.
  if v -> 'key' <> 'null'::jsonb or (v -> 'usage' ->> 'byok_cost_usd_micros')::bigint <> 3000001 then
    raise exception 'FAIL 5b: B''s key or month is wrong in %', v;
  end if;
end $$;
reset role;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000c1', true);
do $$
declare
  v jsonb := public.ai_settings_view();
begin
  if v -> 'key' ->> 'hint' <> 'zz99' or v -> 'key' ->> 'status' <> 'unverified' or v -> 'key' ? 'ciphertext'
     or v ->> 'mode' <> 'app_key' or v -> 'chosen_mode' <> 'null'::jsonb
     or (v -> 'usage' ->> 'app_key_cost_usd_micros')::bigint <> 1000 then
    raise exception 'FAIL 5c: C''s view is %', v;
  end if;
end $$;
reset role;

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-0000000000a1","role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-0000000000a1', true);
do $$ begin
  if not (public.ai_settings_view() -> 'modes') ? 'subscription_cli' then
    raise exception 'FAIL 5d: the operator is not offered subscription_cli';
  end if;
end $$;
reset role;

set local role anon;
select set_config('request.jwt.claims', '{"role":"anon"}', true);
select set_config('request.jwt.claim.sub', '', true);
do $$ begin
  begin
    perform public.ai_settings_view();
    raise exception 'FAIL 5e: anon read a settings view';
  exception when insufficient_privilege then null; end;
end $$;
reset role;

select 'phase30_ai_providers: PASS' as result;
rollback;
