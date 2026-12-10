// bb2dash :: billing — the BillingStore over a service-role Supabase client (Phase 31, brief 127).
//
// The service key bypasses row security, so every read here filters by the owner it is handed, and the
// owner always comes from a verified JWT (index.ts), never from a request body (Phase 28 contract,
// section 4). Every write goes through a SECURITY DEFINER function of migration 271.

import type { BillingStore, CheckoutSessionRow, PlanRow, SubscriptionRow } from "./handler.ts";
import type { ApplyResult, NormalizedEvent, ProviderName } from "./types.ts";

// The slice of supabase-js this file uses, so it type-checks without importing the client.
// deno-lint-ignore no-explicit-any
type Client = { from: (t: string) => any; rpc: (fn: string, args: Record<string, unknown>) => any };

function check<T>(res: { data: T; error: { message: string } | null }, what: string): T {
  if (res.error) throw new Error(`${what}: ${res.error.message}`);
  return res.data;
}

export function createSupabaseBillingStore(db: Client): BillingStore {
  return {
    async getPlan(planId) {
      const r = await db.from("billing_plans").select("id, name, price_cents, price_lookup_key, is_public, active")
        .eq("id", planId).maybeSingle();
      return check<PlanRow | null>(r, "getPlan");
    },
    async getCustomer(ownerId) {
      const r = await db.from("billing_customers").select("provider, provider_customer_id").eq("owner_id", ownerId).maybeSingle();
      return check<{ provider: ProviderName; provider_customer_id: string } | null>(r, "getCustomer");
    },
    async recordCustomer(ownerId, provider, customerId) {
      check(await db.rpc("billing_record_customer", { p_owner: ownerId, p_provider: provider, p_customer_id: customerId }), "recordCustomer");
    },
    async recordCheckoutSession(row) {
      check(
        await db.rpc("billing_record_checkout_session", {
          p_owner: row.ownerId,
          p_provider: row.provider,
          p_session_id: row.sessionId,
          p_plan_id: row.planId,
          p_url: row.url,
          p_expires_at: row.expiresAt,
        }),
        "recordCheckoutSession",
      );
    },
    async getCheckoutSession(sessionId, ownerId) {
      const r = await db.from("billing_checkout_sessions")
        .select("provider_session_id, owner_id, provider, plan_id, status, expires_at")
        .eq("provider_session_id", sessionId).eq("owner_id", ownerId).maybeSingle();
      return check<CheckoutSessionRow | null>(r, "getCheckoutSession");
    },
    async getLiveSubscription(ownerId) {
      const r = await db.from("billing_subscriptions")
        .select("provider, provider_subscription_id, provider_customer_id, plan_id, status, current_period_start, current_period_end, cancel_at_period_end")
        .eq("owner_id", ownerId).in("status", ["active", "trialing", "past_due"])
        .order("current_period_end", { ascending: false, nullsFirst: false }).limit(1);
      const rows = check<SubscriptionRow[] | null>(r, "getLiveSubscription");
      return rows?.[0] ?? null;
    },
    async countInvoices(ownerId) {
      const r = await db.from("billing_invoices").select("id", { count: "exact", head: true }).eq("owner_id", ownerId);
      if (r.error) throw new Error(`countInvoices: ${r.error.message}`);
      return r.count ?? 0;
    },
    async applyEvent(provider: ProviderName, event: NormalizedEvent) {
      return check<ApplyResult>(await db.rpc("billing_apply_event", { p_provider: provider, p_event: event }), "applyEvent");
    },
  };
}
