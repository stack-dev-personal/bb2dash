/**
 * Opening a sealed Blackboard password, and the worker's key pairs.
 *
 * The scheme (agreed with Phase 30, migration 260): libsodium `crypto_box_seal` (X25519 +
 * XSalsa20-Poly1305) to the worker's public key, sealed in the student's browser. The plaintext is JSON
 * `{"v":1,"owner":"<uuid>","kind":"blackboard_password","secret":"<password>","netid":"<netid>"}`; extra
 * fields are allowed. The worker refuses a payload whose owner or kind is not the job's, so a ciphertext
 * copied onto another student's row opens to nothing usable.
 *
 * Private keys come from one file secret (`bb_cred_private_key`), one line per key:
 * `<key_id> <base64 32-byte X25519 secret key>`. The public key is derived, never read, so the file
 * cannot disagree with itself; the fingerprint (first 16 hex of SHA-256 over the public key) must match
 * the database's `bb_credential_keys.fingerprint`, which the worker checks before it opens anything.
 */

import { createHash } from 'node:crypto';

import sodium from 'libsodium-wrappers';

import type { Credential } from './driver.js';

export interface KeyPair {
  keyId: string;
  publicKey: Uint8Array;
  privateKey: Uint8Array;
  fingerprint: string;
}

export class SealedError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'SealedError';
  }
}

export function fingerprintOf(publicKey: Uint8Array): string {
  return createHash('sha256').update(publicKey).digest('hex').slice(0, 16);
}

/** Parses the key file. Any malformed line fails the whole file, naming the line number, never its text. */
export async function loadKeyPairs(text: string): Promise<Map<string, KeyPair>> {
  await sodium.ready;
  const pairs = new Map<string, KeyPair>();
  const lines = text.replace(/^﻿/, '').split(/\r?\n/);
  lines.forEach((raw, i) => {
    const line = raw.trim();
    if (line === '' || line.startsWith('#')) return;
    const m = /^(bb-v[0-9]{1,4})\s+([A-Za-z0-9+/=]+)$/.exec(line);
    if (!m?.[1] || !m[2]) throw new SealedError(`key file line ${i + 1} is not "<key_id> <base64 key>"`);
    const privateKey = new Uint8Array(Buffer.from(m[2], 'base64'));
    if (privateKey.length !== sodium.crypto_box_SECRETKEYBYTES) {
      throw new SealedError(`key file line ${i + 1}: the key is not ${sodium.crypto_box_SECRETKEYBYTES} bytes`);
    }
    const publicKey = sodium.crypto_scalarmult_base(privateKey);
    pairs.set(m[1], { keyId: m[1], publicKey, privateKey, fingerprint: fingerprintOf(publicKey) });
  });
  if (pairs.size === 0) throw new SealedError('key file holds no key');
  return pairs;
}

/** A fresh key pair: for `scripts`/setup and tests. */
export async function generateKeyPair(keyId: string): Promise<KeyPair> {
  await sodium.ready;
  const kp = sodium.crypto_box_keypair();
  return { keyId, publicKey: kp.publicKey, privateKey: kp.privateKey, fingerprint: fingerprintOf(kp.publicKey) };
}

/** Seals a payload the way the browser does (tests, and the seeded fake student). */
export async function sealPassword(
  publicKey: Uint8Array,
  payload: { owner: string; netid: string; password: string },
): Promise<Uint8Array> {
  await sodium.ready;
  const json = JSON.stringify({ v: 1, owner: payload.owner, kind: 'blackboard_password', secret: payload.password, netid: payload.netid });
  return sodium.crypto_box_seal(sodium.from_string(json), publicKey);
}

const NETID = /^[a-z0-9]{2,32}$/;

/**
 * Opens one sealed password for `owner`. Every failure is one fixed message: nothing about the
 * plaintext, and no hint of which check failed beyond its name.
 */
export async function openPassword(
  ciphertext: Uint8Array,
  pair: KeyPair,
  expected: { owner: string },
): Promise<Credential> {
  await sodium.ready;
  let plain: Uint8Array;
  try {
    plain = sodium.crypto_box_seal_open(ciphertext, pair.publicKey, pair.privateKey);
  } catch {
    throw new SealedError('the sealed password did not open with this key');
  }
  let payload: unknown;
  try {
    payload = JSON.parse(Buffer.from(plain).toString('utf8'));
  } catch {
    throw new SealedError('the sealed password is not JSON');
  } finally {
    sodium.memzero(plain);
  }
  const p = payload as Record<string, unknown>;
  if (p.v !== 1) throw new SealedError('the sealed password has an unknown version');
  if (p.owner !== expected.owner) throw new SealedError('the sealed password belongs to another user');
  if (p.kind !== 'blackboard_password') throw new SealedError('the sealed secret is not a Blackboard password');
  if (typeof p.secret !== 'string' || p.secret.length === 0 || p.secret.length > 256) {
    throw new SealedError('the sealed password is empty or too long');
  }
  if (typeof p.netid !== 'string' || !NETID.test(p.netid)) throw new SealedError('the sealed NetID is malformed');
  const cred = { netid: p.netid, password: p.secret };
  // Drop the parsed object's references too; strings themselves cannot be zeroed in JS.
  p.secret = undefined;
  return {
    get netid() {
      return cred.netid;
    },
    get password() {
      return cred.password;
    },
    wipe() {
      cred.password = '';
      cred.netid = '';
    },
  };
}
