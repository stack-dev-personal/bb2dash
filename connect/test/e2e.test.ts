/**
 * The driver in a real Chromium against the mock sign-in site, with a canary password.
 *
 * The canary check is Stack's "check for this" (Q3, 2026-12-10): after each run the password must not
 * appear in any log line, any relay row, or any file the browser left in the tenant's profile directory.
 * The mock "Microsoft" side is the one place it is allowed to arrive.
 */

import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';

import { chromium, type BrowserContext } from 'playwright';
import { afterEach, describe, expect, it } from 'vitest';

import { signIn, type Credential, type RelayDetail, type RelayState } from '../src/driver.js';
import { playwrightSignInPage, profileDirFor, quietProfile, wipeProfile } from '../src/playwright-page.js';
import { startMockIdp, type MfaMode, type MockIdp } from './mock-idp/server.js';

const CANARY = 'CANARY-pw-7f3a9e21';
const NETID = 'fakestu1';
const OWNER = '00000000-0000-4000-8000-0000000000f1';

interface Run {
  outcome: string;
  logs: string[];
  relayed: { state: RelayState; detail?: RelayDetail }[];
  profileRoot: string;
  idp: MockIdp;
  wiped: number;
}

const cleanups: (() => Promise<void>)[] = [];
afterEach(async () => {
  while (cleanups.length) await cleanups.pop()?.();
});

async function filesUnder(dir: string): Promise<string[]> {
  const out: string[] = [];
  for (const e of await fs.readdir(dir, { withFileTypes: true }).catch(() => [])) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) out.push(...(await filesUnder(p)));
    else if (e.isFile()) out.push(p);
  }
  return out;
}

async function filesContaining(dir: string, needle: string): Promise<string[]> {
  const hits: string[] = [];
  const forms = [Buffer.from(needle, 'utf8'), Buffer.from(needle, 'utf16le')];
  for (const f of await filesUnder(dir)) {
    const bytes = await fs.readFile(f).catch(() => Buffer.alloc(0));
    if (forms.some((n) => bytes.includes(n))) hits.push(path.relative(dir, f));
  }
  return hits;
}

async function run(
  mfa: MfaMode,
  opts: { password?: string; onRelay?: (s: RelayState, idp: MockIdp) => void; codes?: string[] } = {},
): Promise<Run> {
  const idp = await startMockIdp({ netid: NETID, password: CANARY, mfa });
  const profileRoot = await fs.mkdtemp(path.join(os.tmpdir(), 'connect-e2e-'));
  const profile = profileDirFor(profileRoot, OWNER);
  await quietProfile(profile);
  const context: BrowserContext = await chromium.launchPersistentContext(profile, { headless: true });
  cleanups.push(async () => {
    await context.close().catch(() => undefined);
    await idp.close();
    await fs.rm(profileRoot, { recursive: true, force: true });
  });
  const pg = context.pages()[0] ?? (await context.newPage());
  const logs: string[] = [];
  const relayed: Run['relayed'] = [];
  const codes = [...(opts.codes ?? [])];
  let wiped = 0;
  const outcome = await signIn({
    page: playwrightSignInPage(context, pg, idp.probeUrl),
    relay: {
      async publish(state, detail) {
        relayed.push(detail ? { state, detail } : { state });
        opts.onRelay?.(state, idp);
      },
      async takeCode() {
        return codes.shift() ?? null;
      },
    },
    credentials: {
      async open(): Promise<Credential> {
        return { netid: NETID, password: opts.password ?? CANARY, wipe: () => void (wiped += 1) };
      },
    },
    clock: { now: () => Date.now(), sleep: (ms) => new Promise((r) => setTimeout(r, ms)) },
    log: (line) => logs.push(line),
    config: {
      blackboardOrigin: idp.bbOrigin,
      loginHosts: [idp.idpHost],
      pollMs: 200,
      settleMs: 1_500,
      mfaTimeoutMs: 8_000,
      stepTimeoutMs: 15_000,
    },
  });
  await context.close();
  if (process.env.CONNECT_E2E_LOG) console.log(outcome, logs, JSON.stringify(relayed));
  return { outcome, logs, relayed, profileRoot, idp, wiped };
}

function expectNoCanaryOutsideIdp(r: Run): Promise<void> {
  expect(r.logs.join('\n')).not.toContain(CANARY);
  expect(JSON.stringify(r.relayed)).not.toContain(CANARY);
  return filesContaining(r.profileRoot, CANARY).then((hits) => expect(hits).toEqual([]));
}

describe('sign-in against the mock site (real Chromium)', () => {
  it('control: the profile scan finds a canary planted in UTF-8 or UTF-16 inside a binary file', async () => {
    const dir = await fs.mkdtemp(path.join(os.tmpdir(), 'connect-scan-'));
    cleanups.push(() => fs.rm(dir, { recursive: true, force: true }));
    await fs.mkdir(path.join(dir, 'Default'), { recursive: true });
    await fs.writeFile(path.join(dir, 'Default', 'Login Data'), Buffer.concat([Buffer.from([0, 1, 2]), Buffer.from(CANARY, 'utf16le')]));
    await fs.writeFile(path.join(dir, 'Web Data'), `xx${CANARY}xx`);
    expect((await filesContaining(dir, CANARY)).sort()).toEqual(['Default/Login Data', 'Web Data']);
  });

  it('number match: relays the number, student approves, Stay signed in, connected; no canary anywhere', async () => {
    const r = await run('number', { onRelay: (s, idp) => s === 'mfa_number' && setTimeout(() => idp.approve(), 600) });
    expect(r.outcome).toBe('connected');
    expect(r.relayed).toContainEqual({ state: 'mfa_number', detail: { number: '42' } });
    expect(r.idp.received.some((x) => x.body.passwd === CANARY)).toBe(true);
    expect(r.wiped).toBeGreaterThanOrEqual(1);
    await expectNoCanaryOutsideIdp(r);
  }, 60_000);

  it('a second run on the same profile is already signed in and never opens the credential', async () => {
    const idp = await startMockIdp({ netid: NETID, password: CANARY, mfa: 'push' });
    const root = await fs.mkdtemp(path.join(os.tmpdir(), 'connect-e2e-'));
    const profile = profileDirFor(root, OWNER);
    await quietProfile(profile);
    cleanups.push(async () => {
      await idp.close();
      await fs.rm(root, { recursive: true, force: true });
    });
    let opened = 0;
    const go = async (): Promise<string> => {
      const ctx = await chromium.launchPersistentContext(profile, { headless: true });
      const pg = ctx.pages()[0] ?? (await ctx.newPage());
      try {
        return await signIn({
          page: playwrightSignInPage(ctx, pg, idp.probeUrl),
          relay: {
            publish: async (s) => void (s === 'mfa_push' && setTimeout(() => idp.approve(), 300)),
            takeCode: async () => null,
          },
          credentials: {
            open: async () => {
              opened += 1;
              return { netid: NETID, password: CANARY, wipe: () => undefined };
            },
          },
          clock: { now: () => Date.now(), sleep: (ms) => new Promise((r) => setTimeout(r, ms)) },
          log: () => undefined,
          config: { blackboardOrigin: idp.bbOrigin, loginHosts: [idp.idpHost], pollMs: 200, settleMs: 1_500 },
        });
      } finally {
        await ctx.close();
      }
    };
    expect(await go()).toBe('connected');
    expect(opened).toBe(1);
    // The KMSI "Yes" kept a persistent cookie, so the profile survives a browser restart.
    expect(await go()).toBe('already_signed_in');
    expect(opened).toBe(1);
    await wipeProfile(root, OWNER);
    await expect(fs.stat(profile)).rejects.toThrow();
  }, 60_000);

  it('code entry: a wrong code is reported, the right one connects', async () => {
    const r = await run('code', { codes: ['000000', '123456'] });
    expect(r.outcome).toBe('connected');
    const states = r.relayed.map((x) => x.state);
    expect(states).toContain('mfa_code_needed');
    expect(states).toContain('mfa_code_wrong');
    await expectNoCanaryOutsideIdp(r);
  }, 60_000);

  it('wrong password: bad_password, and nothing retried', async () => {
    const r = await run('number', { password: `${CANARY}-wrong` });
    expect(r.outcome).toBe('bad_password');
    expect(r.idp.received.filter((x) => 'passwd' in x.body)).toHaveLength(1);
    await expectNoCanaryOutsideIdp(r);
    expect(await filesContaining(r.profileRoot, `${CANARY}-wrong`)).toEqual([]);
  }, 60_000);

  it('denied on the phone: mfa_denied', async () => {
    const r = await run('number', { onRelay: (s, idp) => s === 'mfa_number' && setTimeout(() => idp.deny(), 300) });
    expect(r.outcome).toBe('mfa_denied');
  }, 60_000);

  it('no answer on the phone: mfa_timeout', async () => {
    const r = await run('push');
    expect(r.outcome).toBe('mfa_timeout');
  }, 60_000);

  it('a page it does not know: needs_window, and it types nothing there', async () => {
    const r = await run('unknown');
    expect(r.outcome).toBe('needs_window');
    expect(r.idp.received.filter((x) => x.path !== '/idp/login' && !('loginfmt' in x.body) && !('passwd' in x.body))).toEqual([]);
    await expectNoCanaryOutsideIdp(r);
  }, 60_000);
});
