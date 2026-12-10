// bb2dash :: edge function `ai-key` (Phase 30)
// A signed-in user saves their own Anthropic API key; see handler.ts for the contract and the key's path.
//
// verify_jwt ON: the gateway refuses a call without a valid JWT, and the handler then reads the user from
// that same bearer with auth.getUser. Revoking a key, choosing a mode and reading usage need no function:
// the browser calls user_secret_revoke, ai_settings_set_mode and ai_usage_month (260-262) under its own JWT.
//
// Env (function secrets):
//   AI_BOX_PUBLIC_KEY   base64 of the Workspace runner's X25519 public key (scripts/ai-box-keygen.mjs);
//                       a public key, but kept with the secrets so it is set in one place.
//   AI_BOX_KEY_ID       its id, 'ai-v1'.
//   SUPABASE_URL, SUPABASE_ANON_KEY, SUPABASE_SERVICE_ROLE_KEY   provided by the platform.
// The service key is used for one call only, user_secret_store, which service_role alone may execute.

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "jsr:@supabase/supabase-js@2";
import Anthropic from "npm:@anthropic-ai/sdk@1.19.0";
import sodium from "npm:libsodium-wrappers@0.8.4";

import { fromBase64, keyIdFitsKind, X25519_KEY_BYTES } from "../_shared/sealed.ts";
import { handleAiKey, keyCheckOf, type KeyCheck } from "./handler.ts";

const JSON_HEADERS = {
  "Content-Type": "application/json",
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: JSON_HEADERS });

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const service = createClient(SUPABASE_URL, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false, autoRefreshToken: false },
});

function recipientFromEnv(): { keyId: string; publicKey: Uint8Array } | null {
  const keyId = Deno.env.get("AI_BOX_KEY_ID") ?? "";
  const encoded = Deno.env.get("AI_BOX_PUBLIC_KEY") ?? "";
  if (!keyIdFitsKind(keyId, "anthropic_api_key") || encoded === "") return null;
  try {
    const publicKey = fromBase64(encoded);
    return publicKey.length === X25519_KEY_BYTES ? { keyId, publicKey } : null;
  } catch {
    return null;
  }
}

async function userIdFor(authorization: string | undefined): Promise<string | null> {
  const token = authorization?.replace(/^Bearer\s+/i, "") ?? "";
  if (token === "") return null;
  const { data, error } = await service.auth.getUser(token);
  return error || !data.user ? null : data.user.id;
}

async function checkKey(key: string): Promise<KeyCheck> {
  // GET /v1/models costs nothing and needs only a working key. No retries: one answer is enough.
  // The base URL is named, so no function secret can send a user's key anywhere else.
  const client = new Anthropic({ apiKey: key, baseURL: "https://api.anthropic.com", maxRetries: 0, timeout: 10_000 });
  try {
    await client.models.list({ limit: 1 });
    return keyCheckOf(200);
  } catch (error) {
    if (error instanceof Anthropic.APIError && typeof error.status === "number") return keyCheckOf(error.status);
    return keyCheckOf(null);
  }
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: JSON_HEADERS });
  if (req.method !== "POST") return json({ error: "method not allowed; POST a JSON body" }, 405);
  let body: unknown;
  try {
    body = await req.json();
  } catch {
    return json({ error: "request body must be JSON", code: "bad_body" }, 400);
  }
  await sodium.ready;
  const result = await handleAiKey(
    { body, authorization: req.headers.get("authorization") ?? undefined },
    {
      sodium,
      recipient: recipientFromEnv(),
      userIdFor,
      checkKey,
      store: async (args) => {
        const { data, error } = await service.rpc("user_secret_store", args);
        if (error) throw new Error(`user_secret_store: ${error.code ?? ""} ${error.message}`);
        return String(data);
      },
      log: (fields) => console.log("ai-key", fields),
    },
  ).catch((error: unknown) => {
    // The message names the database call, never the key (the key is in no error this code builds).
    console.log("ai-key", { outcome: "error", message: String((error as Error)?.message ?? error).slice(0, 200) });
    return { status: 500, body: { error: "the key could not be saved", code: "store_failed" } };
  });
  return json(result.body, result.status);
});
