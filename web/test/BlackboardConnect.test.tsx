import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import sodium from 'libsodium-wrappers';
import { beforeAll, describe, expect, it } from 'vitest';
import { BlackboardConnect } from '@/components/connections/BlackboardConnect';
import { openSecret, toByteaHex } from '@/lib/sealed';
import type { SupabaseBrowserClient } from '@/lib/supabase/client';

const OWNER = '00000000-0000-4000-8000-0000000000f1';
const CANARY = 'CANARY-ui-pw-0b7e';

interface Call {
  fn: string;
  args?: Record<string, unknown>;
}

/** A Supabase stand-in with just the calls the panel makes, holding state the way 250-251 would. */
function fakeClient(opts: { publicKey: Uint8Array; notEnabled?: boolean }) {
  const calls: Call[] = [];
  const state = {
    connection: null as null | { status: string; netid_hint: string | null; password_expires_at: null; last_ok_at: null },
    job: null as null | { id: string; kind: string; state: string; mfa_number: string | null; finished_at: string | null },
  };
  const ok = (data: unknown) => Promise.resolve({ data, error: null });
  const table = (name: string) => ({
    select: () => ({
      eq: () => ({ maybeSingle: () => ok({ key_id: 'bb-v1', public_key: toByteaHex(opts.publicKey), fingerprint: 'abcdef0123456789' }) }),
      order: () => ({
        limit: () => ok(name === 'bb_connections' ? (state.connection ? [state.connection] : []) : state.job ? [state.job] : []),
      }),
    }),
  });
  const client = {
    auth: { getUser: () => ok({ user: { id: OWNER } }) },
    from: table,
    rpc: (fn: string, args?: Record<string, unknown>) => {
      calls.push({ fn, args });
      if (fn === 'bb_credential_put') {
        if (opts.notEnabled) {
          return Promise.resolve({ data: null, error: { message: 'bb_credential_put: stored Blackboard passwords are not enabled for this account', code: '42501' } });
        }
        state.connection = { status: 'connecting', netid_hint: args?.p_netid_hint as string, password_expires_at: null, last_ok_at: null };
        state.job = { id: 'job-1', kind: 'sign_in', state: 'mfa_number', mfa_number: '37', finished_at: null };
        return ok('job-1');
      }
      if (fn === 'bb_login_submit_code') return ok(true);
      if (fn === 'bb_disconnect') {
        state.connection = { status: 'disconnected', netid_hint: null, password_expires_at: null, last_ok_at: null };
        state.job = { id: 'job-2', kind: 'profile_wipe', state: 'queued', mfa_number: null, finished_at: null };
        return ok('job-2');
      }
      return ok(null);
    },
  };
  return { client: client as unknown as SupabaseBrowserClient, calls, state };
}

let worker: { publicKey: Uint8Array; privateKey: Uint8Array };
beforeAll(async () => {
  // jsdom only: its TextEncoder hands back a Uint8Array from another realm, which libsodium's
  // `instanceof Uint8Array` check refuses. A real browser has one realm; copy into this one.
  const Base = globalThis.TextEncoder;
  globalThis.TextEncoder = class extends Base {
    override encode(input?: string): Uint8Array<ArrayBuffer> {
      return new Uint8Array(super.encode(input));
    }
  } as typeof TextEncoder;
  await sodium.ready;
  worker = sodium.crypto_box_keypair();
});

function fill(netid: string, password: string) {
  fireEvent.change(screen.getByLabelText('NetID'), { target: { value: netid } });
  fireEvent.change(screen.getByLabelText('NetID password'), { target: { value: password } });
  fireEvent.click(screen.getByRole('button', { name: 'Save and sign in' }));
}

describe('BlackboardConnect', () => {
  it('seals before sending, clears the password field, and shows the number to match', async () => {
    const f = fakeClient({ publicKey: worker.publicKey });
    render(<BlackboardConnect client={f.client} />);
    await screen.findByText(/Worker key abcdef0123456789/);
    fill('FakeStu1@syr.edu', CANARY);

    expect(await screen.findByTestId('mfa-number')).toHaveTextContent('37');
    const put = f.calls.find((c) => c.fn === 'bb_credential_put');
    expect(put?.args?.p_key_id).toBe('bb-v1');
    expect(put?.args?.p_netid_hint).toBe('fa***');
    // What left the "browser" is a sealed box only the worker opens, and it does not contain the password.
    expect(JSON.stringify(f.calls)).not.toContain(CANARY);
    const hex = String(put?.args?.p_ciphertext).slice(2);
    const box = Uint8Array.from(hex.match(/../g) ?? [], (h) => parseInt(h, 16));
    const payload = openSecret(sodium, worker, box, { owner: OWNER, kind: 'blackboard_password' });
    expect([payload.secret, payload.netid]).toEqual([CANARY, 'fakestu1']);
    expect(document.body.innerHTML).not.toContain(CANARY);
  });

  it('takes a six-digit code when Microsoft asks for one', async () => {
    const f = fakeClient({ publicKey: worker.publicKey });
    render(<BlackboardConnect client={f.client} />);
    await screen.findByText(/Worker key/);
    fill('fakestu1', CANARY);
    await screen.findByTestId('mfa-number');
    f.state.job = { id: 'job-1', kind: 'sign_in', state: 'mfa_code_needed', mfa_number: null, finished_at: null };
    await waitFor(() => expect(screen.getByLabelText('Six-digit code')).toBeInTheDocument(), { timeout: 5_000 });
    fireEvent.change(screen.getByLabelText('Six-digit code'), { target: { value: '12a3456' } });
    fireEvent.click(screen.getByRole('button', { name: 'Send code' }));
    await waitFor(() => expect(f.calls.some((c) => c.fn === 'bb_login_submit_code' && c.args?.p_code === '123456')).toBe(true));
  });

  it('says plainly when stored passwords are not on for the account', async () => {
    const f = fakeClient({ publicKey: worker.publicKey, notEnabled: true });
    render(<BlackboardConnect client={f.client} />);
    await screen.findByText(/Worker key/);
    fill('fakestu1', CANARY);
    expect(await screen.findByText(/not turned on for this account/)).toBeInTheDocument();
  });

  it('disconnect asks once, then deletes', async () => {
    const f = fakeClient({ publicKey: worker.publicKey });
    f.state.connection = { status: 'connected', netid_hint: 'fa***', password_expires_at: null, last_ok_at: null };
    render(<BlackboardConnect client={f.client} />);
    fireEvent.click(await screen.findByRole('button', { name: 'Disconnect…' }));
    fireEvent.click(screen.getByRole('button', { name: 'Disconnect' }));
    await waitFor(() => expect(f.calls.some((c) => c.fn === 'bb_disconnect')).toBe(true));
    expect(await screen.findByText('Disconnected')).toBeInTheDocument();
  });
});
