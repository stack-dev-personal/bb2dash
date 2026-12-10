import { sealSecret } from './sealed';

/**
 * Sealing a Blackboard password in the browser (Phase 29, brief 129 §3a; scheme agreed with Phase 30, 260).
 *
 * libsodium `crypto_box_seal` to the sign-in worker's X25519 public key (`bb_credential_keys`, active
 * row): after this runs, only the worker's private key can open what is sent, not Vercel, not Supabase,
 * not anyone with the service key. The payload names its owner and kind; the worker refuses a mismatch.
 * The format is Phase 30's shared `sealed.ts` (byte-identical copy in this folder).
 * libsodium is loaded only when the student submits, so no other page pays for it.
 */

export interface SealInput {
  owner: string;
  netid: string;
  password: string;
}

/** `emstacho` → `em***`: enough for the student to recognise, nothing more. */
export function netidHint(netid: string): string {
  return `${netid.slice(0, 2)}***`;
}

/** The NetID as Microsoft wants it before "@syr.edu": lowercase letters and digits. */
export function normaliseNetid(raw: string): string | null {
  const n = raw.trim().toLowerCase().replace(/@syr\.edu$/, '');
  return /^[a-z0-9]{2,32}$/.test(n) ? n : null;
}

export function hexToBytes(hex: string): Uint8Array {
  const clean = hex.startsWith('\\x') ? hex.slice(2) : hex;
  if (!/^[0-9a-f]{64}$/i.test(clean)) throw new Error('not a 32-byte hex key');
  const out = new Uint8Array(32);
  for (let i = 0; i < 32; i += 1) out[i] = parseInt(clean.slice(i * 2, i * 2 + 2), 16);
  return out;
}

export async function sealPassword(publicKey: Uint8Array, input: SealInput): Promise<Uint8Array> {
  const { default: sodium } = await import('libsodium-wrappers');
  await sodium.ready;
  return sealSecret(sodium, publicKey, { v: 1, owner: input.owner, kind: 'blackboard_password', secret: input.password, netid: input.netid });
}

export { toByteaHex } from './sealed';
