// @vitest-environment node
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import sodium from 'libsodium-wrappers';
import { describe, expect, it } from 'vitest';
import { openSecret } from '@/lib/sealed';
import { hexToBytes, netidHint, normaliseNetid, sealPassword, toByteaHex } from '@/lib/seal-credential';

const OWNER = '00000000-0000-4000-8000-0000000000f1';

describe('sealing a Blackboard password in the browser', () => {
  it('only the worker key opens it, and the payload names the owner, kind and NetID', async () => {
    await sodium.ready;
    const worker = sodium.crypto_box_keypair();
    const hex = toByteaHex(worker.publicKey);
    const box = await sealPassword(hexToBytes(hex), { owner: OWNER, netid: 'fakestu1', password: 'pw-canary' });
    expect(Buffer.from(box).includes(Buffer.from('pw-canary'))).toBe(false);
    const payload = openSecret(sodium, worker, box, { owner: OWNER, kind: 'blackboard_password' });
    expect(payload.secret).toBe('pw-canary');
    expect(payload.netid).toBe('fakestu1');
    const other = sodium.crypto_box_keypair();
    expect(() => openSecret(sodium, other, box, { owner: OWNER, kind: 'blackboard_password' })).toThrow(/does not open/);
  });

  it('NetID helpers', () => {
    expect(normaliseNetid(' EmStacho@syr.edu ')).toBe('emstacho');
    expect(normaliseNetid('a b')).toBeNull();
    expect(netidHint('emstacho')).toBe('em***');
    expect(() => hexToBytes('\\x00')).toThrow();
  });

  it('web/src/lib/sealed.ts is byte-identical to supabase/functions/_shared/sealed.ts', () => {
    const here = fileURLToPath(new URL('.', import.meta.url));
    const a = readFileSync(`${here}../src/lib/sealed.ts`);
    const b = readFileSync(`${here}../../supabase/functions/_shared/sealed.ts`);
    expect(a.equals(b)).toBe(true);
  });
});
