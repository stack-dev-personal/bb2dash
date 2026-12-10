#!/usr/bin/env node
// bb2dash :: scripts/ai-box-keygen.mjs
// Makes a sealed-box key pair for the one scheme of migration 260 ('x25519-sealed'), Phase 30.
// Stack runs it on his own machine, by hand, once per key version:
//
//   node scripts/ai-box-keygen.mjs --id ai-v1 --out C:/Users/stack/.bb2dash-secrets/workspace_ai_box_keys
//
// It adds the new pair to the JSON file named by --out (creating it, or keeping the versions already
// in it, so that keys sealed to an older version still open during a rotation) and prints two lines,
// nothing secret:
//
//   AI_BOX_KEY_ID=ai-v1
//   AI_BOX_PUBLIC_KEY=<base64, 32 bytes>
//
// Those two go to the `ai-key` edge function's secrets (`supabase secrets set ...`). The private half
// never reaches stdout, a log or the repo: it exists only in the --out file, which the `workspace`
// container mounts as /run/secrets/workspace_ai_box_keys. The same tool makes Phase 29's sign-in worker
// (container `connect`) pair under a 'bb-v<n>' id; each worker's file holds only its own ids.
//
// WHY NODE'S CRYPTO AND NOT LIBSODIUM. crypto_box_seal (libsodium) uses plain X25519 keys: 32 raw
// bytes each. Node's generateKeyPairSync('x25519') exported as JWK gives exactly those bytes ('x' is
// the public key, 'd' the private scalar), so the script needs no dependency. The test seals with the
// real libsodium to this public key and opens with this private key to prove the two agree.

import { generateKeyPairSync } from "node:crypto";
import { existsSync, readFileSync, writeFileSync, chmodSync } from "node:fs";
import { pathToFileURL } from "node:url";

export const KEY_ID_SHAPE = /^(ai|bb)-v[0-9]{1,4}$/;

const fromBase64url = (text) => Buffer.from(text, "base64url");

/** One fresh X25519 pair as standard base64 of the raw 32 bytes, the form `parseBoxKeys` reads. */
export function newBoxKeyPair() {
  const { publicKey, privateKey } = generateKeyPairSync("x25519");
  const pub = fromBase64url(publicKey.export({ format: "jwk" }).x);
  const priv = fromBase64url(privateKey.export({ format: "jwk" }).d);
  if (pub.length !== 32 || priv.length !== 32) throw new Error("keygen: X25519 keys are not 32 bytes");
  return { public: pub.toString("base64"), private: priv.toString("base64") };
}

/** Adds `keyId` to the existing file text (or to an empty object). Refuses to replace a version. */
export function addKeyVersion(existingText, keyId, pair = newBoxKeyPair()) {
  if (!KEY_ID_SHAPE.test(keyId)) throw new Error("keygen: --id must look like ai-v1 or bb-v1");
  const keys = existingText && existingText.trim() !== "" ? JSON.parse(existingText) : {};
  if (typeof keys !== "object" || keys === null || Array.isArray(keys)) throw new Error("keygen: the --out file is not a JSON object");
  if (Object.hasOwn(keys, keyId)) throw new Error(`keygen: ${keyId} is already in the file; pick the next version`);
  const prefix = keyId.slice(0, 2);
  for (const id of Object.keys(keys)) {
    if (!id.startsWith(`${prefix}-`)) throw new Error(`keygen: the file holds ${id}; one worker's file holds one kind of key`);
  }
  keys[keyId] = pair;
  return { text: `${JSON.stringify(keys, null, 2)}\n`, publicKey: pair.public };
}

export function parseArgs(argv) {
  const args = { id: null, out: null };
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i] === "--id") args.id = argv[++i] ?? null;
    else if (argv[i] === "--out") args.out = argv[++i] ?? null;
    else throw new Error(`keygen: unknown argument ${argv[i]}`);
  }
  if (!args.id || !args.out) throw new Error("usage: node scripts/ai-box-keygen.mjs --id ai-v1 --out <SECRETS_DIR>/workspace_ai_box_keys");
  return args;
}

function main() {
  const { id, out } = parseArgs(process.argv.slice(2));
  const existing = existsSync(out) ? readFileSync(out, "utf8") : "";
  const { text, publicKey } = addKeyVersion(existing, id);
  writeFileSync(out, text, { mode: 0o600 });
  try { chmodSync(out, 0o600); } catch { /* Windows: NTFS ACLs of SECRETS_DIR apply */ }
  const env = id.startsWith("ai-") ? "AI_BOX" : "BB_BOX";
  process.stdout.write(`${env}_KEY_ID=${id}\n${env}_PUBLIC_KEY=${publicKey}\n`);
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) {
  try { main(); } catch (err) { process.stderr.write(`${err.message}\n`); process.exit(1); }
}
