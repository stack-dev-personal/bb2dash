-- bb2dash :: db/migrations/262_ai_usage.sql
-- Phase 30 (AI providers), sprint 4. Block 260-269.
--
-- WHY. Per-user AI metering: what each model call cost at Anthropic's list price, by who paid for it (the
-- user's own key, the app's key, or the operator's subscription), so that (a) the app-key mode can stop at
-- the plan's monthly cap, (b) the usage page and Phase 31's billing page can show it, and (c) a reviewer can
-- see the app's AI expense per user. The shape was agreed with the Phase 31 thread on 2026-12-10:
-- public.ai_usage_month(p_user, p_month) returning one row in micro-dollars.
--
-- MONEY IN MICRO-DOLLARS. A rate in US$ per million tokens times a token count is exactly a cost in
-- micro-dollars (US$ x 10^-6), so cost_usd_micros = sum(tokens x rate), with no rounding until the end
-- (rounded up, a part of a micro-dollar counts as one). bigint micro-dollars hold US$ 9.2 trillion.
--
-- PRICES ARE DATA, NOT CODE. ai_model_prices is keyed by (model, effective_from); a price change is an
-- insert, and each usage row keeps the price row it was costed at, so history never re-prices. The seed is
-- Anthropic's list price as recorded on 2026-12-10 from the Claude API reference cached 2026-11-03
-- (claude-api skill, "Current Models"): verify against https://www.anthropic.com/pricing before cut-over.
-- Cache writes are the 5-minute write rate (1.25 x input); cache reads per model. Claude Haiku 5.5 has a
-- long-context rate above 100K input tokens, which the long_* columns carry.
--
-- WHAT
--   1. ai_model_prices          shared catalog, readable by every signed-in user, written only by migrations.
--   2. ai_usage_events          one row per model call; owner reads their own; written only by the runner's
--                               function (263). request_id / conversation_id are plain columns (no foreign
--                               key into workspace_*), so this file applies before or after Phase 28's
--                               conversion of those tables, and a usage record outlives a deleted conversation.
--   3. ai_price_micros(...)     the cost of one call at a price row.
--   4. ai_usage_month(uuid, date)   the agreed summary: one row for one owner and month.
--   5. privileges and a guard.

do $$
begin
  if to_regclass('public.ai_provider_settings') is null then
    raise exception '262: apply 261_ai_provider_settings first';
  end if;
  if not exists (select 1 from pg_roles where rolname = 'tenant_job')
     or to_regprocedure('private.acting_owner()') is null then
    raise exception '262: role tenant_job / private.acting_owner() missing; apply Phase 28 (247) first';
  end if;
end $$;

-- =============================================================================================
-- 1. ai_model_prices
-- =============================================================================================
create table public.ai_model_prices (
  model                          text not null constraint ai_model_prices_model_shape check (model ~ '^[a-z0-9][a-z0-9.-]{1,63}$'),
  effective_from                 date not null,
  input_usd_per_mtok             numeric(12, 6) not null check (input_usd_per_mtok >= 0),
  output_usd_per_mtok            numeric(12, 6) not null check (output_usd_per_mtok >= 0),
  cache_write_usd_per_mtok       numeric(12, 6) not null check (cache_write_usd_per_mtok >= 0),
  cache_read_usd_per_mtok        numeric(12, 6) not null check (cache_read_usd_per_mtok >= 0),
  long_context_threshold_tokens  integer check (long_context_threshold_tokens is null or long_context_threshold_tokens > 0),
  long_input_usd_per_mtok        numeric(12, 6),
  long_output_usd_per_mtok       numeric(12, 6),
  source                         text not null,
  primary key (model, effective_from),
  constraint ai_model_prices_long_all_or_none
    check ((long_context_threshold_tokens is null) = (long_input_usd_per_mtok is null)
       and (long_context_threshold_tokens is null) = (long_output_usd_per_mtok is null))
);

comment on table public.ai_model_prices is
  'Anthropic list prices per model and start date (262), US$ per million tokens. A price change is a new '
  'row; usage rows keep the row they were costed at. Shared catalog: every signed-in user reads it.';

insert into public.ai_model_prices
  (model, effective_from, input_usd_per_mtok, output_usd_per_mtok, cache_write_usd_per_mtok,
   cache_read_usd_per_mtok, long_context_threshold_tokens, long_input_usd_per_mtok, long_output_usd_per_mtok, source)
values
  ('claude-opus-5-5',   '2026-01-01', 4.00, 20.00, 5.00,  0.20, null, null, null,
   'claude-api reference cached 2026-11-03; cache write = 1.25 x input (5 min)'),
  ('claude-sonnet-5-5', '2026-01-01', 2.00, 10.00, 2.50,  0.10, null, null, null,
   'claude-api reference cached 2026-11-03; cache write = 1.25 x input (5 min)'),
  ('claude-haiku-5-5',  '2026-01-01', 0.10,  0.50, 0.125, 0.01, 100000, 0.50, 2.50,
   'claude-api reference cached 2026-11-03; cache read = 0.1 x input; cache write = 1.25 x input (5 min)');

alter table public.ai_model_prices enable row level security;
create policy ai_model_prices_read on public.ai_model_prices for select to authenticated using (true);

-- =============================================================================================
-- 2. ai_usage_events
-- =============================================================================================
create table public.ai_usage_events (
  id                   bigint generated always as identity primary key,
  owner_id             uuid not null references auth.users (id) on delete cascade,
  created_at           timestamptz not null default now(),
  billing_mode         text not null
                       constraint ai_usage_events_mode_known
                       check (billing_mode in ('byok', 'app_key', 'subscription_cli')),
  provider             text not null
                       constraint ai_usage_events_provider_known
                       check (provider in ('claude-cli', 'frontier-api')),
  model                text not null constraint ai_usage_events_model_shape check (char_length(model) between 1 and 64),
  turn_kind            text not null
                       constraint ai_usage_events_turn_kind_known
                       check (turn_kind in ('answer', 'plan', 'summary', 'rolling')),
  request_id           bigint,
  conversation_id      uuid,
  input_tokens         bigint not null default 0 check (input_tokens >= 0),
  output_tokens        bigint not null default 0 check (output_tokens >= 0),
  cache_write_tokens   bigint not null default 0 check (cache_write_tokens >= 0),
  cache_read_tokens    bigint not null default 0 check (cache_read_tokens >= 0),
  cost_usd_micros      bigint not null check (cost_usd_micros >= 0),
  -- 'list_price': costed here from the tokens. 'provider_reported': the claude CLI's own figure (the
  -- subscription path reports a cost and not always every token count).
  cost_source          text not null
                       constraint ai_usage_events_cost_source_known
                       check (cost_source in ('list_price', 'provider_reported')),
  price_model          text,
  price_from           date,
  runner               text not null check (char_length(runner) between 1 and 120),
  constraint ai_usage_events_price_ref
    foreign key (price_model, price_from) references public.ai_model_prices (model, effective_from),
  constraint ai_usage_events_list_price_has_ref
    check (cost_source <> 'list_price' or (price_model is not null and price_from is not null)),
  constraint ai_usage_events_owner_id_key unique (owner_id, id)
);

create index ai_usage_events_owner_month_idx on public.ai_usage_events (owner_id, created_at);
create index ai_usage_events_request_idx on public.ai_usage_events (request_id) where request_id is not null;

comment on table public.ai_usage_events is
  'One row per AI model call (262): who, which mode paid, which model, tokens, and the cost at list price in '
  'micro-dollars. The owner reads their own; only the Workspace runner''s function workspace_ai_usage_put '
  '(263) writes. Never holds prompt or answer text.';

alter table public.ai_usage_events enable row level security;
create policy ai_usage_events_owner_read on public.ai_usage_events
  for select to authenticated
  using (owner_id = (select auth.uid()));

-- =============================================================================================
-- 3. ai_price_micros
-- =============================================================================================
create or replace function public.ai_price_micros(
    p_model text, p_effective_from date,
    p_input bigint, p_output bigint, p_cache_write bigint, p_cache_read bigint)
  returns bigint
  language sql stable security definer set search_path = '' as $$
  select ceil(
           coalesce(p_input, 0)
             * (case when p.long_context_threshold_tokens is not null
                      and coalesce(p_input, 0) + coalesce(p_cache_write, 0) + coalesce(p_cache_read, 0)
                          > p.long_context_threshold_tokens
                     then p.long_input_usd_per_mtok else p.input_usd_per_mtok end)
         + coalesce(p_output, 0)
             * (case when p.long_context_threshold_tokens is not null
                      and coalesce(p_input, 0) + coalesce(p_cache_write, 0) + coalesce(p_cache_read, 0)
                          > p.long_context_threshold_tokens
                     then p.long_output_usd_per_mtok else p.output_usd_per_mtok end)
         + coalesce(p_cache_write, 0) * p.cache_write_usd_per_mtok
         + coalesce(p_cache_read, 0) * p.cache_read_usd_per_mtok
         )::bigint
    from public.ai_model_prices p
   where p.model = p_model and p.effective_from = p_effective_from
$$;

comment on function public.ai_price_micros(text, date, bigint, bigint, bigint, bigint) is
  'The list-price cost of one call in micro-dollars (262): tokens x US$/MTok per token kind, the long-context '
  'rate when the prompt (input + cache write + cache read) is over the model''s threshold, rounded up. Null '
  'when the price row does not exist. Internal.';

-- The price row in force for a model at a time: the latest effective_from on or before it.
create or replace function public.ai_price_row(p_model text, p_at timestamptz default now())
  returns date
  language sql stable security definer set search_path = '' as $$
  select max(p.effective_from) from public.ai_model_prices p
   where p.model = p_model and p.effective_from <= (p_at at time zone 'UTC')::date
$$;

-- =============================================================================================
-- 4. ai_usage_month: the summary Phase 31's billing page reads
-- =============================================================================================
create or replace function public.ai_usage_month(
    p_user uuid default auth.uid(),
    p_month date default date_trunc('month', now() at time zone 'UTC')::date)
  returns table (cost_usd_micros bigint, app_key_cost_usd_micros bigint, byok_cost_usd_micros bigint,
                 input_tokens bigint, output_tokens bigint, calls bigint)
  language plpgsql stable security definer set search_path = '' as $$
declare
  v_from timestamptz;
  v_role text := coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role', '');
begin
  -- Who may ask about whom. current_user is this function's owner here (SECURITY DEFINER), so the caller is
  -- read from the request: a service_role JWT may ask about anyone; a session with no JWT at all that did not
  -- come in through the API (session_user is not PostgREST's `authenticator`) is a privileged login such as
  -- postgres, the only other role granted execute; everyone else only about their own uid.
  if not (v_role = 'service_role' or (v_role = '' and session_user <> 'authenticator')) then
    if auth.uid() is null or p_user is distinct from auth.uid() then
      raise exception 'ai_usage_month: only your own usage' using errcode = '42501';
    end if;
  end if;
  v_from := (date_trunc('month', coalesce(p_month, now()::date)::timestamp)) at time zone 'UTC';
  return query
  select coalesce(sum(e.cost_usd_micros), 0)::bigint,
         coalesce(sum(e.cost_usd_micros) filter (where e.billing_mode = 'app_key'), 0)::bigint,
         coalesce(sum(e.cost_usd_micros) filter (where e.billing_mode = 'byok'), 0)::bigint,
         coalesce(sum(e.input_tokens + e.cache_write_tokens + e.cache_read_tokens), 0)::bigint,
         coalesce(sum(e.output_tokens), 0)::bigint,
         count(*)::bigint
    from public.ai_usage_events e
   where e.owner_id = p_user
     and e.created_at >= v_from
     and e.created_at < v_from + interval '1 month';
end $$;

comment on function public.ai_usage_month(uuid, date) is
  'One owner''s AI usage for one calendar month, UTC (262; the shape agreed with Phase 31): total cost, the '
  'part the app paid (app_key: the only part the plan cap counts), the part the user''s own key paid (byok), '
  'input tokens (cache included), output tokens and calls. The subscription path counts in the total only. '
  'A signed-in user may ask only about their own uid (42501 otherwise); service_role about anyone.';

-- =============================================================================================
-- 5. Privileges and guard
-- =============================================================================================
revoke all on public.ai_model_prices, public.ai_usage_events from public, anon, authenticated, service_role;
grant select on public.ai_model_prices to authenticated, service_role;
grant select on public.ai_usage_events to authenticated, service_role;

revoke all on function
  public.ai_price_micros(text, date, bigint, bigint, bigint, bigint),
  public.ai_price_row(text, timestamptz),
  public.ai_usage_month(uuid, date)
from public, anon, authenticated, service_role;
grant execute on function public.ai_usage_month(uuid, date) to authenticated, service_role;

-- Phase 28's job role (contract v3, 4b): the runner's functions (263) read prices and the acting owner's
-- month, and add usage rows for that owner only.
create policy ai_usage_events_tenant_job on public.ai_usage_events for all to tenant_job
  using (owner_id = (select private.acting_owner())) with check (owner_id = (select private.acting_owner()));
create policy ai_model_prices_tenant_job_read on public.ai_model_prices for select to tenant_job using (true);
grant select on public.ai_model_prices to tenant_job;
grant select, insert on public.ai_usage_events to tenant_job;
grant execute on function
  public.ai_price_micros(text, date, bigint, bigint, bigint, bigint),
  public.ai_price_row(text, timestamptz),
  public.ai_usage_month(uuid, date)
to tenant_job;

do $$
begin
  if has_table_privilege('authenticated', 'public.ai_usage_events', 'insert, update, delete')
     or has_table_privilege('service_role', 'public.ai_usage_events', 'insert, update, delete')
     or has_table_privilege('anon', 'public.ai_usage_events', 'select')
     or has_table_privilege('authenticated', 'public.ai_model_prices', 'insert, update, delete') then
    raise exception 'FAIL 262: a direct write on the usage tables, or anon can read usage';
  end if;
  -- The seed prices cost what the reference says: 1M input + 1M output tokens of Sonnet 5.5 = US$ 12.
  if public.ai_price_micros('claude-sonnet-5-5', '2026-01-01', 1000000, 1000000, 0, 0) <> 12000000 then
    raise exception 'FAIL 262: the Sonnet price check is wrong';
  end if;
  -- Haiku 5.5 above 100K prompt tokens bills the long rate on every token of the call.
  if public.ai_price_micros('claude-haiku-5-5', '2026-01-01', 200000, 1000, 0, 0) <> 102500 then
    raise exception 'FAIL 262: the Haiku long-context check is wrong';
  end if;
end $$;
