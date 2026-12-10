import { describe, expect, it } from 'vitest';

import { assertQuietEnvironment, signIn, type RelayState, type SignInPage } from '../src/driver.js';
import type { Snapshot } from '../src/entra.js';

const LOGIN = 'https://login.microsoftonline.com/x';
const snap = (visible: Snapshot['visible'], text: Snapshot['text'] = {}, url = LOGIN): Snapshot => ({ url, visible, text });

/** A page that plays a script of snapshots, one per poll, repeating the last. */
function scripted(frames: Snapshot[], probes: ('alive' | 'dead' | 'error')[] = ['dead', 'alive']) {
  let i = 0;
  const filled: string[] = [];
  const page: SignInPage & { filled: string[] } = {
    filled,
    goto: async () => undefined,
    snapshot: async () => frames[Math.min(i++, frames.length - 1)] as Snapshot,
    fill: async (field) => void filled.push(field),
    submit: async () => undefined,
    probe: async () => probes.shift() ?? 'error',
  };
  return page;
}

function harness(page: SignInPage, codes: (string | null)[] = []) {
  let t = 0;
  const states: RelayState[] = [];
  const logs: string[] = [];
  let opened = 0;
  let wiped = 0;
  const run = () =>
    signIn({
      page,
      relay: { publish: async (s) => void states.push(s), takeCode: async () => (codes.length ? (codes.shift() ?? null) : null) },
      credentials: {
        open: async () => {
          opened += 1;
          return { netid: 'n', password: 'SECRET-xyz', wipe: () => void (wiped += 1) };
        },
      },
      clock: { now: () => t, sleep: async (ms) => void (t += ms) },
      log: (l) => logs.push(l),
      config: { pollMs: 1_000, settleMs: 3_000, mfaTimeoutMs: 20_000, stepTimeoutMs: 30_000 },
    });
  return { run, states, logs, counts: () => ({ opened, wiped }) };
}

describe('signIn', () => {
  it('already signed in: the credential is never opened', async () => {
    const h = harness(scripted([], ['alive']));
    expect(await h.run()).toBe('already_signed_in');
    expect(h.counts().opened).toBe(0);
  });

  it('happy path with a push, wiping the credential after the password', async () => {
    const page = scripted([
      snap({ email: true }),
      snap({ password: true }),
      snap({ pushApprove: true }),
      snap({ pushApprove: true }),
      snap({ kmsi: true }),
      snap({}, {}, 'https://blackboard.syracuse.edu/ultra/'),
    ]);
    const h = harness(page);
    expect(await h.run()).toBe('connected');
    expect(page.filled).toEqual(['email', 'password']);
    expect(h.counts()).toEqual({ opened: 1, wiped: 1 });
    expect(h.states.filter((s) => s === 'mfa_push')).toHaveLength(1);
    expect(h.logs.join('\n')).not.toContain('SECRET');
  });

  it('a refused email (the page stays) stops after the settle time', async () => {
    const h = harness(scripted([snap({ email: true })]));
    expect(await h.run()).toBe('needs_window');
  });

  it('a password page that stays after submit stops; it is never typed twice', async () => {
    const page = scripted([snap({ password: true })]);
    const h = harness(page);
    expect(await h.run()).toBe('needs_window');
    expect(page.filled).toEqual(['password']);
  });

  it('MFA with no answer times out', async () => {
    const h = harness(scripted([snap({ numberMatch: true }, { numberMatch: '17' })]));
    expect(await h.run()).toBe('mfa_timeout');
    expect(h.states).toContain('mfa_number');
  });

  it('code: rejects a malformed code without typing it, stops after too many wrong codes', async () => {
    const page = scripted([snap({ code: true }), snap({ code: true }), snap({ code: true, codeError: true })]);
    const h = harness(page, ['12ab', '111111', '222222', '333333']);
    expect(await h.run()).toBe('mfa_denied');
    expect(page.filled.filter((f) => f === 'code')).toHaveLength(3);
    expect(h.states).toContain('mfa_code_wrong');
  });

  it('a fill failure becomes a secret-free error', async () => {
    const page = scripted([snap({ password: true })]);
    page.fill = async () => {
      throw new Error('failed to type SECRET-xyz');
    };
    const h = harness(page);
    expect(await h.run()).toBe('error');
    expect(h.logs.join('\n')).toContain('FillError');
    expect(h.logs.join('\n')).not.toContain('SECRET');
    expect(h.counts().wiped).toBe(1);
  });

  it('no MFA step within the sign-in timeout', async () => {
    let n = 0;
    const page = scripted([]);
    page.snapshot = async () => (n++ % 2 ? snap({ email: true }) : snap({ password: true }));
    page.fill = async () => undefined;
    const h = harness(page);
    expect(['needs_window']).toContain(await h.run());
  });

  it('Blackboard reached but the probe is not alive: error', async () => {
    const h = harness(scripted([snap({}, {}, 'https://blackboard.syracuse.edu/ultra/')], ['dead', 'dead']));
    expect(await h.run()).toBe('error');
  });
});

describe('assertQuietEnvironment', () => {
  it('refuses Playwright API logging', () => {
    for (const DEBUG of ['pw:api', 'pw:*', '*', 'foo,pw:api']) expect(() => assertQuietEnvironment({ DEBUG })).toThrow();
    expect(() => assertQuietEnvironment({ PWDEBUG: '1' })).toThrow();
    expect(() => assertQuietEnvironment({ DEBUG: 'pw:browser' })).not.toThrow();
    expect(() => assertQuietEnvironment({})).not.toThrow();
  });
});
