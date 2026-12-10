-- bb2dash :: db/migrations/263_workspace_ai_runner.sql
-- Phase 30 (AI providers), sprint 4. Block 260-269. Sorts after Phase 28's 240-249, which gives
-- workspace_requests and workspace_conversations their owner_id (tenancy contract v1, section 4).
--
-- WHY. The Workspace runner answered every question on the operator's Claude subscription (`claude -p`).
-- With other users it must, per request or background job, learn whose it is and how that owner pays:
-- the subscription (operator only), the owner's own key, or the app's key under the plan's cap. And it must
-- record what each call cost. The runner's login still holds no table grant: three more SECURITY DEFINER
-- functions, each of which checks the caller's claim and reads the owner FROM THE CLAIMED ROW, never from an
-- argument (contract v1, section 4).
--
-- RUN AS tenant_job (Phase 28, contract v3 section 4b). The three are owned by tenant_job (no BYPASSRLS), and
-- their first statement acts for the owner of the request or conversation named (private.act_for_*). Row
-- security then scopes every read and write to that owner, on top of the functions' own owner filters, which
-- stay. The claim check is a postgres-owned helper that reads the claim columns by id, and the functions
-- refuse when the claim's owner is not the acting owner.
--
-- WHAT
--   1. workspace_ai_claim_owner(runner, request, conversation)   internal: the claim check, returns the owner.
--        A request: state 'claimed' and claimed_by = the runner. A background job (rolling summary or memory
--        note, 196/199): the conversation's job lease is held by '<kind>:<runner>' and is under 5 minutes old.
--   2. workspace_ai_route(runner, request, conversation) -> jsonb
--        { owner_id, mode, model_tiers, cap_remaining_usd_micros, secret, refusal, prices }. With mode 'byok' the
--        secret is { id, key_id, ciphertext (base64) }: the sealed box only the runner's private key opens;
--        each hand-over is a user_secret_uses row and stamps last_used_at. refusal is null, or the error code
--        the runner closes the request with: 'provider_not_configured' (no mode, no key, an invalid key, a mode
--        the plan dropped) or 'usage_limit' (the app-key month is spent).
--   3. workspace_ai_usage_put(runner, request, conversation, event jsonb) -> bigint
--        One call's usage, costed here at list price (frontier-api) or at the CLI's own figure (claude-cli).
--   4. workspace_ai_key_rejected(runner, request, conversation, secret) -> boolean
--        Anthropic answered 401 to the owner's key: it is marked invalid, so the next request refuses at once
--        and the settings page says so.
--   5. grants to workspace_runner, and a guard.
--
-- workspace_runner goes from FOURTEEN SECURITY DEFINER functions to SEVENTEEN and still holds no grant on
-- any table, view or sequence. The provider id 'frontier-api' (140's list) is the Anthropic Messages API
-- path, so workspace_begin and the messages table need no change (both frozen).

do $$
begin
  if to_regclass('public.ai_usage_events') is null then
    raise exception '263: apply 262_ai_usage first';
  end if;
  if not exists (select 1 from pg_roles where rolname = 'workspace_runner') then
    raise exception '263: role workspace_runner does not exist; apply 142 first';
  end if;
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'workspace_requests' and column_name = 'owner_id')
     or not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'workspace_conversations' and column_name = 'owner_id') then
    raise exception '263: workspace_requests.owner_id / workspace_conversations.owner_id missing; apply Phase 28 (240-249) first';
  end if;
  if to_regprocedure('private.act_for_workspace_request(bigint)') is null
     or to_regprocedure('private.act_for_conversation(uuid)') is null then
    raise exception '263: private.act_for_workspace_request / act_for_conversation missing; apply Phase 28 (247) first';
  end if;
end $$;

-- =============================================================================================
-- 1. The claim check
-- =============================================================================================
create or replace function public.workspace_ai_claim_owner(p_runner text, p_request_id bigint, p_conversation_id uuid)
  returns uuid
  language plpgsql stable security definer set search_path = '' as $$
declare
  v_owner uuid;
  v_state text;
  v_by    text;
  v_at    timestamptz;
begin
  if p_runner is null or p_runner !~ '^[A-Za-z0-9@._:-]{1,100}$' then
    raise exception 'workspace_ai: the runner name is not a runner name' using errcode = '22023';
  end if;
  if (p_request_id is null) = (p_conversation_id is null) then
    raise exception 'workspace_ai: name a request or a conversation, exactly one' using errcode = '22023';
  end if;

  if p_request_id is not null then
    select r.owner_id, r.state, r.claimed_by into v_owner, v_state, v_by
      from public.workspace_requests r where r.id = p_request_id;
    if not found or v_state <> 'claimed' or v_by is distinct from p_runner then
      raise exception 'workspace_ai: request % is not claimed by this runner', p_request_id using errcode = '22023';
    end if;
    return v_owner;
  end if;

  select c.owner_id, s.job_claimed_by, s.job_claimed_at into v_owner, v_by, v_at
    from public.workspace_conversation_state s
    join public.workspace_conversations c on c.id = s.conversation_id
   where s.conversation_id = p_conversation_id;
  if not found or v_by is null or v_by not in ('rolling:' || p_runner, 'memory:' || p_runner)
     or v_at is null or v_at < now() - interval '5 minutes' then
    raise exception 'workspace_ai: the job on conversation % is not leased to this runner', p_conversation_id
      using errcode = '22023';
  end if;
  return v_owner;
end $$;

comment on function public.workspace_ai_claim_owner(text, bigint, uuid) is
  'Internal (263): the owner of a request the runner holds claimed, or of a conversation whose background-job '
  'lease it holds (under 5 minutes old); 22023 otherwise. The owner comes from the claimed row only.';

-- =============================================================================================
-- 2. workspace_ai_route
-- =============================================================================================
create or replace function public.workspace_ai_route(p_runner text, p_request_id bigint, p_conversation_id uuid)
  returns jsonb
  language plpgsql security definer set search_path = '' as $$
declare
  v_owner     uuid;
  v_mode      text;
  v_modes     text[];
  v_cap       bigint;
  v_tiers     text[];
  v_spent     bigint;
  v_remaining bigint;
  v_secret    record;
  v_refusal   text;
  v_payload   jsonb := null;
begin
  -- Contract v3, 4b: act for the named row's owner first; row security scopes everything after this.
  if p_request_id is not null then
    perform private.act_for_workspace_request(p_request_id);
  else
    perform private.act_for_conversation(p_conversation_id);
  end if;
  v_owner := public.workspace_ai_claim_owner(p_runner, p_request_id, p_conversation_id);
  if v_owner is distinct from (select private.acting_owner()) then
    raise exception 'workspace_ai: the claimed row''s owner is not the acting owner' using errcode = '42501';
  end if;
  v_mode := public.ai_effective_mode(v_owner);
  select e.ai_modes, e.cap_usd_micros, e.model_tiers into v_modes, v_cap, v_tiers
    from public.ai_entitlement(v_owner) e;

  if v_mode is null then
    v_refusal := 'provider_not_configured';
  elsif v_mode = 'subscription_cli' then
    -- The operator's own subscription: every tier, no app cap (the subscription has its own limits).
    v_tiers := array['haiku', 'sonnet', 'opus'];
  elsif not (v_mode = any (coalesce(v_modes, array[]::text[]))) then
    -- The plan no longer allows the stored mode (a downgrade).
    v_refusal := 'provider_not_configured';
  elsif v_mode = 'app_key' and cardinality(coalesce(v_tiers, array[]::text[])) = 0 then
    -- A plan that pays for no model tier pays for nothing.
    v_refusal := 'provider_not_configured';
  elsif v_mode = 'app_key' then
    select coalesce(sum(e.cost_usd_micros), 0) into v_spent
      from public.ai_usage_events e
     where e.owner_id = v_owner and e.billing_mode = 'app_key'
       and e.created_at >= date_trunc('month', now() at time zone 'UTC') at time zone 'UTC';
    if v_cap is not null then
      v_remaining := greatest(v_cap - v_spent, 0);
      if v_remaining = 0 then
        v_refusal := 'usage_limit';
      end if;
    end if;
  elsif v_mode = 'byok' then
    -- The owner pays: every tier, whatever the plan's tiers (those are what the app's key may spend on;
    -- Phase 31's Free plan lists none, Student two).
    v_tiers := array['haiku', 'sonnet', 'opus'];
    select s.id, s.key_id, s.ciphertext, s.status into v_secret
      from public.user_secrets s
     where s.owner_id = v_owner and s.kind = 'anthropic_api_key' and s.status in ('valid', 'unverified')
     limit 1;
    if not found then
      v_refusal := 'provider_not_configured';
    else
      v_payload := jsonb_build_object('id', v_secret.id, 'key_id', v_secret.key_id,
                                      'ciphertext', encode(v_secret.ciphertext, 'base64'));
      insert into public.user_secret_uses (owner_id, secret_id, used_by, purpose)
      values (v_owner, v_secret.id, p_runner,
              case when p_request_id is not null then 'workspace request ' || p_request_id
                   else 'workspace job, conversation ' || p_conversation_id end);
      update public.user_secrets s set last_used_at = now() where s.id = v_secret.id;
    end if;
  end if;

  return jsonb_build_object(
    'owner_id', v_owner,
    'mode', v_mode,
    'model_tiers', to_jsonb(coalesce(v_tiers, array[]::text[])),
    'cap_remaining_usd_micros', v_remaining,
    'secret', v_payload,
    'refusal', v_refusal,
    -- The list prices in force, so the runner can hold a turn to its budget while it runs. The money that
    -- is recorded is still costed here, by workspace_ai_usage_put.
    'prices', (select coalesce(jsonb_object_agg(p.model, jsonb_build_object(
                         'input', p.input_usd_per_mtok, 'output', p.output_usd_per_mtok,
                         'cache_write', p.cache_write_usd_per_mtok, 'cache_read', p.cache_read_usd_per_mtok,
                         'long_threshold', p.long_context_threshold_tokens,
                         'long_input', p.long_input_usd_per_mtok, 'long_output', p.long_output_usd_per_mtok)), '{}'::jsonb)
                 from public.ai_model_prices p
                where p.effective_from = public.ai_price_row(p.model)));
end $$;

comment on function public.workspace_ai_route(text, bigint, uuid) is
  'How a claimed request or leased job is answered (263): the owner, their mode, the plan''s model tiers, '
  'the app-key allowance left this month (null = no cap or not app_key), for byok the sealed key (logged as a '
  'use), and a refusal code when the runner must not run it. workspace_runner only.';

-- =============================================================================================
-- 3. workspace_ai_usage_put
-- =============================================================================================
create or replace function public.workspace_ai_usage_put(
    p_runner text, p_request_id bigint, p_conversation_id uuid, p_event jsonb)
  returns bigint
  language plpgsql security definer set search_path = '' as $$
declare
  v_owner     uuid;
  v_conv      uuid := p_conversation_id;
  v_mode      text := p_event ->> 'billing_mode';
  v_provider  text := p_event ->> 'provider';
  v_model     text := p_event ->> 'model';
  v_kind      text := p_event ->> 'turn_kind';
  v_in        bigint;
  v_out       bigint;
  v_cw        bigint;
  v_cr        bigint;
  v_reported  numeric;
  v_from      date;
  v_cost      bigint;
  v_id        bigint;
begin
  -- Contract v3, 4b: act for the named row's owner first; row security scopes everything after this.
  if p_request_id is not null then
    perform private.act_for_workspace_request(p_request_id);
  else
    perform private.act_for_conversation(p_conversation_id);
  end if;
  v_owner := public.workspace_ai_claim_owner(p_runner, p_request_id, p_conversation_id);
  if v_owner is distinct from (select private.acting_owner()) then
    raise exception 'workspace_ai: the claimed row''s owner is not the acting owner' using errcode = '42501';
  end if;
  if jsonb_typeof(p_event) is distinct from 'object' then
    raise exception 'workspace_ai_usage_put: the event is not an object' using errcode = '22023';
  end if;
  begin
    v_in  := coalesce((p_event ->> 'input_tokens')::bigint, 0);
    v_out := coalesce((p_event ->> 'output_tokens')::bigint, 0);
    v_cw  := coalesce((p_event ->> 'cache_write_tokens')::bigint, 0);
    v_cr  := coalesce((p_event ->> 'cache_read_tokens')::bigint, 0);
    v_reported := (p_event ->> 'reported_cost_usd')::numeric;
  exception when others then
    raise exception 'workspace_ai_usage_put: a token count or cost is not a number' using errcode = '22023';
  end;
  if least(v_in, v_out, v_cw, v_cr) < 0 or coalesce(v_reported, 0) < 0 then
    raise exception 'workspace_ai_usage_put: a negative count or cost' using errcode = '22023';
  end if;
  -- Who paid must match how it ran: the CLI is the operator's subscription; the API is a key.
  if v_provider = 'claude-cli' then
    if v_mode is distinct from 'subscription_cli'
       or not exists (select 1 from public.ai_operator_cli_owners o where o.owner_id = v_owner) then
      raise exception 'workspace_ai_usage_put: a claude-cli call is subscription_cli, for the operator only'
        using errcode = '22023';
    end if;
  elsif v_provider = 'frontier-api' then
    if v_mode is null or v_mode not in ('byok', 'app_key') then
      raise exception 'workspace_ai_usage_put: an API call is byok or app_key' using errcode = '22023';
    end if;
  else
    raise exception 'workspace_ai_usage_put: provider must be claude-cli or frontier-api' using errcode = '22023';
  end if;

  if v_provider = 'frontier-api' then
    v_from := public.ai_price_row(v_model);
    if v_from is null then
      raise exception 'workspace_ai_usage_put: no list price for model %', coalesce(v_model, 'null') using errcode = '22023';
    end if;
    v_cost := public.ai_price_micros(v_model, v_from, v_in, v_out, v_cw, v_cr);
  else
    v_cost := ceil(coalesce(v_reported, 0) * 1000000)::bigint;
  end if;

  if p_request_id is not null then
    select r.conversation_id into v_conv from public.workspace_requests r where r.id = p_request_id;
  end if;

  insert into public.ai_usage_events
    (owner_id, billing_mode, provider, model, turn_kind, request_id, conversation_id, input_tokens,
     output_tokens, cache_write_tokens, cache_read_tokens, cost_usd_micros, cost_source, price_model,
     price_from, runner)
  values
    (v_owner, v_mode, v_provider, v_model, v_kind, p_request_id, v_conv, v_in, v_out, v_cw, v_cr, v_cost,
     case when v_provider = 'frontier-api' then 'list_price' else 'provider_reported' end,
     case when v_provider = 'frontier-api' then v_model end, v_from, p_runner)
  returning id into v_id;
  return v_id;
end $$;

comment on function public.workspace_ai_usage_put(text, bigint, uuid, jsonb) is
  'Records one model call of a claimed request or leased job (263) for the owner of that row: billing_mode, '
  'provider, model, turn_kind, the four token counts, and for the CLI its reported cost. An API call is '
  'costed here at the list price in force (ai_model_prices); an unknown model is refused. Returns the row id. '
  'workspace_runner only.';

-- =============================================================================================
-- 4. workspace_ai_key_rejected
-- =============================================================================================
create or replace function public.workspace_ai_key_rejected(
    p_runner text, p_request_id bigint, p_conversation_id uuid, p_secret_id uuid)
  returns boolean
  language plpgsql security definer set search_path = '' as $$
declare
  v_owner uuid;
  v_n     integer;
begin
  -- Contract v3, 4b: act for the named row's owner first; row security scopes everything after this.
  if p_request_id is not null then
    perform private.act_for_workspace_request(p_request_id);
  else
    perform private.act_for_conversation(p_conversation_id);
  end if;
  v_owner := public.workspace_ai_claim_owner(p_runner, p_request_id, p_conversation_id);
  if v_owner is distinct from (select private.acting_owner()) then
    raise exception 'workspace_ai: the claimed row''s owner is not the acting owner' using errcode = '42501';
  end if;
  update public.user_secrets s
     set status = 'invalid', updated_at = now()
   where s.id = p_secret_id and s.owner_id = v_owner and s.kind = 'anthropic_api_key' and s.status <> 'revoked';
  get diagnostics v_n = row_count;
  return v_n > 0;
end $$;

comment on function public.workspace_ai_key_rejected(text, bigint, uuid, uuid) is
  'Anthropic refused the owner''s own key (401) on a claimed request or leased job (263): that key is marked '
  'invalid, only if it is the owner''s. workspace_runner only.';

-- =============================================================================================
-- 5. Grants and guard
-- =============================================================================================
revoke all on function
  public.workspace_ai_claim_owner(text, bigint, uuid),
  public.workspace_ai_route(text, bigint, uuid),
  public.workspace_ai_usage_put(text, bigint, uuid, jsonb),
  public.workspace_ai_key_rejected(text, bigint, uuid, uuid)
from public, anon, authenticated, service_role;
grant execute on function
  public.workspace_ai_route(text, bigint, uuid),
  public.workspace_ai_usage_put(text, bigint, uuid, jsonb),
  public.workspace_ai_key_rejected(text, bigint, uuid, uuid)
to workspace_runner;

-- The three run as tenant_job (contract v3, 4b). It calls the claim check; the claim check stays postgres's.
-- A new owner needs CREATE on the schema for the moment of the change (Phase 28's 247 and 248 do the same).
grant execute on function public.workspace_ai_claim_owner(text, bigint, uuid) to tenant_job;
grant create on schema public to tenant_job;
alter function public.workspace_ai_route(text, bigint, uuid) owner to tenant_job;
alter function public.workspace_ai_usage_put(text, bigint, uuid, jsonb) owner to tenant_job;
alter function public.workspace_ai_key_rejected(text, bigint, uuid, uuid) owner to tenant_job;
revoke create on schema public from tenant_job;

do $$
declare
  v_bad text;
begin
  -- workspace_runner still holds no table, view or sequence grant.
  select string_agg(c.relname, ', ' order by c.relname) into v_bad
    from pg_class c
   where c.relnamespace = 'public'::regnamespace
     and c.relkind in ('r', 'v', 'm', 'S', 'p')
     and (has_table_privilege('workspace_runner', c.oid, 'select, insert, update, delete, truncate, references, trigger')
          or has_any_column_privilege('workspace_runner', c.oid, 'select, insert, update, references'));
  if v_bad is not null then
    raise exception 'FAIL 263: workspace_runner holds a grant on %', v_bad;
  end if;
  if has_function_privilege('workspace_runner', 'public.workspace_ai_claim_owner(text, bigint, uuid)', 'execute')
     or has_function_privilege('authenticated', 'public.workspace_ai_route(text, bigint, uuid)', 'execute')
     or has_function_privilege('service_role', 'public.workspace_ai_route(text, bigint, uuid)', 'execute') then
    raise exception 'FAIL 263: a runner function is executable by the wrong role';
  end if;
  -- The three run under row security: owned by tenant_job, which cannot bypass it.
  if exists (select 1 from pg_proc p join pg_roles r on r.oid = p.proowner
              where p.oid in ('public.workspace_ai_route(text, bigint, uuid)'::regprocedure,
                              'public.workspace_ai_usage_put(text, bigint, uuid, jsonb)'::regprocedure,
                              'public.workspace_ai_key_rejected(text, bigint, uuid, uuid)'::regprocedure)
                and (r.rolname <> 'tenant_job' or r.rolbypassrls or r.rolsuper)) then
    raise exception 'FAIL 263: a runner AI function is not owned by tenant_job, or tenant_job bypasses row security';
  end if;
  if has_schema_privilege('tenant_job', 'public', 'create') then
    raise exception 'FAIL 263: tenant_job kept CREATE on schema public';
  end if;
end $$;
