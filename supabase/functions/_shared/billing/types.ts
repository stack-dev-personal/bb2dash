// bb2dash :: billing (Phase 31, brief 127) — the shapes every billing module shares.
//
// No Deno globals in this folder, so node --test can drive all of it with fakes and no network
// (the calendar-push convention). The two edge functions' index.ts files are the only Deno code.

export type ProviderName = "stripe" | "fake";

/** One provider of checkout, customers and a billing portal. Stripe in test mode, or the fake. */
export interface BillingProvider {
  readonly name: ProviderName;
  createCustomer(input: { ownerId: string }): Promise<{ customerId: string }>;
  createCheckoutSession(input: {
    ownerId: string;
    customerId: string;
    planId: string;
    lookupKey: string;
    successUrl: string;
    cancelUrl: string;
  }): Promise<{ sessionId: string; url: string; expiresAt: number | null }>;
  createPortalSession(input: { customerId: string; returnUrl: string }): Promise<{ url: string }>;
}

/** Epoch seconds, as Stripe sends them. */
export type Epoch = number;

/**
 * The one event shape billing_apply_event (migration 271) accepts. normalize.ts builds it from a
 * Stripe event; the fake provider builds Stripe events and passes them through the same normalizer.
 */
export interface NormalizedEvent {
  id: string;
  type: string;
  created: Epoch;
  kind: "checkout_completed" | "subscription" | "invoice" | "ignored";
  customer_id: string | null;
  /** The owner the app wrote into the provider object (client_reference_id or metadata.owner_id). */
  owner_id: string | null;
  livemode: boolean;
  checkout?: { session_id: string; subscription_id: string | null };
  subscription?: {
    id: string;
    status: string;
    price_lookup_key: string | null;
    current_period_start: Epoch | null;
    current_period_end: Epoch | null;
    cancel_at_period_end: boolean;
    canceled_at: Epoch | null;
    ended_at: Epoch | null;
    trial_end: Epoch | null;
  };
  invoice?: {
    id: string;
    subscription_id: string | null;
    number: string | null;
    status: string;
    amount_due: number;
    amount_paid: number;
    currency: string;
    period_start: Epoch | null;
    period_end: Epoch | null;
    hosted_invoice_url: string | null;
    created: Epoch | null;
  };
}

/** What billing_apply_event returns. `duplicate` is never stored: the first delivery's row stands. */
export interface ApplyResult {
  outcome: "applied" | "ignored" | "stale" | "error" | "duplicate";
  detail: string | null;
  owner_id: string | null;
}

/** A Stripe event as delivered: only the fields billing reads. */
export interface StripeEvent {
  id: string;
  type: string;
  created: Epoch;
  livemode: boolean;
  data: { object: Record<string, unknown> };
}

/** Thrown for a request the caller got wrong; the handler turns it into this HTTP status. */
export class BillingError extends Error {
  // A plain field, not a parameter property: Node's type stripping (used by the tests) refuses those.
  readonly status: number;
  constructor(status: number, message: string) {
    super(message);
    this.name = "BillingError";
    this.status = status;
  }
}
