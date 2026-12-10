// bb2dash :: billing — unit tests (Phase 31, brief 127). No network, no database.
//
//   node --test supabase/functions/_shared/billing/billing_test.ts      (Node 22.18+, types stripped)
//
// The reducer itself (migration 271) is proven by db/tests/phase31_270_billing.sql, and the two
// together, end to end, by scripts/billing-local-e2e.mjs against a local database.

import { test } from "node:test";
import assert from "node:assert/strict";

import { createFakeProvider, fakeCardOutcome, fakeCheckoutCompletedEvents, fakePortalEvents } from "./fake.ts";
import { type BillingStore, handleBillingRequest, type PlanRow, type SubscriptionRow } from "./handler.ts";
import { HANDLED_EVENT_TYPES, normalizeStripeEvent } from "./normalize.ts";
import { parseSignatureHeader, signForTest, verifyStripeSignature } from "./signature.ts";
import { assertTestKey, createStripeProvider, formEncode, STRIPE_API_VERSION } from "./stripe.ts";
import type { ApplyResult, NormalizedEvent, StripeEvent } from "./types.ts";
import { handleStripeWebhook } from "./webhook.ts";

const OWNER = "0f8fad5b-d9cb-469f-a165-70867728950e";
const SECRET = "whsec_test_secret_value";
const NOW = 1_765_400_000;

let seq = 0;
const rid = (p: string) => `${p}_fake_t${++seq}`;

// ---------------------------------------------------------------- signature
test("signature: a correctly signed body verifies", async () => {
  const body = '{"id":"evt_1"}';
  const header = await signForTest(body, SECRET, NOW);
  assert.deepEqual(await verifyStripeSignature({ payload: body, header, secret: SECRET, nowSec: NOW + 10 }), {
    ok: true,
    timestamp: NOW,
  });
});

test("signature: a changed body, a wrong secret, an old timestamp and no header all fail", async () => {
  const body = '{"id":"evt_1"}';
  const header = await signForTest(body, SECRET, NOW);
  assert.equal((await verifyStripeSignature({ payload: body + " ", header, secret: SECRET, nowSec: NOW })).reason, "no_match");
  assert.equal((await verifyStripeSignature({ payload: body, header, secret: "whsec_other", nowSec: NOW })).reason, "no_match");
  assert.equal(
    (await verifyStripeSignature({ payload: body, header, secret: SECRET, nowSec: NOW + 301 })).reason,
    "timestamp_out_of_tolerance",
  );
  assert.equal((await verifyStripeSignature({ payload: body, header: null, secret: SECRET, nowSec: NOW })).reason, "no_header");
  assert.equal((await verifyStripeSignature({ payload: body, header: "garbage", secret: SECRET, nowSec: NOW })).reason, "malformed_header");
});

test("signature: any one of several v1 signatures may match (secret rolling)", async () => {
  const body = "{}";
  const good = (await signForTest(body, SECRET, NOW)).split("v1=")[1];
  const header = `t=${NOW},v1=${"0".repeat(64)},v1=${good},v0=abc`;
  assert.equal(parseSignatureHeader(header).v1.length, 2);
  assert.equal((await verifyStripeSignature({ payload: body, header, secret: SECRET, nowSec: NOW })).ok, true);
});

// ---------------------------------------------------------------- normalize
function evt(type: string, object: Record<string, unknown>, extra: Partial<StripeEvent> = {}): StripeEvent {
  return { id: "evt_x1", type, created: NOW, livemode: false, data: { object }, ...extra };
}

test("normalize: a basil subscription reads its period from the item", () => {
  const n = normalizeStripeEvent(
    evt("customer.subscription.updated", {
      id: "sub_1",
      customer: "cus_1",
      status: "active",
      cancel_at_period_end: true,
      metadata: { owner_id: OWNER.toUpperCase() },
      items: { data: [{ price: { lookup_key: "bb2dash_student_monthly" }, current_period_start: 1, current_period_end: 2 }] },
    }),
  );
  assert.equal(n.kind, "subscription");
  assert.equal(n.owner_id, OWNER);
  assert.deepEqual(n.subscription, {
    id: "sub_1",
    status: "active",
    price_lookup_key: "bb2dash_student_monthly",
    current_period_start: 1,
    current_period_end: 2,
    cancel_at_period_end: true,
    canceled_at: null,
    ended_at: null,
    trial_end: null,
  });
});

test("normalize: a legacy subscription reads its period from the subscription, and an expanded customer", () => {
  const n = normalizeStripeEvent(
    evt("customer.subscription.created", {
      id: "sub_2",
      customer: { id: "cus_2", email: "x@example.test" },
      status: "trialing",
      current_period_start: 10,
      current_period_end: 20,
      items: { data: [{ price: { lookup_key: "bb2dash_plus_monthly" } }] },
    }),
  );
  assert.equal(n.customer_id, "cus_2");
  assert.equal(n.subscription?.current_period_end, 20);
  assert.equal(n.owner_id, null);
});

test("normalize: invoices find their subscription in either shape; one-off invoices are ignored", () => {
  const basil = normalizeStripeEvent(
    evt("invoice.paid", {
      id: "in_1",
      customer: "cus_1",
      status: "paid",
      amount_due: 600,
      amount_paid: 600,
      parent: { subscription_details: { subscription: "sub_1", metadata: { owner_id: OWNER } } },
    }),
  );
  assert.equal(basil.kind, "invoice");
  assert.equal(basil.invoice?.subscription_id, "sub_1");
  assert.equal(basil.owner_id, OWNER);

  const legacy = normalizeStripeEvent(evt("invoice.payment_failed", { id: "in_2", customer: "cus_1", subscription: "sub_9", status: "open" }));
  assert.equal(legacy.invoice?.subscription_id, "sub_9");

  assert.equal(normalizeStripeEvent(evt("invoice.paid", { id: "in_3", customer: "cus_1", status: "paid" })).kind, "ignored");
});

test("normalize: checkout takes the owner from client_reference_id; a payment-mode checkout is ignored; junk owners are dropped", () => {
  const n = normalizeStripeEvent(
    evt("checkout.session.completed", { id: "cs_1", mode: "subscription", customer: "cus_1", client_reference_id: OWNER, subscription: "sub_1" }),
  );
  assert.equal(n.kind, "checkout_completed");
  assert.deepEqual(n.checkout, { session_id: "cs_1", subscription_id: "sub_1" });
  assert.equal(n.owner_id, OWNER);
  assert.equal(normalizeStripeEvent(evt("checkout.session.completed", { id: "cs_2", mode: "payment" })).kind, "ignored");
  assert.equal(
    normalizeStripeEvent(evt("checkout.session.completed", { id: "cs_3", mode: "subscription", client_reference_id: "'; drop table" })).owner_id,
    null,
  );
  assert.equal(normalizeStripeEvent(evt("charge.refunded", { id: "ch_1" })).kind, "ignored");
  assert.ok(HANDLED_EVENT_TYPES.includes("customer.subscription.deleted"));
});

// ---------------------------------------------------------------- stripe adapter
test("stripe: only test-mode keys are accepted, and the refusal never echoes the key", () => {
  assert.equal(assertTestKey("sk_test_abc123"), "sk_test_abc123");
  assert.equal(assertTestKey("rk_test_abc123"), "rk_test_abc123");
  for (const bad of ["sk_live_abc123", "rk_live_abc123", "pk_test_abc", "", undefined]) {
    assert.throws(() => assertTestKey(bad as string), (e: Error) => !e.message.includes("abc123"));
  }
  assert.throws(() => createStripeProvider({ secretKey: "sk_live_xyz" }));
});

test("stripe: form encoding nests like Stripe's", () => {
  assert.equal(
    decodeURIComponent(formEncode({ a: 1, line_items: [{ price: "p", quantity: 1 }], metadata: { owner_id: "o" }, skip: null })),
    "a=1&line_items[0][price]=p&line_items[0][quantity]=1&metadata[owner_id]=o",
  );
});

test("stripe: checkout looks the price up by lookup key and sends the owner three ways", async () => {
  const calls: { url: string; init?: RequestInit }[] = [];
  const fakeFetch = async (url: string, init?: RequestInit) => {
    calls.push({ url, init });
    if (url.includes("/prices")) return new Response(JSON.stringify({ data: [{ id: "price_123" }] }), { status: 200 });
    if (url.endsWith("/customers")) return new Response(JSON.stringify({ id: "cus_new" }), { status: 200 });
    return new Response(JSON.stringify({ id: "cs_test_1", url: "https://checkout.stripe.com/c/pay/cs_test_1", expires_at: NOW }), {
      status: 200,
    });
  };
  const p = createStripeProvider({ secretKey: "sk_test_k", fetch: fakeFetch });
  const c = await p.createCustomer({ ownerId: OWNER });
  assert.equal(c.customerId, "cus_new");
  const cust = calls[0];
  assert.equal((cust.init?.headers as Record<string, string>)["Idempotency-Key"], `bb2dash-customer-${OWNER}`);
  assert.equal((cust.init?.headers as Record<string, string>)["Stripe-Version"], STRIPE_API_VERSION);
  assert.ok(!String(cust.init?.body).includes("email"));

  const s = await p.createCheckoutSession({
    ownerId: OWNER,
    customerId: "cus_new",
    planId: "student",
    lookupKey: "bb2dash_student_monthly",
    successUrl: "http://localhost:3000/billing?checkout=success&session_id={CHECKOUT_SESSION_ID}",
    cancelUrl: "http://localhost:3000/billing/plans",
  });
  assert.equal(s.sessionId, "cs_test_1");
  assert.match(calls[1].url, /lookup_keys%5B%5D=bb2dash_student_monthly/);
  const body = decodeURIComponent(String(calls[2].init?.body));
  assert.match(body, /mode=subscription/);
  assert.match(body, new RegExp(`client_reference_id=${OWNER}`));
  assert.match(body, new RegExp(`subscription_data\\[metadata\\]\\[owner_id\\]=${OWNER}`));
  assert.match(body, /line_items\[0\]\[price\]=price_123/);
});

test("stripe: a missing price and a Stripe error become clear errors", async () => {
  const p = createStripeProvider({
    secretKey: "sk_test_k",
    fetch: async (url) =>
      url.includes("/prices")
        ? new Response(JSON.stringify({ data: [] }), { status: 200 })
        : new Response(JSON.stringify({ error: { message: "No such customer" } }), { status: 400 }),
  });
  await assert.rejects(
    p.createCheckoutSession({ ownerId: OWNER, customerId: "cus_1", planId: "x", lookupKey: "k_k_k", successUrl: "", cancelUrl: "" }),
    /stripe-test-setup/,
  );
  await assert.rejects(p.createPortalSession({ customerId: "cus_1", returnUrl: "x" }), /No such customer/);
});

// ---------------------------------------------------------------- fake provider
test("fake: test cards behave like Stripe's", () => {
  assert.equal(fakeCardOutcome("4242 4242 4242 4242"), "ok");
  assert.equal(fakeCardOutcome("4000-0000-0000-0002"), "declined");
  assert.throws(() => fakeCardOutcome("5555555555554444"), /test card/);
});

test("fake: a completed checkout normalizes to checkout, subscription, invoice for the same owner and customer", () => {
  const events = fakeCheckoutCompletedEvents({
    sessionId: "cs_fake_1",
    customerId: "cus_fake_1",
    ownerId: OWNER,
    planId: "student",
    lookupKey: "bb2dash_student_monthly",
    amountCents: 600,
    now: NOW,
    invoiceNumber: "FAKE-1",
    randomId: rid,
  }).map(normalizeStripeEvent);
  assert.deepEqual(events.map((e) => e.kind), ["checkout_completed", "subscription", "invoice"]);
  for (const e of events) {
    assert.equal(e.customer_id, "cus_fake_1");
    assert.equal(e.owner_id, OWNER);
    assert.equal(e.livemode, false);
  }
  assert.equal(events[0].checkout?.subscription_id, events[1].subscription?.id);
  assert.equal(events[2].invoice?.subscription_id, events[1].subscription?.id);
  assert.equal(events[1].subscription?.current_period_end, NOW + 30 * 86400);
  assert.equal(events[2].invoice?.amount_paid, 600);
});

test("fake: portal steps produce the statuses Stripe would", () => {
  const current = {
    id: "sub_fake_1",
    customerId: "cus_fake_1",
    ownerId: OWNER,
    planId: "student",
    lookupKey: "bb2dash_student_monthly",
    status: "active",
    periodStart: NOW,
    periodEnd: NOW + 100,
    cancelAtPeriodEnd: false,
  };
  const run = (op: Parameters<typeof fakePortalEvents>[0]["op"], extra = {}) =>
    fakePortalEvents({ op, current, amountCents: 600, now: NOW + 1, invoiceNumber: "F", randomId: rid, ...extra }).map(
      normalizeStripeEvent,
    );
  assert.equal(run("cancel_at_period_end")[0].subscription?.cancel_at_period_end, true);
  assert.equal(run("cancel_now")[0].subscription?.status, "canceled");
  assert.equal(run("payment_failed").at(-1)?.subscription?.status, "past_due");
  assert.equal(run("payment_failed")[0].invoice?.status, "open");
  const renewed = run("renew");
  assert.equal(renewed[1].subscription?.current_period_start, NOW + 100);
  assert.equal(
    run("switch_plan", { target: { planId: "plus", lookupKey: "bb2dash_plus_monthly" } })[0].subscription?.price_lookup_key,
    "bb2dash_plus_monthly",
  );
  // renewing a plan set to cancel ends it
  assert.equal(
    fakePortalEvents({ op: "renew", current: { ...current, cancelAtPeriodEnd: true }, amountCents: 600, now: NOW, invoiceNumber: "F", randomId: rid })
      .map(normalizeStripeEvent)[0].subscription?.status,
    "canceled",
  );
});

// ---------------------------------------------------------------- webhook
test("webhook: signed test event applies; bad signature 400; live event 400; db failure 500", async () => {
  const applied: NormalizedEvent[] = [];
  const deps = {
    secret: SECRET,
    nowSec: () => NOW,
    apply: async (e: NormalizedEvent): Promise<ApplyResult> => {
      applied.push(e);
      return { outcome: "applied", detail: null, owner_id: OWNER };
    },
  };
  const body = JSON.stringify(evt("customer.subscription.deleted", { id: "sub_1", customer: "cus_1", status: "canceled" }));
  const header = await signForTest(body, SECRET, NOW);

  const r = await handleStripeWebhook(body, header, deps);
  assert.equal(r.status, 200);
  assert.equal(r.body.outcome, "applied");
  assert.equal(applied[0].kind, "subscription");

  assert.equal((await handleStripeWebhook(body, header.replace(/.$/, "0"), deps)).status, 400);
  assert.equal((await handleStripeWebhook(body, null, deps)).status, 400);

  const live = JSON.stringify(evt("invoice.paid", { id: "in_1" }, { livemode: true }));
  assert.equal((await handleStripeWebhook(live, await signForTest(live, SECRET, NOW), deps)).status, 400);
  assert.equal(applied.length, 1);

  const failing = { ...deps, apply: async () => Promise.reject(new Error("db down")) };
  assert.equal((await handleStripeWebhook(body, header, failing)).status, 500);

  assert.equal((await handleStripeWebhook(body, header, { ...deps, secret: undefined })).status, 500);
});

// ---------------------------------------------------------------- handler, with an in-memory store
function memoryStore(opts: { live?: SubscriptionRow | null } = {}) {
  const plans: Record<string, PlanRow> = {
    free: { id: "free", name: "Free", price_cents: 0, price_lookup_key: null, is_public: true, active: true },
    student: { id: "student", name: "Student", price_cents: 600, price_lookup_key: "bb2dash_student_monthly", is_public: true, active: true },
    plus: { id: "plus", name: "Plus", price_cents: 1200, price_lookup_key: "bb2dash_plus_monthly", is_public: true, active: true },
    owner: { id: "owner", name: "Owner", price_cents: 0, price_lookup_key: null, is_public: false, active: true },
  };
  const state = {
    customers: new Map<string, { provider: "fake" | "stripe"; provider_customer_id: string }>(),
    sessions: new Map<string, { provider_session_id: string; owner_id: string; provider: "fake" | "stripe"; plan_id: string; status: "open" | "complete" | "expired"; expires_at: string }>(),
    events: [] as NormalizedEvent[],
    live: opts.live ?? null,
  };
  const store: BillingStore = {
    getPlan: async (id) => plans[id] ?? null,
    getCustomer: async (o) => state.customers.get(o) ?? null,
    recordCustomer: async (o, provider, id) => void state.customers.set(o, { provider, provider_customer_id: id }),
    recordCheckoutSession: async (r) =>
      void state.sessions.set(r.sessionId, {
        provider_session_id: r.sessionId,
        owner_id: r.ownerId,
        provider: r.provider,
        plan_id: r.planId,
        status: "open",
        expires_at: r.expiresAt ?? new Date((NOW + 86400) * 1000).toISOString(),
      }),
    getCheckoutSession: async (id, o) => {
      const s = state.sessions.get(id);
      return s && s.owner_id === o ? s : null;
    },
    getLiveSubscription: async () => state.live,
    countInvoices: async () => 0,
    applyEvent: async (_p, e) => {
      state.events.push(e);
      return { outcome: "applied", detail: null, owner_id: OWNER };
    },
  };
  return { store, state };
}

function ctxWith(store: BillingStore) {
  return {
    user: { id: OWNER },
    provider: createFakeProvider({ webBase: "http://localhost:3000", randomId: rid }),
    store,
    webBase: "http://localhost:3000",
    nowSec: () => NOW,
    randomId: rid,
  };
}

test("handler: checkout then pay with 4242 applies the three events; another user cannot pay the session", async () => {
  const { store, state } = memoryStore();
  const ctx = ctxWith(store);
  const r = await handleBillingRequest({ action: "checkout", plan_id: "student" }, ctx);
  assert.equal(r.status, 200);
  const url = new URL(String(r.body.url));
  assert.equal(url.pathname, "/billing/fake-checkout");
  const sessionId = url.searchParams.get("session")!;

  const shown = await handleBillingRequest({ action: "fake_session", session_id: sessionId }, ctx);
  assert.equal((shown.body.session as { amount_cents: number }).amount_cents, 600);

  const intruder = await handleBillingRequest(
    { action: "fake_complete", session_id: sessionId, card_number: "4242424242424242" },
    { ...ctx, user: { id: "11111111-1111-4111-8111-111111111111" } },
  );
  assert.equal(intruder.status, 404);

  const declined = await handleBillingRequest({ action: "fake_complete", session_id: sessionId, card_number: "4000000000000002" }, ctx);
  assert.equal(declined.status, 402);
  assert.equal(state.events.length, 0);

  const paid = await handleBillingRequest({ action: "fake_complete", session_id: sessionId, card_number: "4242 4242 4242 4242" }, ctx);
  assert.equal(paid.status, 200);
  assert.deepEqual(state.events.map((e) => e.kind), ["checkout_completed", "subscription", "invoice"]);
});

test("handler: free and owner plans cannot be bought; a second plan is refused; unknown actions are 400", async () => {
  const { store } = memoryStore();
  const ctx = ctxWith(store);
  assert.equal((await handleBillingRequest({ action: "checkout", plan_id: "free" }, ctx)).status, 400);
  assert.equal((await handleBillingRequest({ action: "checkout", plan_id: "owner" }, ctx)).status, 400);
  assert.equal((await handleBillingRequest({ action: "checkout" }, ctx)).status, 400);
  assert.equal((await handleBillingRequest({ action: "nope" }, ctx)).status, 400);
  assert.equal((await handleBillingRequest([], ctx)).status, 400);
  assert.equal((await handleBillingRequest({ action: "portal" }, ctx)).status, 409);

  const live: SubscriptionRow = {
    provider: "fake",
    provider_subscription_id: "sub_fake_9",
    provider_customer_id: "cus_fake_9",
    plan_id: "student",
    status: "active",
    current_period_start: new Date(NOW * 1000).toISOString(),
    current_period_end: new Date((NOW + 100) * 1000).toISOString(),
    cancel_at_period_end: false,
  };
  const withPlan = memoryStore({ live });
  assert.equal((await handleBillingRequest({ action: "checkout", plan_id: "plus" }, ctxWith(withPlan.store))).status, 409);
});

test("handler: fake portal actions apply events and check their preconditions; Stripe provider hides fake actions", async () => {
  const live: SubscriptionRow = {
    provider: "fake",
    provider_subscription_id: "sub_fake_9",
    provider_customer_id: "cus_fake_9",
    plan_id: "student",
    status: "active",
    current_period_start: new Date(NOW * 1000).toISOString(),
    current_period_end: new Date((NOW + 100) * 1000).toISOString(),
    cancel_at_period_end: false,
  };
  const { store, state } = memoryStore({ live });
  const ctx = ctxWith(store);
  assert.equal((await handleBillingRequest({ action: "fake_portal", op: "resume" }, ctx)).status, 409);
  assert.equal((await handleBillingRequest({ action: "fake_portal", op: "explode" }, ctx)).status, 400);
  assert.equal((await handleBillingRequest({ action: "fake_portal", op: "switch_plan", plan_id: "student" }, ctx)).status, 400);
  const sw = await handleBillingRequest({ action: "fake_portal", op: "switch_plan", plan_id: "plus" }, ctx);
  assert.equal(sw.status, 200);
  assert.equal(state.events.at(-1)?.subscription?.price_lookup_key, "bb2dash_plus_monthly");

  const stripeCtx = {
    ...ctx,
    provider: createStripeProvider({ secretKey: "sk_test_x", fetch: async () => new Response("{}", { status: 500 }) }),
  };
  assert.equal((await handleBillingRequest({ action: "fake_portal", op: "cancel_now" }, stripeCtx)).status, 404);
  assert.equal((await handleBillingRequest({ action: "fake_complete", session_id: "cs_1", card_number: "4242424242424242" }, stripeCtx)).status, 404);
});
