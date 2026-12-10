#!/usr/bin/env node
// bb2dash :: scripts/connect-key-sql.mjs  (Phase 29)
// Prints the SQL that registers the sign-in worker's public key in bb_credential_keys (250), from the key
// file that scripts/ai-box-keygen.mjs made. Stack runs it on his own machine, by hand, once per key version:
//
//   node scripts/ai-box-keygen.mjs --id bb-v1 --out C:/Users/stack/.bb2dash-secrets/bb_cred_private_key
//   node scripts/connect-key-sql.mjs --file C:/Users/stack/.bb2dash-secrets/bb_cred_private_key --id bb-v1
//
// and runs the printed statements on the database (Supabase SQL editor, or execute_sql from a Claude Code
// session). Browsers then seal new passwords to this key; the `connect` worker refuses to start if its
// file and this row disagree (connect_key_fingerprints, 251).
//
// It reads the private half only to check that the stored public half belongs to it (an X25519 public
// key derived from the private one with node:crypto), and prints the public half alone. Nothing secret
// reaches stdout. Making a new version active deactivates the old one in the same statement, so a
// rotation is: keygen --id bb-v2 (the file keeps bb-v1, so boxes sealed to it still open), run this with
// --id bb-v2, restart `connect`; once every stored password has been re-sealed or expired, drop bb-v1.

import { createPrivateKey, createPublicKey } from "node:crypto";
import { readFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

export const BB_KEY_ID = /^bb-v[0-9]{1,4}$/;

/** The public key of one version in the key file, checked against its private key. Base64, 32 bytes. */
export function publicKeyFor(fileText, keyId) {
  if (!BB_KEY_ID.test(keyId)) throw new Error("connect-key-sql: --id must look like bb-v1");
  const keys = JSON.parse(fileText);
  const pair = keys?.[keyId];
  if (!pair || typeof pair.public !== "string" || typeof pair.private !== "string") {
    throw new Error(`connect-key-sql: ${keyId} is not in the file`);
  }
  const pub = Buffer.from(pair.public, "base64");
  const priv = Buffer.from(pair.private, "base64");
  if (pub.length !== 32 || priv.length !== 32) throw new Error("connect-key-sql: keys must be 32 bytes");
  const derived = createPublicKey(
    createPrivateKey({ key: { kty: "OKP", crv: "X25519", d: priv.toString("base64url"), x: pub.toString("base64url") }, format: "jwk" }),
  ).export({ format: "jwk" }).x;
  if (Buffer.from(derived, "base64url").compare(pub) !== 0) {
    throw new Error(`connect-key-sql: ${keyId}'s public key does not belong to its private key`);
  }
  return pub.toString("base64");
}

/** The statements: deactivate the current key, insert this one as active. Idempotent for the same key. */
export function registerSql(keyId, publicKeyB64) {
  if (!BB_KEY_ID.test(keyId)) throw new Error("connect-key-sql: bad key id");
  if (!/^[A-Za-z0-9+/]{43}=$/.test(publicKeyB64)) throw new Error("connect-key-sql: bad public key");
  return [
    "begin;",
    `update public.bb_credential_keys set active = false where active and key_id <> '${keyId}';`,
    `insert into public.bb_credential_keys (key_id, public_key, active)`,
    `values ('${keyId}', decode('${publicKeyB64}', 'base64'), true)`,
    `on conflict (key_id) do update set active = true`,
    `  where public.bb_credential_keys.public_key = excluded.public_key;`,
    `select key_id, fingerprint, active from public.bb_credential_keys order by key_id;`,
    "commit;",
    "",
  ].join("\n");
}

function main() {
  const args = { file: null, id: null };
  const argv = process.argv.slice(2);
  for (let i = 0; i < argv.length; i += 1) {
    if (argv[i] === "--file") args.file = argv[++i] ?? null;
    else if (argv[i] === "--id") args.id = argv[++i] ?? null;
    else throw new Error(`connect-key-sql: unknown argument ${argv[i]}`);
  }
  if (!args.file || !args.id) throw new Error("usage: node scripts/connect-key-sql.mjs --file <SECRETS_DIR>/bb_cred_private_key --id bb-v1");
  process.stdout.write(registerSql(args.id, publicKeyFor(readFileSync(args.file, "utf8"), args.id)));
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? "").href) {
  try { main(); } catch (err) { process.stderr.write(`${err.message}\n`); process.exit(1); }
}
