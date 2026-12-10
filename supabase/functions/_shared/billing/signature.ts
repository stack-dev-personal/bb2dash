// bb2dash :: billing — Stripe webhook signature check (Phase 31, brief 127).
//
// Stripe signs each delivery with the endpoint's secret (`whsec_...`): the `Stripe-Signature` header is
// `t=<unix seconds>,v1=<hex HMAC-SHA256 of "<t>.<raw body>">[,v1=...]`. We recompute the HMAC over the
// RAW body (parsing first and re-serialising would change the bytes), accept any v1 that matches in
// constant time, and refuse a timestamp more than `toleranceSec` from now (replay window).
//
// Adapted from Stripe's documented manual verification ("Verify webhook signatures manually",
// docs.stripe.com/webhooks#verify-manually) and the shape of stripe-node's `constructEventAsync` with
// its SubtleCrypto provider (github.com/stripe/stripe-node, MIT). WebCrypto only, so it runs unchanged
// in Deno and in Node 22.

export const DEFAULT_TOLERANCE_SEC = 300;

export type SignatureFailure = "no_header" | "malformed_header" | "timestamp_out_of_tolerance" | "no_match";

export interface SignatureResult {
  ok: boolean;
  reason?: SignatureFailure;
  timestamp?: number;
}

function toHex(buf: ArrayBuffer): string {
  return Array.from(new Uint8Array(buf), (b) => b.toString(16).padStart(2, "0")).join("");
}

/** Constant-time comparison of two hex strings of the same expected length. */
export function timingSafeEqualHex(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

export async function hmacSha256Hex(secret: string, message: string): Promise<string> {
  const enc = new TextEncoder();
  const key = await crypto.subtle.importKey("raw", enc.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, [
    "sign",
  ]);
  return toHex(await crypto.subtle.sign("HMAC", key, enc.encode(message)));
}

export function parseSignatureHeader(header: string): { timestamp: number | null; v1: string[] } {
  let timestamp: number | null = null;
  const v1: string[] = [];
  for (const part of header.split(",")) {
    const eq = part.indexOf("=");
    if (eq <= 0) continue;
    const k = part.slice(0, eq).trim();
    const v = part.slice(eq + 1).trim();
    if (k === "t" && /^\d+$/.test(v)) timestamp = Number(v);
    else if (k === "v1" && /^[0-9a-f]{64}$/i.test(v)) v1.push(v.toLowerCase());
  }
  return { timestamp, v1 };
}

export async function verifyStripeSignature(opts: {
  payload: string;
  header: string | null;
  secret: string;
  nowSec: number;
  toleranceSec?: number;
}): Promise<SignatureResult> {
  const { payload, header, secret, nowSec } = opts;
  const tolerance = opts.toleranceSec ?? DEFAULT_TOLERANCE_SEC;
  if (!header) return { ok: false, reason: "no_header" };
  const { timestamp, v1 } = parseSignatureHeader(header);
  if (timestamp === null || v1.length === 0) return { ok: false, reason: "malformed_header" };
  if (Math.abs(nowSec - timestamp) > tolerance) {
    return { ok: false, reason: "timestamp_out_of_tolerance", timestamp };
  }
  const expected = await hmacSha256Hex(secret, `${timestamp}.${payload}`);
  // Check every candidate so the time taken does not depend on which one matched.
  let matched = false;
  for (const candidate of v1) matched = timingSafeEqualHex(expected, candidate) || matched;
  return matched ? { ok: true, timestamp } : { ok: false, reason: "no_match", timestamp };
}

/** Builds a valid header: used by the tests and by the fake provider's self-check. */
export async function signForTest(payload: string, secret: string, timestamp: number): Promise<string> {
  return `t=${timestamp},v1=${await hmacSha256Hex(secret, `${timestamp}.${payload}`)}`;
}
