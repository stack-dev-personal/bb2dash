// bb2dash :: billing — the `billing` edge function's logic (Phase 31, brief 127).
//
// POST { action, ... } from a signed-in user (the function runs with verify_jwt on; index.ts resolves
// the user from the JWT with auth.getUser, never from the body):
//   checkout     { plan_id }                     -> { url }  open a checkout for a paid public plan
//   portal       {}                              -> { url }  open the provider's billing portal
//   fake_session { session_id }                  -> { session }  what the fake checkout page shows
//   fake_complete{ session_id, card_number }     -> { outcome }  pay a fake checkout (fake provider only)
//   fake_portal  { op, plan_id? }                -> { outcome }  a portal action (fake provider only)
//
// Every state change is a provider event applied by billing_apply_event (271). The fake actions build
// Stripe-shaped events (fake.ts) and run them through normalizeStripeEvent first, as the webhook does.
// The store is injected so the tests drive this with no database; index.ts gives it the service-role
// client, and every store method filters by the owner it is handed (Phase 28 contract, section 4).

import {
  FAKE_PORTAL_OPS,
  fakeCardOutcome,
  fakeCheckoutCompletedEvents,
  fakePortalEvents,
  type FakePortalOp,
  type RandomId,
} from "./fake.ts";
import { normalizeStripeEvent } from "./normalize.ts";
import { type ApplyResult, BillingError, type BillingProvider, type NormalizedEvent, type ProviderName } from "./types.ts";

export interface PlanRow {
  id: string;
  name: string;
  price_cents: number;
  price_lookup_key: string | null;
  is_public: boolean;
  active: boolean;
}

export interface SubscriptionRow {
  provider: ProviderName;
  provider_subscription_id: string;
  provider_customer_id: string;
  plan_id: string;
  status: string;
  current_period_start: string | null;
  current_period_end: string | null;
  cancel_at_period_end: boolean;
}

export interface CheckoutSessionRow {
  provider_session_id: string;
  owner_id: string;
  provider: ProviderName;
  plan_id: string;
  status: "open" | "complete" | "expired";
  expires_at: string;
}

export interface BillingStore {
  getPlan(planId: string): Promise<PlanRow | null>;
  getCustomer(ownerId: string): Promise<{ provider: ProviderName; provider_customer_id: string } | null>;
  recordCustomer(ownerId: string, provider: ProviderName, customerId: string): Promise<void>;
  recordCheckoutSession(row: {
    ownerId: string;
    provider: ProviderName;
    sessionId: string;
    planId: string;
    url: string;
    expiresAt: string | null;
  }): Promise<void>;
  getCheckoutSession(sessionId: string, ownerId: string): Promise<CheckoutSessionRow | null>;
  /** The owner's best live subscription: active, trialing or past_due; null if none. */
  getLiveSubscription(ownerId: string): Promise<SubscriptionRow | null>;
  countInvoices(ownerId: string): Promise<number>;
  applyEvent(provider: ProviderName, event: NormalizedEvent): Promise<ApplyResult>;
}

export interface BillingContext {
  user: { id: string };
  provider: BillingProvider;
  store: BillingStore;
  /** The web app origin return URLs point at (already checked against the allow-list). */
  webBase: string;
  nowSec: () => number;
  randomId?: RandomId;
}

export interface HandlerResult {
  status: number;
  body: Record<string, unknown>;
}

const ok = (body: Record<string, unknown>): HandlerResult => ({ status: 200, body });

function field(body: Record<string, unknown>, name: string): string {
  const v = body[name];
  if (typeof v !== "string" || v.trim() === "" || v.length > 200) {
    throw new BillingError(400, `${name} is required.`);
  }
  return v.trim();
}

function toEpoch(iso: string | null): number {
  if (!iso) throw new BillingError(500, "Subscription has no period.");
  return Math.floor(Date.parse(iso) / 1000);
}

async function applyAll(ctx: BillingContext, events: ReturnType<typeof fakeCheckoutCompletedEvents>) {
  const outcomes: ApplyResult[] = [];
  for (const raw of events) {
    outcomes.push(await ctx.store.applyEvent(ctx.provider.name, normalizeStripeEvent(raw)));
  }
  const failed = outcomes.find((o) => o.outcome === "error");
  if (failed) throw new BillingError(500, `Billing event refused: ${failed.detail ?? "error"}`);
  return outcomes.map((o) => o.outcome);
}

function requireFake(ctx: BillingContext) {
  if (ctx.provider.name !== "fake") throw new BillingError(404, "Not available with the Stripe provider.");
}

async function invoiceNumber(ctx: BillingContext): Promise<string> {
  const n = (await ctx.store.countInvoices(ctx.user.id)) + 1;
  return `FAKE-${ctx.user.id.slice(0, 8).toUpperCase()}-${String(n).padStart(4, "0")}`;
}

async function checkout(ctx: BillingContext, body: Record<string, unknown>): Promise<HandlerResult> {
  const plan = await ctx.store.getPlan(field(body, "plan_id"));
  if (!plan || !plan.active || !plan.is_public || !plan.price_lookup_key || plan.price_cents <= 0) {
    throw new BillingError(400, "That plan cannot be bought.");
  }
  if (await ctx.store.getLiveSubscription(ctx.user.id)) {
    throw new BillingError(409, "You already have a plan. Use Manage billing to change or cancel it.");
  }

  let customer = await ctx.store.getCustomer(ctx.user.id);
  if (customer && customer.provider !== ctx.provider.name) {
    throw new BillingError(409, `This account's billing was set up with the ${customer.provider} provider.`);
  }
  if (!customer) {
    const { customerId } = await ctx.provider.createCustomer({ ownerId: ctx.user.id });
    await ctx.store.recordCustomer(ctx.user.id, ctx.provider.name, customerId);
    customer = { provider: ctx.provider.name, provider_customer_id: customerId };
  }

  const session = await ctx.provider.createCheckoutSession({
    ownerId: ctx.user.id,
    customerId: customer.provider_customer_id,
    planId: plan.id,
    lookupKey: plan.price_lookup_key,
    // {CHECKOUT_SESSION_ID} is Stripe's template, filled in on redirect.
    successUrl: `${ctx.webBase}/billing?checkout=success&session_id={CHECKOUT_SESSION_ID}`,
    cancelUrl: `${ctx.webBase}/billing/plans?checkout=canceled`,
  });
  await ctx.store.recordCheckoutSession({
    ownerId: ctx.user.id,
    provider: ctx.provider.name,
    sessionId: session.sessionId,
    planId: plan.id,
    url: session.url,
    expiresAt: session.expiresAt ? new Date(session.expiresAt * 1000).toISOString() : null,
  });
  return ok({ url: session.url });
}

async function portal(ctx: BillingContext): Promise<HandlerResult> {
  const customer = await ctx.store.getCustomer(ctx.user.id);
  if (!customer || customer.provider !== ctx.provider.name) {
    throw new BillingError(409, "There is no billing account to manage yet. Pick a plan first.");
  }
  const { url } = await ctx.provider.createPortalSession({
    customerId: customer.provider_customer_id,
    returnUrl: `${ctx.webBase}/billing`,
  });
  return ok({ url });
}

async function openFakeSession(ctx: BillingContext, sessionId: string): Promise<{ session: CheckoutSessionRow; plan: PlanRow }> {
  const session = await ctx.store.getCheckoutSession(sessionId, ctx.user.id);
  if (!session || session.provider !== "fake") throw new BillingError(404, "No such checkout session.");
  const plan = await ctx.store.getPlan(session.plan_id);
  if (!plan || !plan.price_lookup_key) throw new BillingError(500, "The session's plan is gone.");
  return { session, plan };
}

async function fakeSession(ctx: BillingContext, body: Record<string, unknown>): Promise<HandlerResult> {
  requireFake(ctx);
  const { session, plan } = await openFakeSession(ctx, field(body, "session_id"));
  const expired = session.status === "open" && Date.parse(session.expires_at) <= ctx.nowSec() * 1000;
  return ok({
    session: {
      id: session.provider_session_id,
      status: expired ? "expired" : session.status,
      plan_id: plan.id,
      plan_name: plan.name,
      amount_cents: plan.price_cents,
      currency: "usd",
    },
  });
}

async function fakeComplete(ctx: BillingContext, body: Record<string, unknown>): Promise<HandlerResult> {
  requireFake(ctx);
  const { session, plan } = await openFakeSession(ctx, field(body, "session_id"));
  if (session.status !== "open" || Date.parse(session.expires_at) <= ctx.nowSec() * 1000) {
    throw new BillingError(409, "This checkout is no longer open.");
  }
  if (fakeCardOutcome(field(body, "card_number")) === "declined") {
    // Stripe keeps the customer on its page and sends no event; so does the fake.
    throw new BillingError(402, "Your card was declined. (Test card 4000 0000 0000 0002.)");
  }
  if (await ctx.store.getLiveSubscription(ctx.user.id)) {
    throw new BillingError(409, "You already have a plan.");
  }
  const customer = await ctx.store.getCustomer(ctx.user.id);
  if (!customer) throw new BillingError(500, "No customer recorded for this checkout.");

  const outcomes = await applyAll(
    ctx,
    fakeCheckoutCompletedEvents({
      sessionId: session.provider_session_id,
      customerId: customer.provider_customer_id,
      ownerId: ctx.user.id,
      planId: plan.id,
      lookupKey: plan.price_lookup_key!,
      amountCents: plan.price_cents,
      now: ctx.nowSec(),
      invoiceNumber: await invoiceNumber(ctx),
      randomId: ctx.randomId,
    }),
  );
  return ok({ outcome: "paid", events: outcomes });
}

async function fakePortal(ctx: BillingContext, body: Record<string, unknown>): Promise<HandlerResult> {
  requireFake(ctx);
  const op = field(body, "op") as FakePortalOp;
  if (!FAKE_PORTAL_OPS.includes(op)) throw new BillingError(400, "Unknown action.");
  const sub = await ctx.store.getLiveSubscription(ctx.user.id);
  if (!sub || sub.provider !== "fake") throw new BillingError(409, "There is no subscription to change.");
  const plan = await ctx.store.getPlan(sub.plan_id);
  if (!plan?.price_lookup_key) throw new BillingError(500, "The subscription's plan is gone.");

  let target: { planId: string; lookupKey: string } | undefined;
  let amount = plan.price_cents;
  if (op === "switch_plan") {
    const next = await ctx.store.getPlan(field(body, "plan_id"));
    if (!next || !next.active || !next.is_public || !next.price_lookup_key || next.id === plan.id) {
      throw new BillingError(400, "Pick a different paid plan.");
    }
    target = { planId: next.id, lookupKey: next.price_lookup_key };
    amount = next.price_cents;
  }
  if (op === "resume" && !sub.cancel_at_period_end) throw new BillingError(409, "The plan is not set to cancel.");
  if (op === "cancel_at_period_end" && sub.cancel_at_period_end) throw new BillingError(409, "The plan already cancels at the period end.");

  const outcomes = await applyAll(
    ctx,
    fakePortalEvents({
      op,
      current: {
        id: sub.provider_subscription_id,
        customerId: sub.provider_customer_id,
        ownerId: ctx.user.id,
        planId: plan.id,
        lookupKey: plan.price_lookup_key,
        status: sub.status,
        periodStart: toEpoch(sub.current_period_start),
        periodEnd: toEpoch(sub.current_period_end),
        cancelAtPeriodEnd: sub.cancel_at_period_end,
      },
      target,
      amountCents: amount,
      now: ctx.nowSec(),
      invoiceNumber: await invoiceNumber(ctx),
      randomId: ctx.randomId,
    }),
  );
  return ok({ outcome: op, events: outcomes });
}

export async function handleBillingRequest(rawBody: unknown, ctx: BillingContext): Promise<HandlerResult> {
  try {
    if (rawBody === null || typeof rawBody !== "object" || Array.isArray(rawBody)) {
      throw new BillingError(400, "Body must be a JSON object.");
    }
    const body = rawBody as Record<string, unknown>;
    switch (body.action) {
      case "checkout":
        return await checkout(ctx, body);
      case "portal":
        return await portal(ctx);
      case "fake_session":
        return await fakeSession(ctx, body);
      case "fake_complete":
        return await fakeComplete(ctx, body);
      case "fake_portal":
        return await fakePortal(ctx, body);
      default:
        throw new BillingError(400, "Unknown action.");
    }
  } catch (e) {
    if (e instanceof BillingError) return { status: e.status, body: { error: e.message } };
    // Anything else is ours: log it in the function, show the user a plain message.
    console.error("billing: unexpected error", e);
    return { status: 500, body: { error: "Billing failed. Try again in a minute." } };
  }
}
