// bb2dash :: billing — the Stripe adapter, TEST MODE ONLY (Phase 31, brief 127).
//
// Plain fetch against Stripe's REST API (form-encoded bodies, Bearer key), not the stripe-node SDK: the
// three calls billing makes do not justify a dependency in the edge runtime, and every request here is
// readable in one screen. Endpoints and parameters: docs.stripe.com/api/customers/create,
// /api/checkout/sessions/create, /api/customer_portal/sessions/create, /api/prices/list.
//
// No live key, ever. assertTestKey refuses anything that is not `sk_test_` / `rk_test_`, before any
// request is made, so a live key pasted by mistake fails closed. In test mode no card is ever charged.

import { BillingError, type BillingProvider } from "./types.ts";

/** The API version this adapter's requests are written against. */
export const STRIPE_API_VERSION = "2025-03-31.basil";
const API = "https://api.stripe.com/v1";

export function assertTestKey(key: string | undefined | null): string {
  if (!key) throw new BillingError(500, "Stripe is not configured (no STRIPE_SECRET_KEY).");
  if (!/^(sk|rk)_test_[A-Za-z0-9]+$/.test(key)) {
    // Never echo the key, not even its prefix beyond what tells the operator what went wrong.
    throw new BillingError(500, "Refusing a Stripe key that is not a test-mode key. bb2dash never takes live payments.");
  }
  return key;
}

/** Stripe's form encoding: nested objects as a[b][c]=v, arrays as a[0][b]=v. */
export function formEncode(params: Record<string, unknown>): string {
  const out: string[] = [];
  const walk = (prefix: string, value: unknown) => {
    if (value === undefined || value === null) return;
    if (Array.isArray(value)) {
      value.forEach((v, i) => walk(`${prefix}[${i}]`, v));
    } else if (typeof value === "object") {
      for (const [k, v] of Object.entries(value as Record<string, unknown>)) walk(`${prefix}[${k}]`, v);
    } else {
      out.push(`${encodeURIComponent(prefix)}=${encodeURIComponent(String(value))}`);
    }
  };
  for (const [k, v] of Object.entries(params)) walk(k, v);
  return out.join("&");
}

type Fetch = (input: string, init?: RequestInit) => Promise<Response>;

export function createStripeProvider(opts: { secretKey: string | undefined; fetch?: Fetch }): BillingProvider {
  const key = assertTestKey(opts.secretKey);
  const doFetch: Fetch = opts.fetch ?? ((i, init) => fetch(i, init));

  async function call<T>(method: "GET" | "POST", path: string, params: Record<string, unknown>, idempotencyKey?: string) {
    const body = formEncode(params);
    const headers: Record<string, string> = {
      Authorization: `Bearer ${key}`,
      "Stripe-Version": STRIPE_API_VERSION,
    };
    if (method === "POST") headers["Content-Type"] = "application/x-www-form-urlencoded";
    if (idempotencyKey) headers["Idempotency-Key"] = idempotencyKey;
    const url = method === "GET" && body ? `${API}${path}?${body}` : `${API}${path}`;
    const res = await doFetch(url, { method, headers, body: method === "POST" ? body : undefined });
    const json = (await res.json().catch(() => ({}))) as T & { error?: { message?: string } };
    if (!res.ok) {
      throw new BillingError(502, `Stripe ${method} ${path} failed (${res.status}): ${json.error?.message ?? "no message"}`);
    }
    return json as T;
  }

  async function priceIdFor(lookupKey: string): Promise<string> {
    const list = await call<{ data: { id: string }[] }>("GET", "/prices", {
      "lookup_keys[]": lookupKey,
      active: true,
      limit: 1,
    });
    const id = list.data?.[0]?.id;
    if (!id) {
      throw new BillingError(500, `No active Stripe price with lookup key ${lookupKey}. Run scripts/stripe-test-setup.mjs.`);
    }
    return id;
  }

  return {
    name: "stripe",

    async createCustomer({ ownerId }) {
      // No email or name is sent: Checkout collects what Stripe needs. The idempotency key stops a
      // double click from making two customers (Stripe keeps keys for 24 hours).
      const c = await call<{ id: string }>("POST", "/customers", { metadata: { owner_id: ownerId } }, `bb2dash-customer-${ownerId}`);
      return { customerId: c.id };
    },

    async createCheckoutSession({ ownerId, customerId, planId, lookupKey, successUrl, cancelUrl }) {
      const price = await priceIdFor(lookupKey);
      const s = await call<{ id: string; url: string; expires_at?: number }>("POST", "/checkout/sessions", {
        mode: "subscription",
        customer: customerId,
        client_reference_id: ownerId,
        line_items: [{ price, quantity: 1 }],
        success_url: successUrl,
        cancel_url: cancelUrl,
        metadata: { owner_id: ownerId, plan_id: planId },
        subscription_data: { metadata: { owner_id: ownerId, plan_id: planId } },
      });
      return { sessionId: s.id, url: s.url, expiresAt: s.expires_at ?? null };
    },

    async createPortalSession({ customerId, returnUrl }) {
      const p = await call<{ url: string }>("POST", "/billing_portal/sessions", { customer: customerId, return_url: returnUrl });
      return { url: p.url };
    },
  };
}
