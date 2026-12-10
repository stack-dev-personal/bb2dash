// bb2dash :: ai-key: tests
//
//   node --test supabase/functions/ai-key/handler_test.ts      (Node 22+)
//   deno test --allow-read --allow-env supabase/functions/ai-key/handler_test.ts   (the function's runtime)
//
// Under Node it needs `npm ci` in workspace/ first: the round trip uses the real libsodium-wrappers from
// there. Under Deno it uses the same npm package and version index.ts imports. No database: the user
// lookup, the key check and the store are stand-ins. The keys are fake.

import { test } from "node:test";
import assert from "node:assert/strict";

import { openSecret, type SodiumLike } from "../_shared/sealed.ts";
import { handleAiKey, keyCheckOf, type AiKeyDeps, type KeyCheck } from "./handler.ts";

// Under Deno, the npm package index.ts imports; under Node, the workspace's copy by path (this folder has no
// node_modules of its own).
const sodiumModule = await import(
  "Deno" in globalThis
    ? "npm:libsodium-wrappers@0.8.4"
    : new URL("../../../workspace/node_modules/libsodium-wrappers/dist/modules-esm/libsodium-wrappers.mjs", import.meta.url).href
);
const sodium = sodiumModule.default as SodiumLike & {
  ready: Promise<void>;
  crypto_box_keypair(): { publicKey: Uint8Array; privateKey: Uint8Array };
};
await sodium.ready;

const OWNER = "00000000-0000-4000-8000-0000000000b1";
const OTHER = "00000000-0000-4000-8000-0000000000c1";
const KEY = "sk-ant-api03-FAKEFAKEFAKEFAKEFAKEFAKE-wxYZ";
const pair = sodium.crypto_box_keypair();

type Stored = Parameters<AiKeyDeps["store"]>[0];

function harness(check: KeyCheck = "valid", overrides: Partial<AiKeyDeps> = {}) {
  const stored: Stored[] = [];
  const logs: Record<string, unknown>[] = [];
  const checked: string[] = [];
  const deps: AiKeyDeps = {
    sodium,
    recipient: { keyId: "ai-v1", publicKey: pair.publicKey },
    userIdFor: async (authorization) => (authorization === "Bearer good" ? OWNER : null),
    checkKey: async (key) => {
      checked.push(key);
      return check;
    },
    store: async (args) => {
      stored.push(args);
      return "11111111-1111-4111-8111-111111111111";
    },
    log: (fields) => logs.push(fields),
    ...overrides,
  };
  return { deps, stored, logs, checked };
}

const hexToBytes = (hex: string): Uint8Array => Uint8Array.from(Buffer.from(hex.replace(/^\\x/, ""), "hex"));

test("a valid key is sealed for the caller, stored as valid, and only its last four characters come back", async () => {
  const h = harness("valid");
  // An owner in the body is ignored: the owner is the bearer's.
  const out = await handleAiKey({ body: { key: `  ${KEY}\n`, owner: OTHER }, authorization: "Bearer good" }, h.deps);
  assert.deepEqual(out, { status: 200, body: { status: "valid", hint: "wxYZ" } });
  assert.equal(h.stored.length, 1);
  const row = h.stored[0]!;
  assert.equal(row.p_owner, OWNER);
  assert.equal(row.p_kind, "anthropic_api_key");
  assert.equal(row.p_key_id, "ai-v1");
  assert.equal(row.p_status, "valid");
  assert.equal(row.p_hint, "wxYZ");
  assert.match(row.p_ciphertext, /^\\x[0-9a-f]+$/);
  assert.ok(!row.p_ciphertext.includes(Buffer.from(KEY).toString("hex")), "the key is not in the clear");
  // The runner's private key opens it, for this owner only.
  const opened = openSecret(sodium, pair, hexToBytes(row.p_ciphertext), { owner: OWNER, kind: "anthropic_api_key" });
  assert.equal(opened.secret, KEY);
  assert.throws(() => openSecret(sodium, pair, hexToBytes(row.p_ciphertext), { owner: OTHER, kind: "anthropic_api_key" }), /another owner/);
  assert.deepEqual(h.checked, [KEY]);
  assert.ok(!JSON.stringify(h.logs).includes(KEY), "the key is never logged");
  assert.ok(!JSON.stringify(out).includes(KEY.slice(0, -4)), "the key is never returned");
});

test("a key Anthropic refuses is not stored", async () => {
  const h = harness("rejected");
  const out = await handleAiKey({ body: { key: KEY }, authorization: "Bearer good" }, h.deps);
  assert.equal(out.status, 422);
  assert.equal(out.body.code, "key_rejected");
  assert.equal(h.stored.length, 0);
});

test("a key that could not be checked is stored as unverified", async () => {
  const h = harness("unknown");
  const out = await handleAiKey({ body: { key: KEY }, authorization: "Bearer good" }, h.deps);
  assert.deepEqual(out, { status: 200, body: { status: "unverified", hint: "wxYZ" } });
  assert.equal(h.stored[0]?.p_status, "unverified");
});

test("refusals before anything is checked or stored", async () => {
  const cases: Array<[unknown, string | undefined, Partial<AiKeyDeps>, number, string]> = [
    [{ key: KEY }, undefined, {}, 401, "not_signed_in"],
    [{ key: KEY }, "Bearer forged", {}, 401, "not_signed_in"],
    [{ nokey: true }, "Bearer good", {}, 400, "bad_body"],
    [{ key: "x".repeat(400) }, "Bearer good", {}, 400, "bad_body"],
    [{ key: "sk-proj-openai-style-key-000000000000" }, "Bearer good", {}, 400, "bad_key_shape"],
    [{ key: "sk-ant-short" }, "Bearer good", {}, 400, "bad_key_shape"],
    [{ key: KEY }, "Bearer good", { recipient: null }, 503, "not_configured"],
  ];
  for (const [body, authorization, overrides, status, code] of cases) {
    const h = harness("valid", overrides);
    const out = await handleAiKey({ body, authorization }, h.deps);
    assert.equal(out.status, status, `${code}`);
    assert.equal(out.body.code, code);
    assert.equal(h.stored.length, 0);
    assert.equal(h.checked.length, 0);
  }
});

test("Anthropic's status maps to the check", () => {
  assert.equal(keyCheckOf(200), "valid");
  assert.equal(keyCheckOf(401), "rejected");
  assert.equal(keyCheckOf(403), "rejected");
  assert.equal(keyCheckOf(429), "unknown");
  assert.equal(keyCheckOf(529), "unknown");
  assert.equal(keyCheckOf(null), "unknown");
});
