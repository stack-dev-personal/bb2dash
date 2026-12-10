// bb2dash :: scripts/billing-local-e2e.mjs — Phase 31 (brief 127), end to end against a LOCAL database.
//
// Drives the real `billing` handler and the real webhook handler (supabase/functions/_shared/billing)
// against the real reducer and entitlements (migrations 270-272), with the fake provider and a
// self-signed Stripe-shaped webhook. Everything runs in ONE transaction that is rolled back.
//
//   BILLING_LOCAL_DB_URL=postgres://postgres@localhost:54329/p31 node scripts/billing-local-e2e.mjs
//
// The URL must point at a local or branch database holding 270-272 and Supabase's roles (Phase 28's
// scripts/tenancy-localdb.sh, or the scratch Postgres in brief 127's verification section). It refuses
// any host that is not localhost: this script inserts into auth.users.

import assert from "node:assert/strict";
import pg from "pg";

import { createFakeProvider } from "../supabase/functions/_shared/billing/fake.ts";
import { handleBillingRequest } from "../supabase/functions/_shared/billing/handler.ts";
import { signForTest } from "../supabase/functions/_shared/billing/signature.ts";
import { handleStripeWebhook } from "../supabase/functions/_shared/billing/webhook.ts";

const url = process.env.BILLING_LOCAL_DB_URL;
if (!url) {
  console.error("billing-local-e2e: set BILLING_LOCAL_DB_URL");
  process.exit(2);
}
const host = new URL(url).hostname;
if (!["localhost", "127.0.0.1", "::1", ""].includes(host)) {
  console.error("billing-local-e2e: refusing a non-local database");
  process.exit(2);
}

const A = "0a0a0a0a-0000-4000-8000-00000000000a";
const B = "0b0b0b0b-0000-4000-8000-00000000000b";
const WHSEC = "whsec_local_e2e";
let clock = 1_765_400_000;
const nowSec = () => clock;

const client = new pg.Client({ connectionString: url });
await client.connect();

async function q(sql, params = []) {
  return (await client.query(sql, params)).rows;
}

const store = {
  async getPlan(id) {
    return (await q("select id, name, price_cents, price_lookup_key, is_public, active from public.billing_plans where id = $1", [id]))[0] ?? null;
  },
  async getCustomer(owner) {
    return (await q("select provider, provider_customer_id from public.billing_customers where owner_id = $1", [owner]))[0] ?? null;
  },
  async recordCustomer(owner, provider, id) {
    await q("select public.billing_record_customer($1, $2, $3)", [owner, provider, id]);
  },
  async recordCheckoutSession(r) {
    await q("select public.billing_record_checkout_session($1, $2, $3, $4, $5, $6)", [r.ownerId, r.provider, r.sessionId, r.planId, r.url, r.expiresAt]);
  },
  async getCheckoutSession(id, owner) {
    const rows = await q(
      "select provider_session_id, owner_id, provider, plan_id, status, expires_at::text from public.billing_checkout_sessions where provider_session_id = $1 and owner_id = $2",
      [id, owner],
    );
    return rows[0] ? { ...rows[0], expires_at: new Date(rows[0].expires_at).toISOString() } : null;
  },
  async getLiveSubscription(owner) {
    const rows = await q(
      `select provider, provider_subscription_id, provider_customer_id, plan_id, status,
              current_period_start, current_period_end, cancel_at_period_end
         from public.billing_subscriptions
        where owner_id = $1 and status in ('active', 'trialing', 'past_due')
        order by current_period_end desc nulls last limit 1`,
      [owner],
    );
    const r = rows[0];
    return r ? { ...r, current_period_start: r.current_period_start?.toISOString() ?? null, current_period_end: r.current_period_end?.toISOString() ?? null } : null;
  },
  async countInvoices(owner) {
    return Number((await q("select count(*) from public.billing_invoices where owner_id = $1", [owner]))[0].count);
  },
  async applyEvent(provider, event) {
    return (await q("select public.billing_apply_event($1, $2::jsonb) as r", [provider, JSON.stringify(event)]))[0].r;
  },
};

const ctxFor = (id) => ({
  user: { id },
  provider: createFakeProvider({ webBase: "http://localhost:3000" }),
  store,
  webBase: "http://localhost:3000",
  nowSec,
});

async function entitlements(id) {
  return (await q("select * from public.billing_entitlements($1)", [id]))[0];
}

let steps = 0;
function step(name) {
  steps++;
  console.log(`ok ${steps} - ${name}`);
}

try {
  await q("begin");
  // Phase 28's sign-up gate (240), when present: bridge off in this transaction, @syr.edu, a test invite.
  const gated = (await q("select to_regclass('public.tenancy_settings') is not null as g"))[0].g;
  if (gated) {
    await q('update public.tenancy_settings set single_tenant_bridge = false where id');
    await q("insert into public.invite_codes (code, max_uses, note) values ('PHASE31ETOE', 2, 'billing-local-e2e')");
    await q(
      "insert into auth.users (id, email, raw_user_meta_data) values ($1, 'p31.e2e.a@syr.edu', '{\"invite_code\":\"PHASE31ETOE\"}'), ($2, 'p31.e2e.b@syr.edu', '{\"invite_code\":\"PHASE31ETOE\"}')",
      [A, B],
    );
  } else {
    await q("insert into auth.users (id, email) values ($1, 'p31.e2e.a@syr.edu'), ($2, 'p31.e2e.b@syr.edu')", [A, B]);
  }
  await q("set local role service_role");

  assert.equal((await entitlements(A)).plan_id, "free");
  step("A starts on Free");

  const co = await handleBillingRequest({ action: "checkout", plan_id: "student" }, ctxFor(A));
  assert.equal(co.status, 200, JSON.stringify(co.body));
  const session = new URL(co.body.url).searchParams.get("session");
  step("checkout opens a fake session");

  const declined = await handleBillingRequest({ action: "fake_complete", session_id: session, card_number: "4000 0000 0000 0002" }, ctxFor(A));
  assert.equal(declined.status, 402);
  assert.equal((await entitlements(A)).plan_id, "free");
  step("declined card: still Free, nothing written");

  const stolen = await handleBillingRequest({ action: "fake_complete", session_id: session, card_number: "4242424242424242" }, ctxFor(B));
  assert.equal(stolen.status, 404);
  step("B cannot pay A's session");

  const paid = await handleBillingRequest({ action: "fake_complete", session_id: session, card_number: "4242 4242 4242 4242" }, ctxFor(A));
  assert.equal(paid.status, 200, JSON.stringify(paid.body));
  assert.deepEqual(paid.body.events, ["applied", "applied", "applied"]);
  let e = await entitlements(A);
  assert.equal(e.plan_id, "student");
  assert.equal(e.status, "active");
  assert.equal(String(e.ai_monthly_cap_usd_micros), "3000000");
  assert.equal((await q("select status from public.billing_checkout_sessions where provider_session_id = $1", [session]))[0].status, "complete");
  assert.equal(await store.countInvoices(A), 1);
  step("4242 pays: Student, active, $3 cap, session complete, one invoice");

  const again = await handleBillingRequest({ action: "fake_complete", session_id: session, card_number: "4242424242424242" }, ctxFor(A));
  assert.equal(again.status, 409);
  step("the same session cannot be paid twice");

  clock += 60;
  assert.equal((await handleBillingRequest({ action: "fake_portal", op: "switch_plan", plan_id: "plus" }, ctxFor(A))).status, 200);
  assert.equal((await entitlements(A)).plan_id, "plus");
  step("switch to Plus");

  clock += 60;
  await handleBillingRequest({ action: "fake_portal", op: "cancel_at_period_end" }, ctxFor(A));
  e = await entitlements(A);
  assert.equal(e.plan_id, "plus");
  assert.equal(e.cancel_at_period_end, true);
  step("cancel at period end keeps Plus until then");

  clock += 60;
  await handleBillingRequest({ action: "fake_portal", op: "resume" }, ctxFor(A));
  assert.equal((await entitlements(A)).cancel_at_period_end, false);
  step("resume");

  clock += 60;
  await handleBillingRequest({ action: "fake_portal", op: "payment_failed" }, ctxFor(A));
  e = await entitlements(A);
  assert.equal(`${e.plan_id}/${e.status}`, "plus/past_due");
  step("a failed renewal is past_due and keeps Plus");

  clock += 60;
  await handleBillingRequest({ action: "fake_portal", op: "renew" }, ctxFor(A));
  assert.equal((await entitlements(A)).status, "active");
  assert.equal(await store.countInvoices(A), 3);
  step("the retry renews: active again, three invoices");

  // A Stripe-shaped, signed webhook for A's subscription arrives (as from `stripe trigger`).
  const sub = await store.getLiveSubscription(A);
  clock += 60;
  const evt = {
    id: "evt_local_e2e_1",
    type: "customer.subscription.deleted",
    created: clock,
    livemode: false,
    data: {
      object: {
        id: sub.provider_subscription_id,
        customer: sub.provider_customer_id,
        status: "canceled",
        canceled_at: clock,
        ended_at: clock,
        metadata: { owner_id: A },
        items: { data: [{ price: { lookup_key: "bb2dash_plus_monthly" }, current_period_start: clock - 100, current_period_end: clock }] },
      },
    },
  };
  const raw = JSON.stringify(evt);
  const deps = { secret: WHSEC, nowSec, apply: (n) => store.applyEvent("fake", n) };
  const bad = await handleStripeWebhook(raw, await signForTest(raw, "whsec_wrong", clock), deps);
  assert.equal(bad.status, 400);
  assert.equal((await entitlements(A)).plan_id, "plus");
  const good = await handleStripeWebhook(raw, await signForTest(raw, WHSEC, clock), deps);
  assert.equal(good.status, 200);
  assert.equal(good.body.outcome, "applied");
  assert.equal((await entitlements(A)).plan_id, "free");
  const dup = await handleStripeWebhook(raw, await signForTest(raw, WHSEC, clock), deps);
  assert.equal(dup.body.outcome, "duplicate");
  step("signed webhook cancels: a forged one is refused, the real one drops A to Free, a redelivery is a duplicate");

  assert.equal((await entitlements(B)).plan_id, "free");
  const bRows = await q(
    "select (select count(*) from public.billing_subscriptions where owner_id = $1) + (select count(*) from public.billing_invoices where owner_id = $1) as n",
    [B],
  );
  assert.equal(Number(bRows[0].n), 0);
  step("B was never touched");

  console.log(`billing-local-e2e: ${steps} steps passed`);
} finally {
  await client.query("rollback").catch(() => {});
  await client.end();
}
