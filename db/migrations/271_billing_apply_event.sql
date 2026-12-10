-- bb2dash :: db/migrations/271_billing_apply_event.sql
-- Phase 31, the billing stub (brief 127). Block 270-279.
--
-- WHY. Every change to a user's billing state is a provider event: Stripe's webhook in test mode, or
-- the fake provider's synthesized copy of the same events. Both are turned into ONE normalized shape by
-- the edge functions (supabase/functions/_shared/billing/normalize.ts) and applied by ONE reducer here,
-- so the fake provider exercises the exact path a real Stripe event takes (brief 127, "One reducer").
--
-- WHAT
--   1. billing_record_customer(owner, provider, customer_id)
--        the app created a provider customer for this user (before checkout). Idempotent; refuses to
--        rebind a user to a second customer or a customer to a second user.
--   2. billing_record_checkout_session(owner, provider, session_id, plan_id, url, expires_at)
--        the app opened a checkout session for this user and plan.
--   3. billing_apply_event(provider, event jsonb) -> jsonb {outcome, detail, owner_id}
--        idempotent on the provider event id; resolves the owner from the customer the app itself
--        recorded (never from the event alone); applies checkout, subscription and invoice events;
--        an event older than the row it would change is recorded as `stale` and changes nothing.
--
-- OUTCOMES. `applied`, `ignored` (a type billing does not act on), `stale` (older than the row),
-- `error` (the event cannot be applied and retrying will not help: an unknown plan or customer, an
-- owner mismatch) and `duplicate` (already received: nothing is written, the first row stands). The
-- webhook answers 200 to all five, so Stripe stops retrying; a database failure raises, the webhook
-- answers 500, and Stripe retries (its schedule, up to three days in live mode).
--
-- WHO. service_role only: the edge functions `billing` (user JWT verified, then the service key) and
-- `billing-webhook` (Stripe signature verified, then the service key). No user, runner or anon may call
-- these. SECURITY DEFINER with an empty search_path, as every definer function in this repo.
--
-- Additive: three new functions. No table changes.

do $$
begin
  if to_regclass('public.billing_events') is null then
    raise exception '271: billing_events does not exist; apply 270 first';
  end if;
end $$;

-- =============================================================================================
-- 1. billing_record_customer
-- =============================================================================================
create or replace function public.billing_record_customer(
  p_owner uuid, p_provider text, p_customer_id text
) returns void
  language plpgsql security definer set search_path = ''
as $$
declare v_existing record;
begin
  if p_owner is null or p_provider is null or p_customer_id is null then
    raise exception 'billing_record_customer: owner, provider and customer id are required' using errcode = '22023';
  end if;

  select owner_id, provider, provider_customer_id into v_existing
    from public.billing_customers
   where owner_id = p_owner
      or (provider = p_provider and provider_customer_id = p_customer_id)
   limit 1;

  if found then
    if v_existing.owner_id = p_owner and v_existing.provider = p_provider
       and v_existing.provider_customer_id = p_customer_id then
      return;  -- already recorded
    end if;
    raise exception 'billing_record_customer: user or customer already bound to another' using errcode = '23505';
  end if;

  insert into public.billing_customers (owner_id, provider, provider_customer_id)
  values (p_owner, p_provider, p_customer_id);
end $$;

-- =============================================================================================
-- 2. billing_record_checkout_session
-- =============================================================================================
create or replace function public.billing_record_checkout_session(
  p_owner uuid, p_provider text, p_session_id text, p_plan_id text, p_url text, p_expires_at timestamptz
) returns void
  language plpgsql security definer set search_path = ''
as $$
begin
  if not exists (select 1 from public.billing_plans
                  where id = p_plan_id and active and is_public and price_lookup_key is not null) then
    raise exception 'billing_record_checkout_session: plan % is not for sale', p_plan_id using errcode = '22023';
  end if;
  insert into public.billing_checkout_sessions (provider_session_id, owner_id, provider, plan_id, url, expires_at)
  values (p_session_id, p_owner, p_provider, p_plan_id, p_url, coalesce(p_expires_at, now() + interval '24 hours'));
end $$;

-- =============================================================================================
-- 3. billing_apply_event
-- =============================================================================================
-- Epoch seconds (Stripe's timestamps) to timestamptz; JSON null stays null.
create or replace function public.billing_epoch(p jsonb) returns timestamptz
  language sql immutable set search_path = ''
as $$ select case when p is null or jsonb_typeof(p) <> 'number' then null
                  else to_timestamp((p #>> '{}')::double precision) end $$;

create or replace function public.billing_apply_event(p_provider text, p_event jsonb) returns jsonb
  language plpgsql security definer set search_path = ''
as $$
declare
  v_event_id   text := p_event ->> 'id';
  v_type       text := p_event ->> 'type';
  v_kind       text := p_event ->> 'kind';
  v_created    timestamptz := public.billing_epoch(p_event -> 'created');
  v_customer   text := p_event ->> 'customer_id';
  v_claimed    uuid := nullif(p_event ->> 'owner_id', '')::uuid;
  v_owner      uuid;
  v_row_id     bigint;
  v_outcome    text := 'applied';
  v_detail     text;
  v_sub        jsonb := p_event -> 'subscription';
  v_inv        jsonb := p_event -> 'invoice';
  v_plan       text;
  v_existing   record;
begin
  if p_provider not in ('stripe', 'fake') then
    raise exception 'billing_apply_event: unknown provider %', p_provider using errcode = '22023';
  end if;
  if v_event_id is null or v_type is null or v_kind is null or v_created is null then
    raise exception 'billing_apply_event: id, type, kind and created are required' using errcode = '22023';
  end if;

  -- Idempotency first: a redelivered event writes nothing.
  insert into public.billing_events (provider, provider_event_id, type, event_created_at, normalized, outcome)
  values (p_provider, v_event_id, v_type, v_created, p_event, 'applied')
  on conflict (provider, provider_event_id) do nothing
  returning id into v_row_id;
  if v_row_id is null then
    return jsonb_build_object('outcome', 'duplicate', 'detail', null, 'owner_id', null);
  end if;

  -- The owner. The customer the app recorded at checkout is the authority; an owner named in the event
  -- (Stripe's client_reference_id or metadata, both set by the app) must agree with it, and alone it is
  -- accepted only to bind a customer the app has not recorded yet, and only for a real user.
  if v_customer is not null then
    select owner_id into v_owner from public.billing_customers
     where provider = p_provider and provider_customer_id = v_customer;
  end if;

  if v_kind = 'ignored' then
    v_outcome := 'ignored';
  elsif v_owner is not null and v_claimed is not null and v_owner <> v_claimed then
    v_outcome := 'error';
    v_detail := 'owner in event does not match the recorded customer';
  elsif v_owner is null and v_claimed is null then
    v_outcome := 'error';
    v_detail := 'unknown customer and no owner in event';
  elsif v_owner is null then
    if not exists (select 1 from auth.users where id = v_claimed) then
      v_outcome := 'error';
      v_detail := 'owner in event is not a user';
    elsif v_customer is null then
      v_outcome := 'error';
      v_detail := 'no customer in event';
    elsif exists (select 1 from public.billing_customers where owner_id = v_claimed) then
      v_outcome := 'error';
      v_detail := 'owner already has another customer';
    else
      insert into public.billing_customers (owner_id, provider, provider_customer_id)
      values (v_claimed, p_provider, v_customer);
      v_owner := v_claimed;
    end if;
  end if;

  if v_outcome = 'applied' then
    if v_kind = 'checkout_completed' then
      update public.billing_checkout_sessions
         set status = 'complete', completed_at = v_created
       where provider_session_id = p_event #>> '{checkout,session_id}'
         and owner_id = v_owner and status = 'open';
      if not found then
        v_outcome := 'ignored';
        v_detail := 'no open checkout session of this owner';
      end if;

    elsif v_kind = 'subscription' then
      select id into v_plan from public.billing_plans where price_lookup_key = v_sub ->> 'price_lookup_key';
      if v_plan is null then
        v_outcome := 'error';
        v_detail := format('no plan for price lookup key %s', coalesce(v_sub ->> 'price_lookup_key', 'null'));
      else
        select owner_id, last_event_at into v_existing from public.billing_subscriptions
         where provider = p_provider and provider_subscription_id = v_sub ->> 'id';
        if found and v_existing.owner_id <> v_owner then
          v_outcome := 'error';
          v_detail := 'subscription belongs to another owner';
        elsif found and v_existing.last_event_at > v_created then
          v_outcome := 'stale';
        else
          insert into public.billing_subscriptions as s
            (owner_id, provider, provider_subscription_id, provider_customer_id, plan_id, status,
             current_period_start, current_period_end, cancel_at_period_end, canceled_at, ended_at,
             trial_end, last_event_at)
          values
            (v_owner, p_provider, v_sub ->> 'id', v_customer, v_plan, v_sub ->> 'status',
             public.billing_epoch(v_sub -> 'current_period_start'),
             public.billing_epoch(v_sub -> 'current_period_end'),
             coalesce((v_sub ->> 'cancel_at_period_end')::boolean, false),
             public.billing_epoch(v_sub -> 'canceled_at'),
             public.billing_epoch(v_sub -> 'ended_at'),
             public.billing_epoch(v_sub -> 'trial_end'),
             v_created)
          on conflict (provider, provider_subscription_id) do update
            set plan_id = excluded.plan_id,
                status = excluded.status,
                current_period_start = excluded.current_period_start,
                current_period_end = excluded.current_period_end,
                cancel_at_period_end = excluded.cancel_at_period_end,
                canceled_at = excluded.canceled_at,
                ended_at = excluded.ended_at,
                trial_end = excluded.trial_end,
                last_event_at = excluded.last_event_at,
                updated_at = now();
        end if;
      end if;

    elsif v_kind = 'invoice' then
      select owner_id, last_event_at into v_existing from public.billing_invoices
       where provider = p_provider and provider_invoice_id = v_inv ->> 'id';
      if found and v_existing.owner_id <> v_owner then
        v_outcome := 'error';
        v_detail := 'invoice belongs to another owner';
      elsif found and v_existing.last_event_at > v_created then
        v_outcome := 'stale';
      else
        insert into public.billing_invoices
          (owner_id, provider, provider_invoice_id, provider_subscription_id, number, status,
           amount_due_cents, amount_paid_cents, currency, period_start, period_end, hosted_invoice_url,
           invoice_created_at, last_event_at)
        values
          (v_owner, p_provider, v_inv ->> 'id', v_inv ->> 'subscription_id', v_inv ->> 'number',
           v_inv ->> 'status', (v_inv ->> 'amount_due')::integer, (v_inv ->> 'amount_paid')::integer,
           coalesce(v_inv ->> 'currency', 'usd'),
           public.billing_epoch(v_inv -> 'period_start'), public.billing_epoch(v_inv -> 'period_end'),
           v_inv ->> 'hosted_invoice_url',
           coalesce(public.billing_epoch(v_inv -> 'created'), v_created), v_created)
        on conflict (provider, provider_invoice_id) do update
          set status = excluded.status,
              number = coalesce(excluded.number, billing_invoices.number),
              amount_due_cents = excluded.amount_due_cents,
              amount_paid_cents = excluded.amount_paid_cents,
              hosted_invoice_url = coalesce(excluded.hosted_invoice_url, billing_invoices.hosted_invoice_url),
              period_start = excluded.period_start,
              period_end = excluded.period_end,
              last_event_at = excluded.last_event_at;
      end if;

    else
      v_outcome := 'error';
      v_detail := format('unknown kind %s', v_kind);
    end if;
  end if;

  update public.billing_events set outcome = v_outcome, detail = v_detail, owner_id = v_owner
   where id = v_row_id;

  return jsonb_build_object('outcome', v_outcome, 'detail', v_detail, 'owner_id', v_owner);
end $$;

comment on function public.billing_apply_event(text, jsonb) is
  'The one billing reducer (migration 271, Phase 31): applies a normalized provider event (built by '
  'supabase/functions/_shared/billing/normalize.ts from Stripe''s or the fake provider''s event). '
  'Idempotent on the event id; owner from the recorded customer; older events are stale. service_role only.';

revoke all on function public.billing_record_customer(uuid, text, text) from public, anon, authenticated;
revoke all on function public.billing_record_checkout_session(uuid, text, text, text, text, timestamptz)
  from public, anon, authenticated;
revoke all on function public.billing_apply_event(text, jsonb) from public, anon, authenticated;
revoke all on function public.billing_epoch(jsonb) from public, anon, authenticated;
grant execute on function public.billing_record_customer(uuid, text, text) to service_role;
grant execute on function public.billing_record_checkout_session(uuid, text, text, text, text, timestamptz)
  to service_role;
grant execute on function public.billing_apply_event(text, jsonb) to service_role;
grant execute on function public.billing_epoch(jsonb) to service_role;

do $$
begin
  if has_function_privilege('authenticated', 'public.billing_apply_event(text, jsonb)', 'execute')
     or has_function_privilege('anon', 'public.billing_apply_event(text, jsonb)', 'execute')
     or has_function_privilege('authenticated', 'public.billing_record_customer(uuid, text, text)', 'execute') then
    raise exception '271: a billing write function is executable by a user role';
  end if;
end $$;
