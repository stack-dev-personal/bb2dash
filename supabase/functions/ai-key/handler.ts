// bb2dash :: edge function `ai-key` — the logic, free of Deno so `node --test` runs it.
//
// Phase 30. A signed-in user saves their own Anthropic API key ("bring your own key"):
//
//   POST { key: "sk-ant-..." }   with the user's own bearer (verify_jwt on)
//   -> 200 { status: "valid" | "unverified", hint: "a1B2" }
//      400 { error, code: "bad_body" | "bad_key_shape" }
//      401 { error, code: "not_signed_in" }
//      422 { error, code: "key_rejected" }     Anthropic refused the key: nothing is stored
//      503 { error, code: "not_configured" }   the function has no recipient key
//
// What happens to the key, in order: its shape is checked; it is tried once against Anthropic's free
// `GET /v1/models` (no tokens spent); a refused key (401/403) is not stored; any other failure stores it as
// 'unverified' (the runner marks it invalid on its first 401). Then it is sealed (libsodium crypto_box_seal,
// `_shared/sealed.ts`) to the Workspace runner's PUBLIC key, bound inside to this owner and kind, and
// stored by `user_secret_store` (migration 260), which revokes the owner's previous key. This function
// holds no key that can open what it sealed; the plaintext exists only in this request's memory. The key is
// never logged and never returned; the reply carries its last four characters at most.
//
// The owner is the caller's verified JWT (`auth.getUser`), never a body field (tenancy contract v1, s4).

import { hintOf, sealSecret, toByteaHex, type SodiumLike } from "../_shared/sealed.ts";

/** An Anthropic API key as the Console issues them: sk-ant-<kind><nn>-<body>. Loose on purpose. */
export const KEY_SHAPE = /^sk-ant-[A-Za-z0-9_-]{20,256}$/;
export const MAX_BODY_KEY_CHARS = 300;

export type KeyCheck = "valid" | "rejected" | "unknown";

export interface AiKeyDeps {
  readonly sodium: SodiumLike;
  /** The runner's public key (32 bytes) and its id ('ai-v1'), from the function's env. Null: not configured. */
  readonly recipient: { readonly keyId: string; readonly publicKey: Uint8Array } | null;
  /** The caller's user id from their bearer, or null when it is not a signed-in user. */
  readonly userIdFor: (authorization: string | undefined) => Promise<string | null>;
  /** One free call to Anthropic with this key. */
  readonly checkKey: (key: string) => Promise<KeyCheck>;
  /** `user_secret_store` as service_role; returns the new row's id. */
  readonly store: (args: {
    p_owner: string;
    p_kind: "anthropic_api_key";
    p_key_id: string;
    p_ciphertext: string;
    p_hint: string | null;
    p_status: "valid" | "unverified";
  }) => Promise<string>;
  /** One line per request, ids and outcomes only. */
  readonly log: (fields: Record<string, unknown>) => void;
}

export interface AiKeyResult {
  readonly status: number;
  readonly body: Record<string, unknown>;
}

const fail = (status: number, code: string, error: string): AiKeyResult => ({ status, body: { error, code } });

export async function handleAiKey(
  input: { body: unknown; authorization: string | undefined },
  deps: AiKeyDeps,
): Promise<AiKeyResult> {
  if (deps.recipient === null) return fail(503, "not_configured", "keys cannot be saved right now");
  const owner = await deps.userIdFor(input.authorization);
  if (owner === null) return fail(401, "not_signed_in", "sign in first");

  const raw = typeof input.body === "object" && input.body !== null ? (input.body as Record<string, unknown>).key : undefined;
  if (typeof raw !== "string" || raw.length > MAX_BODY_KEY_CHARS) return fail(400, "bad_body", "send { key }");
  const key = raw.trim();
  if (!KEY_SHAPE.test(key)) {
    return fail(400, "bad_key_shape", "that does not look like an Anthropic API key (it starts with sk-ant-)");
  }

  const check = await deps.checkKey(key);
  if (check === "rejected") {
    deps.log({ owner, outcome: "key_rejected" });
    return fail(422, "key_rejected", "Anthropic did not accept that key");
  }
  const status = check === "valid" ? "valid" : "unverified";
  const box = sealSecret(deps.sodium, deps.recipient.publicKey, { v: 1, owner, kind: "anthropic_api_key", secret: key });
  const hint = hintOf("anthropic_api_key", key);
  const id = await deps.store({
    p_owner: owner,
    p_kind: "anthropic_api_key",
    p_key_id: deps.recipient.keyId,
    p_ciphertext: toByteaHex(box),
    p_hint: hint,
    p_status: status,
  });
  deps.log({ owner, outcome: "stored", status, secret_id: id, key_id: deps.recipient.keyId });
  return { status: 200, body: { status, hint } };
}

/** Anthropic's answer to the key check, as a KeyCheck: 200 valid, 401/403 rejected, anything else unknown. */
export function keyCheckOf(httpStatus: number | null): KeyCheck {
  if (httpStatus === 200) return "valid";
  if (httpStatus === 401 || httpStatus === 403) return "rejected";
  return "unknown";
}
