import sodium from 'libsodium-wrappers';
import { describe, expect, it } from 'vitest';

import { generateKeyPair, loadKeyPairs, openPassword, sealPassword } from '../src/sealed.js';

const OWNER = '00000000-0000-4000-8000-0000000000f1';
const OTHER = '00000000-0000-4000-8000-0000000000b1';

async function sealRaw(publicKey: Uint8Array, payload: unknown): Promise<Uint8Array> {
  await sodium.ready;
  return sodium.crypto_box_seal(sodium.from_string(typeof payload === 'string' ? payload : JSON.stringify(payload)), publicKey);
}

describe('sealed passwords', () => {
  it('round trip, and wipe empties the credential', async () => {
    const pair = await generateKeyPair('bb-v1');
    const box = await sealPassword(pair.publicKey, { owner: OWNER, netid: 'fakestu1', password: 'pw-1' });
    const cred = await openPassword(box, pair, { owner: OWNER });
    expect([cred.netid, cred.password]).toEqual(['fakestu1', 'pw-1']);
    cred.wipe();
    expect([cred.netid, cred.password]).toEqual(['', '']);
  });

  it('refuses another owner, another kind, another key, a bad version, junk, and a malformed NetID', async () => {
    const pair = await generateKeyPair('bb-v1');
    const other = await generateKeyPair('bb-v2');
    const good = { v: 1, owner: OWNER, kind: 'blackboard_password', secret: 'pw', netid: 'abc1' };
    const cases: [unknown, Uint8Array, RegExp][] = [
      [good, other.publicKey, /did not open/],
      [{ ...good, owner: OTHER }, pair.publicKey, /another user/],
      [{ ...good, kind: 'anthropic_api_key' }, pair.publicKey, /not a Blackboard password/],
      [{ ...good, v: 2 }, pair.publicKey, /unknown version/],
      ['not json', pair.publicKey, /not JSON/],
      [{ ...good, secret: '' }, pair.publicKey, /empty or too long/],
      [{ ...good, netid: 'abc1@syr.edu' }, pair.publicKey, /NetID is malformed/],
    ];
    for (const [payload, pk, msg] of cases) {
      const box = await sealRaw(pk, payload);
      const err = await openPassword(box, pair, { owner: OWNER }).catch((e: Error) => e);
      expect(err).toBeInstanceOf(Error);
      expect((err as Error).message).toMatch(msg);
      expect((err as Error).message).not.toContain('pw');
    }
  });

  it('accepts extra payload fields (agreed with Phase 30)', async () => {
    const pair = await generateKeyPair('bb-v1');
    const box = await sealRaw(pair.publicKey, { v: 1, owner: OWNER, kind: 'blackboard_password', secret: 'pw', netid: 'ab', note: 'x' });
    expect((await openPassword(box, pair, { owner: OWNER })).password).toBe('pw');
  });

  it('key file (ai-box-keygen.mjs format): derives and checks the public key, refuses ai- ids, never echoes a key', async () => {
    const pair = await generateKeyPair('bb-v1');
    const pub = Buffer.from(pair.publicKey).toString('base64');
    const priv = Buffer.from(pair.privateKey).toString('base64');
    const keys = await loadKeyPairs(`\uFEFF${JSON.stringify({ 'bb-v1': { public: pub, private: priv } }, null, 2)}\n`);
    expect(keys.get('bb-v1')?.fingerprint).toBe(pair.fingerprint);
    const other = await generateKeyPair('bb-v2');
    const mismatch = JSON.stringify({ 'bb-v1': { public: Buffer.from(other.publicKey).toString('base64'), private: priv } });
    await expect(loadKeyPairs(mismatch)).rejects.toThrow(/does not belong/);
    await expect(loadKeyPairs(JSON.stringify({ 'bb-v1': { public: pub, private: priv.slice(4) } }))).rejects.toThrow(/not 32 bytes/);
    const err = await loadKeyPairs(JSON.stringify({ 'ai-v1': { public: pub, private: priv } })).catch((e: Error) => e);
    expect((err as Error).message).toMatch(/only bb-v<n> keys/);
    expect((err as Error).message).not.toContain(priv);
    await expect(loadKeyPairs('bb-v1 abc')).rejects.toThrow(/not JSON/);
    await expect(loadKeyPairs('{}')).rejects.toThrow(/no key/);
  });
});

describe('the shared sealing module', () => {
  it('connect/src/shared/sealed.ts is byte-identical to supabase/functions/_shared/sealed.ts', async () => {
    const { readFileSync } = await import('node:fs');
    const here = new URL('.', import.meta.url).pathname;
    const a = readFileSync(`${here}../src/shared/sealed.ts`);
    const b = readFileSync(`${here}../../supabase/functions/_shared/sealed.ts`);
    expect(a.equals(b)).toBe(true);
  });
});
