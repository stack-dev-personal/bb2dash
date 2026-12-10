-- bb2dash :: db/migrations/270_billing_plans_subscriptions.sql
-- Phase 31, the billing stub (sprint 4 intake 122, section 3; brief 127). Block 270-279.
--
-- WHY. bb2dash is becoming a product another Syracuse student could subscribe to (Stack, 2026-12-10).
-- Payments are "tabbed out, not real": Stripe in TEST MODE only (intake Q6 default (b), taken by Stack
-- the same day), or a fake provider behind the same interface when no Stripe account is set up. No
-- money can move: the Stripe adapter refuses any key that is not a test key (brief 127, "No live key").
--
-- WHAT
--   1. billing_plans            the catalogue: Free, Student, Plus (public) and Owner (comped, hidden),
--                               each with the entitlements it grants. Readable by anyone signed in.
--   2. billing_customers        one provider customer per user (Stripe's `cus_...`).
--   3. billing_subscriptions    Stripe-shaped subscriptions: provider id, plan, Stripe's status, period.
--   4. billing_invoices         Stripe-shaped invoices, for the history on /billing.
--   5. billing_checkout_sessions what checkout handed out, so the fake checkout page can read its own
--                               session and a Stripe return can be matched.
--   6. billing_events           every webhook event received, by provider event id: idempotency and the
--                               audit trail. No user can read it.
--   7. billing_grants           a comp: a plan given without a subscription (Stack's own account).
--   8. row security and privileges, then a guard over what this file states.
--
-- OWNERSHIP. Every per-user table keys on `owner_id uuid references auth.users (id)`, the column name
-- and policy form of Phase 28's tenancy contract (`owner_id = (select auth.uid())`). Billing does not
-- need app_owner(): it was per-user from its first line. app_owner() is read once, below, only to comp
-- the owner's account, and only when the function exists.
--
-- WRITES. Users never write these tables. Every write is a SECURITY DEFINER function executable only by
-- service_role (271), called by the edge functions `billing` and `billing-webhook`, which hold the
-- service key inside Supabase. So a signed-in user can read their plan and history and cannot grant
-- themselves one.
--
-- Additive: new tables only. No earlier object changes. No key, secret or DSN is in this file.

do $$
begin
  if to_regclass('public.billing_plans') is not null then
    raise exception '270: billing_plans already exists';
  end if;
end $$;

-- =============================================================================================
-- 1. billing_plans
-- =============================================================================================
create table public.billing_plans (
  id                        text primary key
                            constraint billing_plans_id_shape check (id ~ '^[a-z][a-z0-9_]{1,30}$'),
  name                      text not null constraint billing_plans_name_shape check (btrim(name) <> ''),
  tagline                   text not null default '',
  price_cents               integer not null constraint billing_plans_price_nonneg check (price_cents >= 0),
  currency                  text not null default 'usd' constraint billing_plans_currency check (currency = 'usd'),
  billing_interval          text not null default 'month'
                            constraint billing_plans_interval check (billing_interval in ('month')),
  -- The provider price is found by this key (Stripe's `lookup_key`), never by a stored price id, so the
  -- same rows work against any Stripe test account and against the fake provider. Null for a plan that
  -- is never sold (free, owner).
  price_lookup_key          text unique
                            constraint billing_plans_lookup_key_shape
                            check (price_lookup_key is null or price_lookup_key ~ '^[a-z0-9_]{3,60}$'),
  is_public                 boolean not null default true,
  sort_order                integer not null default 0,
  -- Entitlements. Read in ONE place: billing_entitlements() (272).
  ai_modes                  text[] not null
                            constraint billing_plans_ai_modes_known
                            check (ai_modes <@ array['byok', 'app_key', 'subscription_cli']::text[]
                                   and cardinality(ai_modes) >= 1),
  -- What the app pays for AI per calendar month, in millionths of a US dollar (list price). Null: no cap.
  -- 0: the app pays for nothing (app_key must then be absent).
  ai_monthly_cap_usd_micros bigint
                            constraint billing_plans_cap_nonneg check (ai_monthly_cap_usd_micros is null
                                                                        or ai_monthly_cap_usd_micros >= 0),
  -- The model tiers the app pays for. Bring-your-own-key use is never tier-limited.
  allowed_model_tiers       text[] not null
                            constraint billing_plans_tiers_known
                            check (allowed_model_tiers <@ array['haiku', 'sonnet', 'opus']::text[]),
  -- Courses in the active term(s). Null: unlimited.
  max_courses               integer constraint billing_plans_max_courses check (max_courses is null or max_courses > 0),
  features                  text[] not null default '{}',
  active                    boolean not null default true,
  created_at                timestamptz not null default now(),
  constraint billing_plans_paid_has_key check ((price_cents > 0) = (price_lookup_key is not null)),
  constraint billing_plans_app_key_has_cap
    check (not ('app_key' = any (ai_modes)) or ai_monthly_cap_usd_micros is null or ai_monthly_cap_usd_micros > 0)
);

comment on table public.billing_plans is
  'The plan catalogue (migration 270, Phase 31). Each row carries the entitlements it grants; read them '
  'through billing_entitlements() (272), never from here in feature code. price_lookup_key names the '
  'provider price (Stripe lookup_key), so no Stripe price id is stored.';
comment on column public.billing_plans.ai_monthly_cap_usd_micros is
  'What the app pays for AI per calendar month at list price, in USD millionths. Null: no cap. Counted '
  'against ai_usage_month().app_key_cost_usd_micros (Phase 30). byok usage never counts.';
comment on column public.billing_plans.allowed_model_tiers is
  'Model tiers the app pays for (app_key mode). byok is never tier-limited.';

insert into public.billing_plans
  (id, name, tagline, price_cents, price_lookup_key, is_public, sort_order,
   ai_modes, ai_monthly_cap_usd_micros, allowed_model_tiers, max_courses, features)
values
  ('free', 'Free', 'Bring your own AI key.', 0, null, true, 10,
   array['byok'], 0, array[]::text[], 6,
   array['Planner, Today and grades', 'Up to 6 courses a term', 'Workspace with your own API key']),
  ('student', 'Student', 'AI included, everyday models.', 600, 'bb2dash_student_monthly', true, 20,
   array['byok', 'app_key'], 3000000, array['haiku', 'sonnet'], null,
   array['Everything in Free', 'Unlimited courses', 'AI included up to $3 a month (Haiku, Sonnet)']),
  ('plus', 'Plus', 'More AI, and Opus for the hard questions.', 1200, 'bb2dash_plus_monthly', true, 30,
   array['byok', 'app_key'], 8000000, array['haiku', 'sonnet', 'opus'], null,
   array['Everything in Student', 'AI included up to $8 a month', 'Opus for Deep questions']),
  ('owner', 'Owner', 'The developer''s own account.', 0, null, false, 99,
   array['subscription_cli', 'byok', 'app_key'], null, array['haiku', 'sonnet', 'opus'], null,
   array['Everything, uncapped']);

-- =============================================================================================
-- 2. billing_customers
-- =============================================================================================
create table public.billing_customers (
  owner_id              uuid primary key references auth.users (id) on delete cascade,
  provider              text not null constraint billing_customers_provider check (provider in ('stripe', 'fake')),
  provider_customer_id  text not null constraint billing_customers_cus_shape check (provider_customer_id ~ '^cus_[A-Za-z0-9_]{3,250}$'),
  created_at            timestamptz not null default now(),
  constraint billing_customers_provider_id_unique unique (provider, provider_customer_id)
);
comment on table public.billing_customers is
  'One provider customer per user (migration 270). Written only by billing_record_customer() (271).';

-- =============================================================================================
-- 3. billing_subscriptions
-- =============================================================================================
create table public.billing_subscriptions (
  id                        bigint generated always as identity primary key,
  owner_id                  uuid not null references auth.users (id) on delete cascade,
  provider                  text not null constraint billing_subscriptions_provider check (provider in ('stripe', 'fake')),
  provider_subscription_id  text not null constraint billing_subscriptions_sub_shape check (provider_subscription_id ~ '^sub_[A-Za-z0-9_]{3,250}$'),
  provider_customer_id      text not null,
  plan_id                   text not null references public.billing_plans (id),
  -- Stripe's own status set, kept verbatim so a real adapter needs no mapping.
  status                    text not null
                            constraint billing_subscriptions_status_known
                            check (status in ('incomplete', 'incomplete_expired', 'trialing', 'active',
                                              'past_due', 'canceled', 'unpaid', 'paused')),
  current_period_start      timestamptz,
  current_period_end        timestamptz,
  cancel_at_period_end      boolean not null default false,
  canceled_at               timestamptz,
  ended_at                  timestamptz,
  trial_end                 timestamptz,
  -- The `created` time of the newest provider event applied to this row. An older event never
  -- overwrites a newer one (Stripe does not guarantee delivery order).
  last_event_at             timestamptz not null,
  created_at                timestamptz not null default now(),
  updated_at                timestamptz not null default now(),
  constraint billing_subscriptions_provider_id_unique unique (provider, provider_subscription_id)
);
create index billing_subscriptions_owner_idx on public.billing_subscriptions (owner_id);
comment on table public.billing_subscriptions is
  'Stripe-shaped subscriptions (migration 270). status is Stripe''s. Written only by '
  'billing_apply_event() (271). Entitlements read the best live one: active, trialing or past_due.';

-- =============================================================================================
-- 4. billing_invoices
-- =============================================================================================
create table public.billing_invoices (
  id                        bigint generated always as identity primary key,
  owner_id                  uuid not null references auth.users (id) on delete cascade,
  provider                  text not null constraint billing_invoices_provider check (provider in ('stripe', 'fake')),
  provider_invoice_id       text not null constraint billing_invoices_in_shape check (provider_invoice_id ~ '^in_[A-Za-z0-9_]{3,250}$'),
  provider_subscription_id  text,
  number                    text,
  status                    text not null
                            constraint billing_invoices_status_known
                            check (status in ('draft', 'open', 'paid', 'uncollectible', 'void')),
  amount_due_cents          integer not null constraint billing_invoices_due_nonneg check (amount_due_cents >= 0),
  amount_paid_cents         integer not null constraint billing_invoices_paid_nonneg check (amount_paid_cents >= 0),
  currency                  text not null default 'usd',
  period_start              timestamptz,
  period_end                timestamptz,
  hosted_invoice_url        text constraint billing_invoices_url_https check (hosted_invoice_url is null or hosted_invoice_url ~ '^https://'),
  invoice_created_at        timestamptz not null,
  last_event_at             timestamptz not null,
  constraint billing_invoices_provider_id_unique unique (provider, provider_invoice_id)
);
create index billing_invoices_owner_idx on public.billing_invoices (owner_id, invoice_created_at desc);
comment on table public.billing_invoices is
  'Stripe-shaped invoices (migration 270), for the history on /billing. Written only by '
  'billing_apply_event() (271). In test mode no invoice is ever a real charge.';

-- =============================================================================================
-- 5. billing_checkout_sessions
-- =============================================================================================
create table public.billing_checkout_sessions (
  provider_session_id  text primary key constraint billing_checkout_sessions_cs_shape check (provider_session_id ~ '^cs_[A-Za-z0-9_]{3,250}$'),
  owner_id             uuid not null references auth.users (id) on delete cascade,
  provider             text not null constraint billing_checkout_sessions_provider check (provider in ('stripe', 'fake')),
  plan_id              text not null references public.billing_plans (id),
  status               text not null default 'open'
                       constraint billing_checkout_sessions_status check (status in ('open', 'complete', 'expired')),
  -- Stripe's hosted page, or the app's own /billing/fake-checkout page.
  url                  text not null,
  created_at           timestamptz not null default now(),
  expires_at           timestamptz not null default now() + interval '24 hours',
  completed_at         timestamptz,
  constraint billing_checkout_sessions_completed check ((status = 'complete') = (completed_at is not null))
);
create index billing_checkout_sessions_owner_idx on public.billing_checkout_sessions (owner_id, created_at desc);
comment on table public.billing_checkout_sessions is
  'Checkout sessions the app opened (migration 270). Written only by billing_record_checkout_session() '
  'and billing_apply_event() (271).';

-- =============================================================================================
-- 6. billing_events
-- =============================================================================================
create table public.billing_events (
  id                 bigint generated always as identity primary key,
  provider           text not null constraint billing_events_provider check (provider in ('stripe', 'fake')),
  provider_event_id  text not null constraint billing_events_evt_shape check (provider_event_id ~ '^evt_[A-Za-z0-9_]{3,250}$'),
  type               text not null,
  event_created_at   timestamptz not null,
  received_at        timestamptz not null default now(),
  owner_id           uuid references auth.users (id) on delete set null,
  -- The normalized event the edge function built (brief 127, "One reducer"), not Stripe's raw payload:
  -- the raw one carries the customer's email and address, which bb2dash has no need to keep.
  normalized         jsonb not null,
  outcome            text not null
                     constraint billing_events_outcome check (outcome in ('applied', 'ignored', 'stale', 'error')),
  detail             text,
  constraint billing_events_provider_id_unique unique (provider, provider_event_id)
);
create index billing_events_owner_idx on public.billing_events (owner_id, received_at desc);
comment on table public.billing_events is
  'Every billing event received (migration 270): the unique (provider, provider_event_id) makes a '
  'redelivered webhook a no-op. No user reads it; service_role only.';

-- =============================================================================================
-- 7. billing_grants
-- =============================================================================================
create table public.billing_grants (
  owner_id    uuid primary key references auth.users (id) on delete cascade,
  plan_id     text not null references public.billing_plans (id),
  reason      text not null constraint billing_grants_reason check (btrim(reason) <> ''),
  granted_at  timestamptz not null default now(),
  expires_at  timestamptz
);
comment on table public.billing_grants is
  'A comped plan, no subscription needed (migration 270). Wins over any subscription while unexpired. '
  'Seeded for the developer''s own account; otherwise written by hand with the service role.';

-- The developer's own account is comped (brief 127, question 3 default). app_owner() is Phase 28's
-- back-fill source; when it does not exist or resolves to nobody (a fresh branch), nothing is seeded.
do $$
declare v_owner uuid;
begin
  if to_regprocedure('public.app_owner()') is not null then
    execute 'select public.app_owner()' into v_owner;
    if v_owner is not null then
      insert into public.billing_grants (owner_id, plan_id, reason)
      values (v_owner, 'owner', 'The developer''s own account (Phase 31, brief 127 Q3).')
      on conflict (owner_id) do nothing;
    end if;
  end if;
end $$;

-- =============================================================================================
-- 8. Row security and privileges
-- =============================================================================================
alter table public.billing_plans enable row level security;
alter table public.billing_customers enable row level security;
alter table public.billing_subscriptions enable row level security;
alter table public.billing_invoices enable row level security;
alter table public.billing_checkout_sessions enable row level security;
alter table public.billing_events enable row level security;
alter table public.billing_grants enable row level security;

-- Supabase grants every new public table to anon and authenticated by default; take that back and
-- give exactly what is read.
revoke all on public.billing_plans, public.billing_customers, public.billing_subscriptions,
              public.billing_invoices, public.billing_checkout_sessions, public.billing_events,
              public.billing_grants
  from anon, authenticated;

grant select on public.billing_plans to authenticated;
create policy billing_plans_read_active on public.billing_plans
  for select to authenticated using (active and is_public);
-- A plan someone holds stays readable to them: the comped one (so /billing can name it), and a plan
-- retired from sale while their subscription to it runs on (so billing_entitlements() still finds it).
create policy billing_plans_read_held on public.billing_plans
  for select to authenticated
  using (exists (select 1 from public.billing_grants g
                 where g.plan_id = billing_plans.id and g.owner_id = (select auth.uid()))
         or exists (select 1 from public.billing_subscriptions s
                    where s.plan_id = billing_plans.id and s.owner_id = (select auth.uid())));

grant select on public.billing_customers, public.billing_subscriptions, public.billing_invoices,
                public.billing_checkout_sessions, public.billing_grants
  to authenticated;

create policy billing_customers_owner_select on public.billing_customers
  for select to authenticated using (owner_id = (select auth.uid()));
create policy billing_subscriptions_owner_select on public.billing_subscriptions
  for select to authenticated using (owner_id = (select auth.uid()));
create policy billing_invoices_owner_select on public.billing_invoices
  for select to authenticated using (owner_id = (select auth.uid()));
create policy billing_checkout_sessions_owner_select on public.billing_checkout_sessions
  for select to authenticated using (owner_id = (select auth.uid()));
create policy billing_grants_owner_select on public.billing_grants
  for select to authenticated using (owner_id = (select auth.uid()));
-- billing_events: no policy for authenticated at all.

-- service_role bypasses row security; it gets the table rights the edge functions' reads use.
grant select on public.billing_plans, public.billing_customers, public.billing_subscriptions,
                public.billing_invoices, public.billing_checkout_sessions, public.billing_events,
                public.billing_grants
  to service_role;

do $$
begin
  if exists (select 1 from pg_roles where rolname = 'db_test_runner') then
    execute 'grant select on public.billing_plans, public.billing_customers, public.billing_subscriptions, '
            'public.billing_invoices, public.billing_checkout_sessions, public.billing_events, '
            'public.billing_grants to db_test_runner';
  end if;
end $$;

-- =============================================================================================
-- Guard: what this file states
-- =============================================================================================
do $$
begin
  if (select count(*) from public.billing_plans) <> 4 then
    raise exception '270: expected 4 plans';
  end if;
  if has_table_privilege('anon', 'public.billing_plans', 'select')
     or has_table_privilege('authenticated', 'public.billing_subscriptions', 'insert')
     or has_table_privilege('authenticated', 'public.billing_subscriptions', 'update')
     or has_table_privilege('authenticated', 'public.billing_grants', 'insert')
     or has_table_privilege('authenticated', 'public.billing_events', 'select') then
    raise exception '270: a privilege is wider than this file states';
  end if;
end $$;
