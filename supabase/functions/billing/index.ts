// bb2dash :: edge function `billing`  (v1, Phase 31, brief 127)
// Checkout, the billing portal, and the fake provider's checkout and portal, for the signed-in user.
//
// POST { action, ... }   Authorization: Bearer <the user's JWT>   (verify_jwt ON)
//   The actions and their answers are in ../_shared/billing/handler.ts.
//
// The user is resolved from the JWT with auth.getUser (the auth server revalidates it); a user id in the
// body is never read. Writes use the service role, only through migration 271's functions.
//
// Secrets (Supabase function secrets, never Vercel, never the repo):
//   BILLING_PROVIDER         'fake' (default) or 'stripe'
//   STRIPE_SECRET_KEY        sk_test_... / rk_test_... only; a live key is refused before any request
//   BILLING_ALLOWED_ORIGINS  comma list of web origins return URLs may point at
//                            (default http://localhost:3000). A request from any other origin gets the
//                            first one: the Origin header is never trusted to build a redirect.

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";
import { createFakeProvider } from "../_shared/billing/fake.ts";
import { handleBillingRequest } from "../_shared/billing/handler.ts";
import { createSupabaseBillingStore } from "../_shared/billing/store.ts";
import { createStripeProvider } from "../_shared/billing/stripe.ts";
import { BillingError, type BillingProvider } from "../_shared/billing/types.ts";

const ALLOWED_ORIGINS = (Deno.env.get("BILLING_ALLOWED_ORIGINS") ?? "http://localhost:3000")
  .split(",").map((s) => s.trim().replace(/\/$/, "")).filter(Boolean);

function corsHeaders(origin: string | null): Record<string, string> {
  return {
    "Access-Control-Allow-Origin": origin && ALLOWED_ORIGINS.includes(origin) ? origin : ALLOWED_ORIGINS[0],
    "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
    "Access-Control-Allow-Methods": "POST, OPTIONS",
    "Vary": "Origin",
  };
}

const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false, autoRefreshToken: false },
});

Deno.serve(async (req) => {
  const origin = req.headers.get("Origin");
  const headers = { ...corsHeaders(origin), "Content-Type": "application/json" };
  const json = (body: unknown, status: number) => new Response(JSON.stringify(body), { status, headers });

  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: corsHeaders(origin) });
  if (req.method !== "POST") return json({ error: "POST only" }, 405);

  const token = req.headers.get("Authorization")?.replace(/^Bearer\s+/i, "") ?? "";
  const { data: userData, error: userError } = await supabase.auth.getUser(token);
  if (userError || !userData?.user) return json({ error: "Sign in again." }, 401);

  const webBase = origin && ALLOWED_ORIGINS.includes(origin) ? origin : ALLOWED_ORIGINS[0];

  let provider: BillingProvider;
  try {
    provider = Deno.env.get("BILLING_PROVIDER") === "stripe"
      ? createStripeProvider({ secretKey: Deno.env.get("STRIPE_SECRET_KEY") })
      : createFakeProvider({ webBase });
  } catch (e) {
    console.error("billing: provider not configured", e instanceof Error ? e.message : e);
    return json({ error: e instanceof BillingError ? e.message : "Billing is not configured." }, 500);
  }

  let body: unknown;
  try {
    body = await req.json();
  } catch {
    return json({ error: "Body must be JSON." }, 400);
  }

  const result = await handleBillingRequest(body, {
    user: { id: userData.user.id },
    provider,
    store: createSupabaseBillingStore(supabase),
    webBase,
    nowSec: () => Math.floor(Date.now() / 1000),
  });
  return json(result.body, result.status);
});
