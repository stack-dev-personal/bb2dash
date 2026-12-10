// node --test scripts/connect-key-sql.test.mjs
import assert from "node:assert/strict";
import { generateKeyPairSync } from "node:crypto";
import { test } from "node:test";

import { publicKeyFor, registerSql } from "./connect-key-sql.mjs";

function pair() {
  const { publicKey, privateKey } = generateKeyPairSync("x25519");
  const b = (s) => Buffer.from(s, "base64url").toString("base64");
  return { public: b(publicKey.export({ format: "jwk" }).x), private: b(privateKey.export({ format: "jwk" }).d) };
}

test("prints the checked public key and never the private one", () => {
  const p = pair();
  const file = JSON.stringify({ "bb-v1": p });
  assert.equal(publicKeyFor(file, "bb-v1"), p.public);
  const sql = registerSql("bb-v1", publicKeyFor(file, "bb-v1"));
  assert.match(sql, /insert into public\.bb_credential_keys/);
  assert.ok(sql.includes(p.public));
  assert.ok(!sql.includes(p.private));
});

test("refuses a public key that is not the private key's, a missing id, and a bad id", () => {
  const a = pair();
  const b = pair();
  assert.throws(() => publicKeyFor(JSON.stringify({ "bb-v1": { public: b.public, private: a.private } }), "bb-v1"), /does not belong/);
  assert.throws(() => publicKeyFor(JSON.stringify({ "bb-v1": a }), "bb-v2"), /not in the file/);
  assert.throws(() => publicKeyFor(JSON.stringify({ "ai-v1": a }), "ai-v1"), /bb-v1/);
  assert.throws(() => registerSql("bb-v1", "x'); drop table x; --"), /bad public key/);
});
