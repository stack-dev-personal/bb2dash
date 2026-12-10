// bb2dash :: supabase/functions/_shared/sealed.ts
// The one sealing format of public.user_secrets (migration 260; Phase 30 and Phase 29, agreed 2026-12-10).
//
// A secret is sealed with libsodium's crypto_box_seal (X25519 + XSalsa20-Poly1305, an anonymous "sealed
// box") to the PUBLIC key of the one worker that uses it (key_id 'ai-v<n>': the Workspace runner;
// 'bb-v<n>': the sync worker). Only that worker's private key opens it, so the database, the edge functions,
// Vercel and the browser never can. The plaintext is JSON:
//
//   { "v": 1, "owner": "<auth.users id>", "kind": "<user_secrets.kind>", "secret": "<the secret>", ...extra }
//
// The opener refuses a payload whose owner or kind differs from the row it was read from (the sealed box
// has no associated data, so the binding lives inside), which makes a ciphertext copied onto another user's
// row useless. Extra fields are allowed and returned (Phase 29 adds "netid").
//
// DEPENDENCY-FREE ON PURPOSE. The caller passes its own libsodium (libsodium-wrappers, ISC licence,
// https://github.com/jedisct1/libsodium.js) after `await sodium.ready`, so this one file runs unchanged in
// Deno (edge functions: `npm:libsodium-wrappers`), Node 22 (the containers) and the browser. Byte-identical
// copies live where a build cannot reach this folder; each copy's test asserts it is identical to this file.

/** The two libsodium calls this module uses; libsodium-wrappers provides both. */
export interface SodiumLike {
  crypto_box_seal(message: Uint8Array, publicKey: Uint8Array): Uint8Array;
  crypto_box_seal_open(ciphertext: Uint8Array, publicKey: Uint8Array, privateKey: Uint8Array): Uint8Array;
}

export const SEALED_SCHEME = "x25519-sealed";
export const SEALED_VERSION = 1;
/** crypto_box_SEALBYTES: an ephemeral public key (32) and a MAC (16). */
export const SEAL_OVERHEAD_BYTES = 48;
/** user_secrets.ciphertext is at most 8192 bytes (260). */
export const CIPHERTEXT_MAX_BYTES = 8192;
export const X25519_KEY_BYTES = 32;

export const SECRET_KINDS = ["anthropic_api_key", "blackboard_password"] as const;
export type SecretKind = (typeof SECRET_KINDS)[number];

/** Each kind is sealed only to its own worker's keys (260's check user_secrets_key_for_kind). */
const KEY_PREFIX: Readonly<Record<SecretKind, string>> = {
  anthropic_api_key: "ai-v",
  blackboard_password: "bb-v",
};
const KEY_ID_SHAPE = /^[a-z]+-v[0-9]{1,4}$/;
const UUID_SHAPE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/;

export interface SealedPayload {
  readonly v: 1;
  readonly owner: string;
  readonly kind: SecretKind;
  readonly secret: string;
  readonly [extra: string]: unknown;
}

export type SealedErrorReason =
  | "bad_key"
  | "bad_payload"
  | "too_large"
  | "open_failed"
  | "not_json"
  | "wrong_version"
  | "owner_mismatch"
  | "kind_mismatch";

/** Every refusal of this module. The message never contains the secret. */
export class SealedSecretError extends Error {
  readonly reason: SealedErrorReason;
  constructor(reason: SealedErrorReason, message: string) {
    super(`sealed: ${message}`);
    this.name = "SealedSecretError";
    this.reason = reason;
  }
}

export function isSecretKind(value: unknown): value is SecretKind {
  return typeof value === "string" && (SECRET_KINDS as readonly string[]).includes(value);
}

/** True when `keyId` is a recipient key `kind` may be sealed to. */
export function keyIdFitsKind(keyId: string, kind: SecretKind): boolean {
  return KEY_ID_SHAPE.test(keyId) && keyId.startsWith(KEY_PREFIX[kind]);
}

/** What the settings page may show of a secret: its last four characters, for a key only. */
export function hintOf(kind: SecretKind, secret: string): string | null {
  if (kind !== "anthropic_api_key") return null;
  const chars = [...secret.trim()];
  return chars.length >= 8 ? chars.slice(-4).join("") : null;
}

function checkKey(key: Uint8Array, what: string): void {
  if (!(key instanceof Uint8Array) || key.length !== X25519_KEY_BYTES) {
    throw new SealedSecretError("bad_key", `the ${what} is not a 32-byte X25519 key`);
  }
}

/** Seal `payload` to `recipientPublicKey`. The caller builds the payload from a verified owner, never a body. */
export function sealSecret(sodium: SodiumLike, recipientPublicKey: Uint8Array, payload: SealedPayload): Uint8Array {
  checkKey(recipientPublicKey, "recipient public key");
  if (payload.v !== SEALED_VERSION || !UUID_SHAPE.test(payload.owner) || !isSecretKind(payload.kind)
      || typeof payload.secret !== "string" || payload.secret.length === 0) {
    throw new SealedSecretError("bad_payload", "the payload is not { v: 1, owner, kind, secret }");
  }
  const plaintext = new TextEncoder().encode(JSON.stringify(payload));
  if (plaintext.length + SEAL_OVERHEAD_BYTES > CIPHERTEXT_MAX_BYTES) {
    throw new SealedSecretError("too_large", "the payload is too large to store");
  }
  return sodium.crypto_box_seal(plaintext, recipientPublicKey);
}

/**
 * Open a sealed secret read from the row (owner, kind): refuses a box that does not open, a payload that is
 * not version 1, and one whose owner or kind is not the row's.
 */
export function openSecret(
  sodium: SodiumLike,
  keyPair: { readonly publicKey: Uint8Array; readonly privateKey: Uint8Array },
  ciphertext: Uint8Array,
  expected: { readonly owner: string; readonly kind: SecretKind },
): SealedPayload {
  checkKey(keyPair.publicKey, "public key");
  checkKey(keyPair.privateKey, "private key");
  if (ciphertext.length <= SEAL_OVERHEAD_BYTES || ciphertext.length > CIPHERTEXT_MAX_BYTES) {
    throw new SealedSecretError("open_failed", "the ciphertext has an impossible length");
  }
  let plaintext: Uint8Array;
  try {
    plaintext = sodium.crypto_box_seal_open(ciphertext, keyPair.publicKey, keyPair.privateKey);
  } catch {
    throw new SealedSecretError("open_failed", "the box does not open with this key");
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(plaintext));
  } catch {
    throw new SealedSecretError("not_json", "the opened payload is not JSON");
  }
  if (typeof parsed !== "object" || parsed === null || Array.isArray(parsed)) {
    throw new SealedSecretError("not_json", "the opened payload is not an object");
  }
  const p = parsed as Record<string, unknown>;
  if (p.v !== SEALED_VERSION) throw new SealedSecretError("wrong_version", "the payload is not version 1");
  if (p.owner !== expected.owner) throw new SealedSecretError("owner_mismatch", "the payload belongs to another owner");
  if (p.kind !== expected.kind) throw new SealedSecretError("kind_mismatch", "the payload is another kind of secret");
  if (typeof p.secret !== "string" || p.secret.length === 0) {
    throw new SealedSecretError("bad_payload", "the payload holds no secret");
  }
  return p as unknown as SealedPayload;
}

/** Standard base64 (with padding), as Postgres `encode(..., 'base64')` writes it, minus its line breaks. */
export function fromBase64(text: string): Uint8Array {
  const binary = atob(text.replace(/\s+/g, ""));
  const out = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) out[i] = binary.charCodeAt(i);
  return out;
}

export function toBase64(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary);
}

/** Postgres bytea hex input form (`\x...`), for a PostgREST insert or rpc argument. */
export function toByteaHex(bytes: Uint8Array): string {
  let hex = "\\x";
  for (const byte of bytes) hex += byte.toString(16).padStart(2, "0");
  return hex;
}
