// bb2dash :: billing — the `billing-webhook` edge function's logic (Phase 31, brief 127).
//
// Stripe POSTs each event here (verify_jwt off: Stripe holds no Supabase JWT). The request is trusted
// only after its Stripe-Signature verifies against STRIPE_WEBHOOK_SECRET over the raw body.
//   400  no or bad signature, a body that is not an event, or a LIVE-mode event (never accepted)
//   200  { received: true, outcome } for applied, ignored, stale, error and duplicate: retrying would
//        not change any of them, so Stripe should stop
//   500  the database failed: Stripe retries the delivery later
// Each step is injected so the tests run with no network and no database.

import { normalizeStripeEvent } from "./normalize.ts";
import { verifyStripeSignature } from "./signature.ts";
import type { ApplyResult, NormalizedEvent, StripeEvent } from "./types.ts";

export interface WebhookDeps {
  secret: string | undefined;
  nowSec: () => number;
  apply: (event: NormalizedEvent) => Promise<ApplyResult>;
}

export interface WebhookResult {
  status: number;
  body: Record<string, unknown>;
}

function isEvent(v: unknown): v is StripeEvent {
  const o = v as StripeEvent;
  return (
    !!o && typeof o === "object" && typeof o.id === "string" && /^evt_/.test(o.id) && typeof o.type === "string" &&
    typeof o.created === "number" && !!o.data && typeof o.data.object === "object"
  );
}

export async function handleStripeWebhook(rawBody: string, signatureHeader: string | null, deps: WebhookDeps): Promise<WebhookResult> {
  if (!deps.secret || !/^whsec_/.test(deps.secret)) {
    console.error("billing-webhook: STRIPE_WEBHOOK_SECRET is not set");
    return { status: 500, body: { error: "not configured" } };
  }
  const sig = await verifyStripeSignature({ payload: rawBody, header: signatureHeader, secret: deps.secret, nowSec: deps.nowSec() });
  if (!sig.ok) return { status: 400, body: { error: `signature: ${sig.reason}` } };

  let parsed: unknown;
  try {
    parsed = JSON.parse(rawBody);
  } catch {
    return { status: 400, body: { error: "body is not JSON" } };
  }
  if (!isEvent(parsed)) return { status: 400, body: { error: "body is not a Stripe event" } };
  if (parsed.livemode === true) {
    // A live endpoint pointed here by mistake. Refuse loudly; nothing is recorded.
    console.error("billing-webhook: refused a live-mode event", parsed.id);
    return { status: 400, body: { error: "live-mode events are refused: bb2dash runs Stripe in test mode only" } };
  }

  try {
    const result = await deps.apply(normalizeStripeEvent(parsed));
    return { status: 200, body: { received: true, outcome: result.outcome } };
  } catch (e) {
    console.error("billing-webhook: apply failed", parsed.id, e);
    return { status: 500, body: { error: "apply failed" } };
  }
}
