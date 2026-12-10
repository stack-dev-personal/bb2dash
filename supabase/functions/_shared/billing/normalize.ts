// bb2dash :: billing — Stripe event to the one normalized shape (Phase 31, brief 127).
//
// Every event billing acts on passes through here, real or fake. Two API shapes are read, because the
// shape of a webhook event follows the API version the ENDPOINT was created with, not the version this
// code pins for its own requests:
//   * before 2025-03-31.basil: subscription.current_period_start/end, invoice.subscription;
//   * from basil on: the period is on each subscription item (items.data[].current_period_*), and an
//     invoice names its subscription at invoice.parent.subscription_details.subscription
//     (docs.stripe.com/changelog/basil/2025-03-31/deprecate-subscription-current-period-start-and-end,
//      docs.stripe.com/changelog/basil/2025-03-31/adds-new-parent-field-to-invoicing-objects).
// Raw payloads are not kept: they carry the customer's name, email and address (brief 127, "Data kept").

import type { Epoch, NormalizedEvent, StripeEvent } from "./types.ts";

type Obj = Record<string, unknown>;

const SUBSCRIPTION_TYPES = new Set([
  "customer.subscription.created",
  "customer.subscription.updated",
  "customer.subscription.deleted",
  "customer.subscription.paused",
  "customer.subscription.resumed",
]);

const INVOICE_TYPES = new Set([
  "invoice.created",
  "invoice.finalized",
  "invoice.paid",
  "invoice.payment_failed",
  "invoice.payment_succeeded",
  "invoice.updated",
  "invoice.voided",
  "invoice.marked_uncollectible",
]);

/** The event types the webhook endpoint should be subscribed to (scripts/stripe-test-setup.mjs). */
export const HANDLED_EVENT_TYPES = ["checkout.session.completed", ...SUBSCRIPTION_TYPES, ...INVOICE_TYPES];

function obj(v: unknown): Obj | null {
  return v !== null && typeof v === "object" && !Array.isArray(v) ? (v as Obj) : null;
}
function str(v: unknown): string | null {
  return typeof v === "string" && v !== "" ? v : null;
}
function num(v: unknown): Epoch | null {
  return typeof v === "number" && Number.isFinite(v) ? v : null;
}
/** A Stripe reference is an id string, or the expanded object carrying `id`. */
function ref(v: unknown): string | null {
  return str(v) ?? str(obj(v)?.id);
}
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
/** An owner id is a uuid or nothing: anything else would fail the database's cast. */
function ownerId(v: unknown): string | null {
  const s = str(v);
  return s && UUID.test(s) ? s.toLowerCase() : null;
}
function metadataOwner(o: Obj | null): string | null {
  return ownerId(obj(o?.metadata)?.owner_id);
}

function firstItem(sub: Obj): Obj | null {
  const items = obj(sub.items);
  const data = Array.isArray(items?.data) ? (items!.data as unknown[]) : [];
  return obj(data[0]);
}

function normalizeSubscription(sub: Obj) {
  const item = firstItem(sub);
  const price = obj(item?.price);
  return {
    id: ref(sub.id) ?? "",
    status: str(sub.status) ?? "",
    price_lookup_key: str(price?.lookup_key),
    current_period_start: num(sub.current_period_start) ?? num(item?.current_period_start),
    current_period_end: num(sub.current_period_end) ?? num(item?.current_period_end),
    cancel_at_period_end: sub.cancel_at_period_end === true,
    canceled_at: num(sub.canceled_at),
    ended_at: num(sub.ended_at),
    trial_end: num(sub.trial_end),
  };
}

function invoiceSubscriptionDetails(inv: Obj): Obj | null {
  return obj(obj(inv.parent)?.subscription_details) ?? obj(inv.subscription_details);
}

function normalizeInvoice(inv: Obj) {
  const details = invoiceSubscriptionDetails(inv);
  return {
    id: ref(inv.id) ?? "",
    subscription_id: ref(inv.subscription) ?? ref(details?.subscription),
    number: str(inv.number),
    status: str(inv.status) ?? "draft",
    amount_due: num(inv.amount_due) ?? 0,
    amount_paid: num(inv.amount_paid) ?? 0,
    currency: str(inv.currency) ?? "usd",
    period_start: num(inv.period_start),
    period_end: num(inv.period_end),
    hosted_invoice_url: str(inv.hosted_invoice_url),
    created: num(inv.created),
  };
}

export function normalizeStripeEvent(evt: StripeEvent): NormalizedEvent {
  const o = obj(evt.data?.object) ?? {};
  const base = {
    id: evt.id,
    type: evt.type,
    created: evt.created,
    livemode: evt.livemode === true,
  };

  if (evt.type === "checkout.session.completed") {
    // Only subscription checkouts are billing's; a one-off payment link is not.
    if (o.mode !== "subscription") {
      return { ...base, kind: "ignored", customer_id: ref(o.customer), owner_id: null };
    }
    return {
      ...base,
      kind: "checkout_completed",
      customer_id: ref(o.customer),
      owner_id: ownerId(o.client_reference_id) ?? metadataOwner(o),
      checkout: { session_id: ref(o.id) ?? "", subscription_id: ref(o.subscription) },
    };
  }

  if (SUBSCRIPTION_TYPES.has(evt.type)) {
    return {
      ...base,
      kind: "subscription",
      customer_id: ref(o.customer),
      owner_id: metadataOwner(o),
      subscription: normalizeSubscription(o),
    };
  }

  if (INVOICE_TYPES.has(evt.type)) {
    const inv = normalizeInvoice(o);
    // An invoice with no subscription (a one-off) is not billing's.
    if (!inv.subscription_id) return { ...base, kind: "ignored", customer_id: ref(o.customer), owner_id: null };
    return {
      ...base,
      kind: "invoice",
      customer_id: ref(o.customer),
      owner_id: metadataOwner(invoiceSubscriptionDetails(o)),
      invoice: inv,
    };
  }

  return { ...base, kind: "ignored", customer_id: ref(o.customer), owner_id: null };
}
