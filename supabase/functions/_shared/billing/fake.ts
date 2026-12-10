// bb2dash :: billing — the fake provider (Phase 31, brief 127).
//
// Behaves like Stripe in test mode without a Stripe account. Checkout and the portal are bb2dash's own
// pages (/billing/fake-checkout, /billing/fake-portal), and every outcome is a list of Stripe-SHAPED
// events (the basil API shape) that the handler runs through normalizeStripeEvent and
// billing_apply_event: the same two steps a real webhook takes. So the fake proves the real path's
// reducer, and swapping in Stripe changes which code makes the events, nothing that applies them.
//
// Test cards follow Stripe's: 4242 4242 4242 4242 succeeds, 4000 0000 0000 0002 is declined
// (docs.stripe.com/testing). Any other number is refused as "not a test card".

import { BillingError, type BillingProvider, type Epoch, type StripeEvent } from "./types.ts";

export const FAKE_CARD_OK = "4242424242424242";
export const FAKE_CARD_DECLINED = "4000000000000002";
const MONTH_SEC = 30 * 24 * 60 * 60;

export type RandomId = (prefix: string) => string;

export function defaultRandomId(prefix: string): string {
  const bytes = crypto.getRandomValues(new Uint8Array(12));
  return `${prefix}_fake_${Array.from(bytes, (b) => b.toString(36).padStart(2, "0")).join("").slice(0, 20)}`;
}

export function createFakeProvider(opts: { webBase: string; randomId?: RandomId }): BillingProvider {
  const rid = opts.randomId ?? defaultRandomId;
  return {
    name: "fake",
    async createCustomer() {
      return { customerId: rid("cus") };
    },
    async createCheckoutSession() {
      const sessionId = rid("cs");
      return {
        sessionId,
        url: `${opts.webBase}/billing/fake-checkout?session=${encodeURIComponent(sessionId)}`,
        expiresAt: null,
      };
    },
    async createPortalSession() {
      return { url: `${opts.webBase}/billing/fake-portal` };
    },
  };
}

/** The card a fake checkout was paid with: ok, declined, or refused as not a test card. */
export function fakeCardOutcome(cardNumber: string): "ok" | "declined" {
  const digits = cardNumber.replace(/[\s-]/g, "");
  if (digits === FAKE_CARD_OK) return "ok";
  if (digits === FAKE_CARD_DECLINED) return "declined";
  throw new BillingError(400, "Use a Stripe test card: 4242 4242 4242 4242 (succeeds) or 4000 0000 0000 0002 (declined).");
}

interface SubState {
  id: string;
  customerId: string;
  ownerId: string;
  planId: string;
  lookupKey: string;
  status: string;
  periodStart: Epoch;
  periodEnd: Epoch;
  cancelAtPeriodEnd: boolean;
  canceledAt: Epoch | null;
  endedAt: Epoch | null;
}

function event(rid: RandomId, type: string, created: Epoch, object: Record<string, unknown>): StripeEvent {
  return { id: rid("evt"), type, created, livemode: false, data: { object } };
}

/** A basil-shaped subscription object: the period sits on the item. */
function subscriptionObject(s: SubState): Record<string, unknown> {
  return {
    id: s.id,
    object: "subscription",
    customer: s.customerId,
    status: s.status,
    cancel_at_period_end: s.cancelAtPeriodEnd,
    canceled_at: s.canceledAt,
    ended_at: s.endedAt,
    trial_end: null,
    metadata: { owner_id: s.ownerId, plan_id: s.planId },
    items: {
      object: "list",
      data: [
        {
          id: `si_${s.id.slice(4)}`,
          price: { id: `price_fake_${s.lookupKey}`, lookup_key: s.lookupKey },
          current_period_start: s.periodStart,
          current_period_end: s.periodEnd,
        },
      ],
    },
  };
}

function invoiceObject(
  rid: RandomId,
  s: SubState,
  status: "paid" | "open",
  amountCents: number,
  created: Epoch,
  number: string,
): Record<string, unknown> {
  return {
    id: rid("in"),
    object: "invoice",
    customer: s.customerId,
    number,
    status,
    amount_due: amountCents,
    amount_paid: status === "paid" ? amountCents : 0,
    currency: "usd",
    period_start: s.periodStart,
    period_end: s.periodEnd,
    hosted_invoice_url: null,
    created,
    parent: {
      type: "subscription_details",
      subscription_details: { subscription: s.id, metadata: { owner_id: s.ownerId, plan_id: s.planId } },
    },
  };
}

/** A paid fake checkout: what Stripe would send, in the order it usually sends it. */
export function fakeCheckoutCompletedEvents(input: {
  sessionId: string;
  customerId: string;
  ownerId: string;
  planId: string;
  lookupKey: string;
  amountCents: number;
  now: Epoch;
  invoiceNumber: string;
  randomId?: RandomId;
}): StripeEvent[] {
  const rid = input.randomId ?? defaultRandomId;
  const sub: SubState = {
    id: rid("sub"),
    customerId: input.customerId,
    ownerId: input.ownerId,
    planId: input.planId,
    lookupKey: input.lookupKey,
    status: "active",
    periodStart: input.now,
    periodEnd: input.now + MONTH_SEC,
    cancelAtPeriodEnd: false,
    canceledAt: null,
    endedAt: null,
  };
  return [
    event(rid, "checkout.session.completed", input.now, {
      id: input.sessionId,
      object: "checkout.session",
      mode: "subscription",
      status: "complete",
      customer: input.customerId,
      client_reference_id: input.ownerId,
      subscription: sub.id,
      metadata: { owner_id: input.ownerId, plan_id: input.planId },
    }),
    event(rid, "customer.subscription.created", input.now, subscriptionObject(sub)),
    event(rid, "invoice.paid", input.now, invoiceObject(rid, sub, "paid", input.amountCents, input.now, input.invoiceNumber)),
  ];
}

export type FakePortalOp = "cancel_at_period_end" | "resume" | "cancel_now" | "switch_plan" | "renew" | "payment_failed";
export const FAKE_PORTAL_OPS: readonly FakePortalOp[] = [
  "cancel_at_period_end",
  "resume",
  "cancel_now",
  "switch_plan",
  "renew",
  "payment_failed",
];

/**
 * A portal action, or a test-clock style step (renew, payment_failed), on the user's live fake
 * subscription. `current` is the row as billing_subscriptions holds it.
 */
export function fakePortalEvents(input: {
  op: FakePortalOp;
  current: {
    id: string;
    customerId: string;
    ownerId: string;
    planId: string;
    lookupKey: string;
    status: string;
    periodStart: Epoch;
    periodEnd: Epoch;
    cancelAtPeriodEnd: boolean;
  };
  /** For switch_plan: the plan moved to. */
  target?: { planId: string; lookupKey: string };
  amountCents: number;
  now: Epoch;
  invoiceNumber: string;
  randomId?: RandomId;
}): StripeEvent[] {
  const rid = input.randomId ?? defaultRandomId;
  const s: SubState = { ...input.current, canceledAt: null, endedAt: null };
  // The reducer applies an event at or after the row's last one, so steps in the same second all apply.
  const t = input.now;

  switch (input.op) {
    case "cancel_at_period_end":
      s.cancelAtPeriodEnd = true;
      s.canceledAt = t;
      return [event(rid, "customer.subscription.updated", t, subscriptionObject(s))];
    case "resume":
      s.cancelAtPeriodEnd = false;
      return [event(rid, "customer.subscription.updated", t, subscriptionObject(s))];
    case "cancel_now":
      s.status = "canceled";
      s.canceledAt = t;
      s.endedAt = t;
      return [event(rid, "customer.subscription.deleted", t, subscriptionObject(s))];
    case "switch_plan": {
      if (!input.target) throw new BillingError(400, "switch_plan needs a plan.");
      s.planId = input.target.planId;
      s.lookupKey = input.target.lookupKey;
      // No proration in the stub: the new price starts at the next renewal.
      return [event(rid, "customer.subscription.updated", t, subscriptionObject(s))];
    }
    case "renew": {
      s.periodStart = s.periodEnd;
      s.periodEnd = s.periodEnd + MONTH_SEC;
      if (s.cancelAtPeriodEnd) {
        s.status = "canceled";
        s.endedAt = t;
        return [event(rid, "customer.subscription.deleted", t, subscriptionObject(s))];
      }
      s.status = "active";
      return [
        event(rid, "invoice.paid", t, invoiceObject(rid, s, "paid", input.amountCents, t, input.invoiceNumber)),
        event(rid, "customer.subscription.updated", t, subscriptionObject(s)),
      ];
    }
    case "payment_failed": {
      s.periodStart = s.periodEnd;
      s.periodEnd = s.periodEnd + MONTH_SEC;
      s.status = "past_due";
      return [
        event(rid, "invoice.payment_failed", t, invoiceObject(rid, s, "open", input.amountCents, t, input.invoiceNumber)),
        event(rid, "customer.subscription.updated", t, subscriptionObject(s)),
      ];
    }
  }
}
