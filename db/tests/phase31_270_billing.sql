-- bb2dash :: db/tests/phase31_270_billing.sql
-- Phase 31 (brief 127): migrations 270-272. Two users, A and B, made inside the transaction.
--
-- WHERE IT RUNS. It inserts into auth.users, which the prod runner role (db_test_runner) cannot do, so it
-- runs as `postgres` on a local or branch database that holds 270-272: Phase 28's local container
-- (scripts/tenancy-localdb/up.sh with EXTRA="db/migrations/27*.sql"), or the scratch Postgres the brief's verification section describes.
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f db/tests/phase31_270_billing.sql
-- Ends with rollback; nothing survives.
--
-- PROVES
--   T1  a signed-in user reads the three public plans, not the comped one; anon reads nothing
--   T2  no subscription: Free, source default, status none
--   T3  asking for another user's entitlements raises 42501; anon cannot call the function
--   T4  no user role can execute the write functions or write a billing table
--   T5  checkout, subscription and invoice events apply; the plan follows the subscription
--   T6  a redelivered event is a duplicate and writes nothing
--   T7  an older event is stale and changes nothing
--   T8  past_due keeps the plan; canceled drops to Free
--   T9  an event naming another owner than the recorded customer is refused (error), nothing written
--   T10 an unknown price lookup key is an error
--   T11 B sees none of A's billing rows
--   T12 a grant wins over a subscription and its plan is readable only to its holder
--   T13 a plan retired from sale stays readable to its subscriber, and entitlements still return one row
--   T14 an unknown customer with a real owner in the event binds the customer once

begin;

-- Two accounts. On a database with Phase 28's 240 the sign-up gate applies: the single-tenant bridge is
-- turned off inside this transaction, the emails are @syr.edu, and each account redeems a test invite.
do $$
begin
  if to_regclass('public.tenancy_settings') is not null then
    update public.tenancy_settings set single_tenant_bridge = false where id;
    insert into public.invite_codes (code, max_uses, note) values ('PHASE31TEST', 2, 'db/tests/phase31_270_billing.sql');
    execute $i$insert into auth.users (id, email, raw_user_meta_data) values
      ('00000000-0000-4000-8000-00000000000a', 'p31.a@syr.edu', '{"invite_code":"PHASE31TEST"}'),
      ('00000000-0000-4000-8000-00000000000b', 'p31.b@syr.edu', '{"invite_code":"PHASE31TEST"}')$i$;
  else
    insert into auth.users (id, email) values
      ('00000000-0000-4000-8000-00000000000a', 'p31.a@syr.edu'),
      ('00000000-0000-4000-8000-00000000000b', 'p31.b@syr.edu');
  end if;
end $$;

-- ---------------------------------------------------------------- T1, T2 as A
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000a","role":"authenticated"}';

do $$
begin
  if (select array_agg(id order by sort_order) from public.billing_plans) <> array['free', 'student', 'plus'] then
    raise exception 'T1: A should read exactly free, student, plus';
  end if;
  if (select plan_id || '/' || source || '/' || status from public.billing_entitlements()) <> 'free/default/none' then
    raise exception 'T2: no subscription should be Free/default/none';
  end if;
  if (select max_courses from public.billing_entitlements()) <> 6
     or (select ai_modes from public.billing_entitlements()) <> array['byok'] then
    raise exception 'T2: Free grants byok only and 6 courses';
  end if;
end $$;

-- T3
do $$
begin
  perform * from public.billing_entitlements('00000000-0000-4000-8000-00000000000b');
  raise exception 'T3: asking for B should have raised';
exception when insufficient_privilege then null;
end $$;

-- T4
do $$
begin
  perform public.billing_apply_event('fake', '{}'::jsonb);
  raise exception 'T4: authenticated executed billing_apply_event';
exception when insufficient_privilege then null;
end $$;
do $$
begin
  insert into public.billing_grants (owner_id, plan_id, reason)
  values ('00000000-0000-4000-8000-00000000000a', 'owner', 'self-grant');
  raise exception 'T4: authenticated inserted a grant';
exception when insufficient_privilege then null;
end $$;
do $$
begin
  update public.billing_subscriptions set plan_id = 'plus';
  raise exception 'T4: authenticated updated subscriptions';
exception when insufficient_privilege then null;
end $$;

reset role;
set local role anon;
do $$
begin
  perform 1 from public.billing_plans;
  raise exception 'T1: anon read billing_plans';
exception when insufficient_privilege then null;
end $$;
do $$
begin
  perform * from public.billing_entitlements('00000000-0000-4000-8000-00000000000a');
  raise exception 'T3: anon called billing_entitlements';
exception when insufficient_privilege then null;
end $$;

-- ---------------------------------------------------------------- T5 to T10, T14 as service_role
reset role;
set local role service_role;
set local request.jwt.claims = '{"role":"service_role"}';

select public.billing_record_customer('00000000-0000-4000-8000-00000000000a', 'fake', 'cus_fake_a');
select public.billing_record_customer('00000000-0000-4000-8000-00000000000a', 'fake', 'cus_fake_a'); -- idempotent
select public.billing_record_checkout_session('00000000-0000-4000-8000-00000000000a', 'fake', 'cs_fake_a1',
  'student', 'http://localhost:3000/billing/fake-checkout?session=cs_fake_a1', null);

do $$
declare r jsonb;
begin
  -- a second customer for A is refused
  begin
    perform public.billing_record_customer('00000000-0000-4000-8000-00000000000a', 'fake', 'cus_fake_other');
    raise exception 'T5: second customer for A accepted';
  exception when unique_violation then null;
  end;
  -- the free plan cannot be checked out
  begin
    perform public.billing_record_checkout_session('00000000-0000-4000-8000-00000000000a', 'fake', 'cs_fake_x',
      'free', 'http://x', null);
    raise exception 'T5: checkout for free accepted';
  exception when invalid_parameter_value then null;
  end;

  r := public.billing_apply_event('fake', jsonb_build_object(
    'id', 'evt_fake_1', 'type', 'checkout.session.completed', 'kind', 'checkout_completed', 'created', 1765400000,
    'customer_id', 'cus_fake_a', 'owner_id', '00000000-0000-4000-8000-00000000000a',
    'checkout', jsonb_build_object('session_id', 'cs_fake_a1', 'subscription_id', 'sub_fake_a1')));
  if r ->> 'outcome' <> 'applied' then raise exception 'T5: checkout %', r; end if;
  if (select status from public.billing_checkout_sessions where provider_session_id = 'cs_fake_a1') <> 'complete' then
    raise exception 'T5: checkout session not complete';
  end if;

  r := public.billing_apply_event('fake', jsonb_build_object(
    'id', 'evt_fake_2', 'type', 'customer.subscription.created', 'kind', 'subscription', 'created', 1765400001,
    'customer_id', 'cus_fake_a',
    'subscription', jsonb_build_object('id', 'sub_fake_a1', 'status', 'active',
      'price_lookup_key', 'bb2dash_student_monthly', 'current_period_start', 1765400001,
      'current_period_end', 1768078401, 'cancel_at_period_end', false)));
  if r ->> 'outcome' <> 'applied' then raise exception 'T5: subscription %', r; end if;

  r := public.billing_apply_event('fake', jsonb_build_object(
    'id', 'evt_fake_3', 'type', 'invoice.paid', 'kind', 'invoice', 'created', 1765400002,
    'customer_id', 'cus_fake_a',
    'invoice', jsonb_build_object('id', 'in_fake_a1', 'subscription_id', 'sub_fake_a1', 'number', 'FAKE-0001',
      'status', 'paid', 'amount_due', 600, 'amount_paid', 600, 'currency', 'usd',
      'period_start', 1765400001, 'period_end', 1768078401, 'created', 1765400002)));
  if r ->> 'outcome' <> 'applied' then raise exception 'T5: invoice %', r; end if;

  if (select plan_id from public.billing_entitlements('00000000-0000-4000-8000-00000000000a')) <> 'student' then
    raise exception 'T5: A should be on student';
  end if;

  -- T6
  r := public.billing_apply_event('fake', jsonb_build_object(
    'id', 'evt_fake_2', 'type', 'customer.subscription.created', 'kind', 'subscription', 'created', 1765400001,
    'customer_id', 'cus_fake_a',
    'subscription', jsonb_build_object('id', 'sub_fake_a1', 'status', 'canceled',
      'price_lookup_key', 'bb2dash_student_monthly')));
  if r ->> 'outcome' <> 'duplicate' then raise exception 'T6: %', r; end if;
  if (select status from public.billing_subscriptions where provider_subscription_id = 'sub_fake_a1') <> 'active' then
    raise exception 'T6: duplicate changed the row';
  end if;

  -- T7: an event older than the row
  r := public.billing_apply_event('fake', jsonb_build_object(
    'id', 'evt_fake_old', 'type', 'customer.subscription.updated', 'kind', 'subscription', 'created', 1765399000,
    'customer_id', 'cus_fake_a',
    'subscription', jsonb_build_object('id', 'sub_fake_a1', 'status', 'incomplete',
      'price_lookup_key', 'bb2dash_student_monthly')));
  if r ->> 'outcome' <> 'stale' then raise exception 'T7: %', r; end if;
  if (select status from public.billing_subscriptions where provider_subscription_id = 'sub_fake_a1') <> 'active' then
    raise exception 'T7: stale event changed the row';
  end if;

  -- T8: past_due keeps the plan, then canceled drops it
  r := public.billing_apply_event('fake', jsonb_build_object(
    'id', 'evt_fake_4', 'type', 'customer.subscription.updated', 'kind', 'subscription', 'created', 1765500000,
    'customer_id', 'cus_fake_a',
    'subscription', jsonb_build_object('id', 'sub_fake_a1', 'status', 'past_due',
      'price_lookup_key', 'bb2dash_student_monthly', 'current_period_end', 1768078401)));
  if (select plan_id || '/' || status from public.billing_entitlements('00000000-0000-4000-8000-00000000000a'))
     <> 'student/past_due' then
    raise exception 'T8: past_due should keep student';
  end if;
  r := public.billing_apply_event('fake', jsonb_build_object(
    'id', 'evt_fake_5', 'type', 'customer.subscription.deleted', 'kind', 'subscription', 'created', 1765500001,
    'customer_id', 'cus_fake_a',
    'subscription', jsonb_build_object('id', 'sub_fake_a1', 'status', 'canceled',
      'price_lookup_key', 'bb2dash_student_monthly', 'canceled_at', 1765500001, 'ended_at', 1765500001)));
  if (select plan_id from public.billing_entitlements('00000000-0000-4000-8000-00000000000a')) <> 'free' then
    raise exception 'T8: canceled should drop to free';
  end if;

  -- T9: the event claims B for A's customer
  r := public.billing_apply_event('fake', jsonb_build_object(
    'id', 'evt_fake_6', 'type', 'customer.subscription.created', 'kind', 'subscription', 'created', 1765600000,
    'customer_id', 'cus_fake_a', 'owner_id', '00000000-0000-4000-8000-00000000000b',
    'subscription', jsonb_build_object('id', 'sub_fake_hijack', 'status', 'active',
      'price_lookup_key', 'bb2dash_plus_monthly')));
  if r ->> 'outcome' <> 'error' then raise exception 'T9: %', r; end if;
  if exists (select 1 from public.billing_subscriptions where provider_subscription_id = 'sub_fake_hijack') then
    raise exception 'T9: mismatched event wrote a subscription';
  end if;

  -- T10
  r := public.billing_apply_event('fake', jsonb_build_object(
    'id', 'evt_fake_7', 'type', 'customer.subscription.created', 'kind', 'subscription', 'created', 1765600001,
    'customer_id', 'cus_fake_a',
    'subscription', jsonb_build_object('id', 'sub_fake_a2', 'status', 'active', 'price_lookup_key', 'nope_monthly')));
  if r ->> 'outcome' <> 'error' then raise exception 'T10: %', r; end if;

  -- T14: B's customer arrives first through an event that names B
  r := public.billing_apply_event('stripe', jsonb_build_object(
    'id', 'evt_bbb_1', 'type', 'customer.subscription.created', 'kind', 'subscription', 'created', 1765600002,
    'customer_id', 'cus_bbb', 'owner_id', '00000000-0000-4000-8000-00000000000b',
    'subscription', jsonb_build_object('id', 'sub_bbb1', 'status', 'active', 'price_lookup_key', 'bb2dash_plus_monthly',
      'current_period_end', 1768078401)));
  if r ->> 'outcome' <> 'applied' then raise exception 'T14: %', r; end if;
  if (select owner_id from public.billing_customers where provider_customer_id = 'cus_bbb')
     <> '00000000-0000-4000-8000-00000000000b' then
    raise exception 'T14: customer not bound';
  end if;
  -- an event for an owner that is not a user
  r := public.billing_apply_event('stripe', jsonb_build_object(
    'id', 'evt_ghost', 'type', 'customer.subscription.created', 'kind', 'subscription', 'created', 1765600003,
    'customer_id', 'cus_ghost', 'owner_id', '00000000-0000-4000-8000-0000000000ff',
    'subscription', jsonb_build_object('id', 'sub_ghost', 'status', 'active', 'price_lookup_key', 'bb2dash_plus_monthly')));
  if r ->> 'outcome' <> 'error' then raise exception 'T14: ghost owner %', r; end if;

  if (select count(*) from public.billing_events where provider_event_id = any(array['evt_fake_1','evt_fake_2','evt_fake_3','evt_fake_4','evt_fake_5','evt_fake_6','evt_fake_7','evt_fake_old','evt_bbb_1','evt_ghost'])) <> 10 then
    raise exception 'T6: expected 10 recorded events, got %', (select count(*) from public.billing_events where provider_event_id = any(array['evt_fake_1','evt_fake_2','evt_fake_3','evt_fake_4','evt_fake_5','evt_fake_6','evt_fake_7','evt_fake_old','evt_bbb_1','evt_ghost']));
  end if;
end $$;

-- ---------------------------------------------------------------- T11 as B
reset role;
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000b","role":"authenticated"}';
do $$
begin
  if exists (select 1 from public.billing_customers where owner_id <> auth.uid())
     or exists (select 1 from public.billing_subscriptions where owner_id <> auth.uid())
     or exists (select 1 from public.billing_invoices where owner_id <> auth.uid())
     or exists (select 1 from public.billing_checkout_sessions where owner_id <> auth.uid()) then
    raise exception 'T11: B reads a row of A';
  end if;
  if (select plan_id from public.billing_entitlements()) <> 'plus' then
    raise exception 'T11: B should be on plus';
  end if;
  if exists (select 1 from public.billing_plans where id = 'owner') then
    raise exception 'T12: B reads the owner plan without a grant';
  end if;
end $$;

-- ---------------------------------------------------------------- T12, T13
reset role;
insert into public.billing_grants (owner_id, plan_id, reason)
values ('00000000-0000-4000-8000-00000000000b', 'owner', 'test comp');
update public.billing_plans set active = false, is_public = false where id = 'plus';

set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000b","role":"authenticated"}';
do $$
begin
  if (select plan_id || '/' || source || '/' || status from public.billing_entitlements()) <> 'owner/grant/comped' then
    raise exception 'T12: grant should win';
  end if;
  if not exists (select 1 from public.billing_plans where id = 'owner') then
    raise exception 'T12: holder cannot read the owner plan';
  end if;
  if not exists (select 1 from public.billing_plans where id = 'plus') then
    raise exception 'T13: subscriber cannot read a retired plan';
  end if;
end $$;

reset role;
delete from public.billing_grants where owner_id = '00000000-0000-4000-8000-00000000000b';
set local role authenticated;
set local request.jwt.claims = '{"sub":"00000000-0000-4000-8000-00000000000b","role":"authenticated"}';
do $$
begin
  if (select count(*) from public.billing_entitlements()) <> 1
     or (select plan_id from public.billing_entitlements()) <> 'plus' then
    raise exception 'T13: retired plan should still be in force for its subscriber';
  end if;
end $$;

-- T15 (only on a database with Phase 28's 247): a job function owned by tenant_job, acting for A, reads A's
-- entitlements, never resolves auth.uid() (tenant_job has no usage on schema auth), and sees B as Free.
reset role;
set local request.jwt.claims = '';
do $$
declare v_expect text;
begin
  if not exists (select 1 from pg_roles where rolname = 'tenant_job')
     or to_regprocedure('private.acting_owner()') is null then
    return;
  end if;
  insert into public.billing_grants (owner_id, plan_id, reason)
  values ('00000000-0000-4000-8000-00000000000a', 'student', 'T15')
  on conflict (owner_id) do nothing;
  select plan_id into v_expect from public.billing_entitlements('00000000-0000-4000-8000-00000000000a');
  if v_expect = 'free' then
    raise exception 'T15: setup, A should hold a paid plan here';
  end if;
  perform set_config('bb2dash.acting_owner', '00000000-0000-4000-8000-00000000000a', true);
  execute 'set local role tenant_job';
  -- Re-plan everything as tenant_job, as a job's fresh session would: a plan the authenticated tests
  -- cached above would otherwise hide a reference to auth that tenant_job cannot resolve.
  execute 'discard plans';
  if (select plan_id from public.billing_entitlements('00000000-0000-4000-8000-00000000000a'))
     is distinct from v_expect then
    raise exception 'T15: tenant_job acting for A does not read A''s plan (%)', v_expect;
  end if;
  if (select plan_id from public.billing_entitlements('00000000-0000-4000-8000-00000000000b')) <> 'free' then
    raise exception 'T15: tenant_job acting for A reads B''s plan';
  end if;
  execute 'reset role';
  perform set_config('bb2dash.acting_owner', '', true);
end $$;

reset role;
select 'phase31_270_billing: PASS' as result;
rollback;
