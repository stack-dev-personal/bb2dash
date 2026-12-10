/**
 * Opening a sealed Blackboard password, and the worker's key pairs.
 *
 * The format is Phase 30's shared module (`supabase/functions/_shared/sealed.ts`, a byte-identical copy in
 * `./shared/sealed.ts`, checked by test/sealed.test.ts). The scheme (agreed with Phase 30, migration 260): libsodium `crypto_box_seal` (X25519 +
 * XSalsa20-Poly1305) to the worker's public key, sealed in the student's browser. The plaintext is JSON
 * `{"v":1,"owner":"<uuid>","kind":"blackboard_password","secret":"<password>","netid":"<netid>"}`; extra
 * fields are allowed. The worker refuses a payload whose owner or kind is not the job's, so a ciphertext
 * copied onto another student's row opens to nothing usable.
 *
 * Private keys come from one file secret (`bb_cred_private_key`), written by Phase 30's
 * `scripts/ai-box-keygen.mjs --id bb-v1`. The public key is derived and checked against the file's; the fingerprint (first 16 hex of SHA-256 over the public key) must match
 * the database's `bb_credential_keys.fingerprint`, which the worker checks before it opens anything.
 */

import { createHash } from 'node:crypto';

import sodium from 'libsodium-wrappers';

import type { Credential } from './driver.js';
import { openSecret, sealSecret, SealedSecretError, type SealedErrorReason, type SealedPayload } from './shared/sealed.js';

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

/**
 * Parses the key file, in the format of Phase 30's `scripts/ai-box-keygen.mjs --id bb-v1 --out <file>`:
 * a JSON object `{ "bb-v1": { "public": "<base64>", "private": "<base64>" }, ... }`. The public key is
 * derived from the private one and must equal the stored one. Only `bb-v<n>` ids are accepted: this
 * worker never holds the Workspace's AI key. No error message carries key material.
 */
export async function loadKeyPairs(text: string): Promise<Map<string, KeyPair>> {
  await sodium.ready;
  let parsed: unknown;
  try {
    parsed = JSON.parse(text.replace(/^\uFEFF/, ''));
  } catch {
    throw new SealedError('key file is not JSON');
  }
  if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) throw new SealedError('key file is not a JSON object');
  const pairs = new Map<string, KeyPair>();
  for (const [keyId, entry] of Object.entries(parsed as Record<string, unknown>)) {
    if (!/^bb-v[0-9]{1,4}$/.test(keyId)) throw new SealedError(`key file holds ${keyId}; this worker takes only bb-v<n> keys`);
    const e = entry as { public?: unknown; private?: unknown } | null;
    if (!e || typeof e.private !== 'string' || typeof e.public !== 'string') {
      throw new SealedError(`key file entry ${keyId} is not { public, private }`);
    }
    const privateKey = new Uint8Array(Buffer.from(e.private, 'base64'));
    if (privateKey.length !== sodium.crypto_box_SECRETKEYBYTES) {
      throw new SealedError(`key file entry ${keyId}: the key is not ${sodium.crypto_box_SECRETKEYBYTES} bytes`);
    }
    const publicKey = sodium.crypto_scalarmult_base(privateKey);
    if (Buffer.from(publicKey).toString('base64') !== e.public) {
      throw new SealedError(`key file entry ${keyId}: the public key does not belong to the private key`);
    }
    pairs.set(keyId, { keyId, publicKey, privateKey, fingerprint: fingerprintOf(publicKey) });
  }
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
  return sealSecret(sodium, publicKey, { v: 1, owner: payload.owner, kind: 'blackboard_password', secret: payload.password, netid: payload.netid });
}

const NETID = /^[a-z0-9]{2,32}$/;

/**
 * Opens one sealed password for `owner` through the shared module (Phase 30's `_shared/sealed.ts`, copied
 * byte for byte to `./shared/sealed.ts`). Every failure is a fixed message naming the check, never the
 * plaintext.
 */
export async function openPassword(
  ciphertext: Uint8Array,
  pair: KeyPair,
  expected: { owner: string },
): Promise<Credential> {
  await sodium.ready;
  let p: SealedPayload;
  try {
    p = openSecret(sodium, pair, ciphertext, { owner: expected.owner, kind: 'blackboard_password' });
  } catch (error) {
    const reason = error instanceof SealedSecretError ? error.reason : 'open_failed';
    throw new SealedError(REASON_TEXT[reason]);
  }
  if (p.secret.length > 256) throw new SealedError('the sealed password is empty or too long');
  if (typeof p.netid !== 'string' || !NETID.test(p.netid)) throw new SealedError('the sealed NetID is malformed');
  const cred = { netid: p.netid, password: p.secret };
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

const REASON_TEXT: Record<SealedErrorReason, string> = {
  bad_key: 'the worker key is not a 32-byte X25519 key',
  bad_payload: 'the sealed password is empty or too long',
  too_large: 'the sealed password is too large',
  open_failed: 'the sealed password did not open with this key',
  not_json: 'the sealed password is not JSON',
  wrong_version: 'the sealed password has an unknown version',
  owner_mismatch: 'the sealed password belongs to another user',
  kind_mismatch: 'the sealed secret is not a Blackboard password',
};
