// bb2dash :: scripts/ai-box-keygen.test.mjs
//
//   node --test scripts/ai-box-keygen.test.mjs
//
// The pair the script writes must be one that libsodium's crypto_box_seal accepts: sealed to the public
// half, opened with the private half. libsodium is loaded from the workspace package (installed there for
// the runner); the test skips that one check when it is not installed.

import { test } from "node:test";
import assert from "node:assert/strict";
import { existsSync } from "node:fs";
import { fileURLToPath, pathToFileURL } from "node:url";

import { addKeyVersion, newBoxKeyPair, parseArgs } from "./ai-box-keygen.mjs";

const SODIUM = fileURLToPath(new URL("../workspace/node_modules/libsodium-wrappers/dist/modules-esm/libsodium-wrappers.mjs", import.meta.url));

test("a new pair is two 32-byte keys in standard base64", () => {
  const pair = newBoxKeyPair();
  assert.equal(Buffer.from(pair.public, "base64").length, 32);
  assert.equal(Buffer.from(pair.private, "base64").length, 32);
  assert.notEqual(pair.public, pair.private);
});

test("libsodium seals to the public half and opens with the private half", { skip: !existsSync(SODIUM) }, async () => {
  const sodium = (await import(pathToFileURL(SODIUM).href)).default;
  await sodium.ready;
  const pair = newBoxKeyPair();
  const pub = new Uint8Array(Buffer.from(pair.public, "base64"));
  const priv = new Uint8Array(Buffer.from(pair.private, "base64"));
  assert.deepEqual(sodium.crypto_scalarmult_base(priv), pub);
  const sealed = sodium.crypto_box_seal(new TextEncoder().encode("sk-ant-test"), pub);
  assert.equal(new TextDecoder().decode(sodium.crypto_box_seal_open(sealed, pub, priv)), "sk-ant-test");
});

test("versions accumulate, never replace, and one file holds one kind", () => {
  const first = addKeyVersion("", "ai-v1");
  const second = addKeyVersion(first.text, "ai-v2");
  const keys = JSON.parse(second.text);
  assert.deepEqual(Object.keys(keys), ["ai-v1", "ai-v2"]);
  assert.equal(keys["ai-v2"].public, second.publicKey);
  assert.throws(() => addKeyVersion(second.text, "ai-v1"), /already in the file/);
  assert.throws(() => addKeyVersion(second.text, "bb-v1"), /one kind of key/);
  assert.throws(() => addKeyVersion("", "ai-1"), /must look like/);
  assert.throws(() => addKeyVersion("[]", "ai-v1"), /not a JSON object/);
});

test("arguments: both --id and --out are required", () => {
  assert.deepEqual(parseArgs(["--id", "ai-v1", "--out", "x"]), { id: "ai-v1", out: "x" });
  assert.throws(() => parseArgs(["--id", "ai-v1"]), /usage/);
  assert.throws(() => parseArgs(["--key", "x"]), /unknown argument/);
});
