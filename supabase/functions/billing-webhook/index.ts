// bb2dash :: edge function `billing-webhook`  (v1, Phase 31, brief 127)
// Stripe's webhook endpoint, TEST MODE ONLY. Deploy with verify_jwt = false: Stripe holds no Supabase
// JWT. The request is trusted only after its Stripe-Signature verifies over the raw body against
// STRIPE_WEBHOOK_SECRET (whsec_...); a live-mode event is refused. Logic and status codes:
// ../_shared/billing/webhook.ts. Subscribe the endpoint to HANDLED_EVENT_TYPES (normalize.ts);
// scripts/stripe-test-setup.mjs does it.

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";
import { handleStripeWebhook } from "../_shared/billing/webhook.ts";
import type { ApplyResult } from "../_shared/billing/types.ts";

const supabase = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false, autoRefreshToken: false },
});

Deno.serve(async (req) => {
  if (req.method !== "POST") return new Response(null, { status: 405 });
  const raw = await req.text();
  const result = await handleStripeWebhook(raw, req.headers.get("Stripe-Signature"), {
    secret: Deno.env.get("STRIPE_WEBHOOK_SECRET"),
    nowSec: () => Math.floor(Date.now() / 1000),
    apply: async (event) => {
      const { data, error } = await supabase.rpc("billing_apply_event", { p_provider: "stripe", p_event: event });
      if (error) throw new Error(error.message);
      return data as ApplyResult;
    },
  });
  return new Response(JSON.stringify(result.body), { status: result.status, headers: { "Content-Type": "application/json" } });
});
