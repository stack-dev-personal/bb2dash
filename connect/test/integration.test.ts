/**
 * The whole path for the seeded fake student, end to end, with no real account anywhere:
 *   browser-style seal of a canary password → bb_credential_put (as the student, under RLS) →
 *   the worker claims as connect_runner → opens the sealed box → real Chromium against the mock sign-in
 *   site → number relayed through bb_login_jobs → "phone" approves → connected → disconnect → wipe.
 * Then the canary must be nowhere: not in any table, not in the logs, not in the profile.
 *
 * Needs a local Postgres with 260 + 250-252 applied (scripts/phase29-localdb.sh leaves the database
 * bb2dash_phase29 behind) and PHASE29_TEST_DB_URL pointing at it as a superuser. Skipped otherwise.
 */

import fs from 'node:fs/promises';
import os from 'node:os';
import path from 'node:path';

import pg from 'pg';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';

import { pgConnectRpc } from '../src/db.js';
import { chromiumBrowserPort } from '../src/main.js';
import { fingerprintOf, generateKeyPair, sealPassword } from '../src/sealed.js';
import { checkKeys, runOnce } from '../src/worker.js';
import { startMockIdp, type MockIdp } from './mock-idp/server.js';

const DSN = process.env.PHASE29_TEST_DB_URL;
const FAKE = '00000000-0000-4000-8000-0000000000f1';
const CANARY = 'CANARY-int-pw-51c0';

describe.skipIf(!DSN)('fake student end to end (local Postgres, real Chromium)', () => {
  let admin: pg.Client;
  let runnerPool: pg.Pool;
  let idp: MockIdp;
  let root: string;
  const logs: string[] = [];

  beforeAll(async () => {
    admin = new pg.Client({ connectionString: DSN });
    await admin.connect();
    // A clean slate for the fake student and a fresh worker key.
    await admin.query('delete from public.bb_login_jobs; delete from public.bb_credential_events; delete from public.bb_connections; delete from public.user_secrets; delete from public.bb_credential_keys');
    await admin.query(`insert into public.bb_connect_allowlist (owner_id, reason) values ($1, 'seeded fake student') on conflict do nothing`, [FAKE]);
    await admin.query(`grant connect_runner to current_user`).catch(() => undefined);
    idp = await startMockIdp({ netid: 'fakestu1', password: CANARY, mfa: 'number', number: '37' });
    root = await fs.mkdtemp(path.join(os.tmpdir(), 'connect-int-'));
    // The runner pool connects as the superuser but switches to connect_runner on every connection.
    runnerPool = new pg.Pool({ connectionString: DSN, max: 1, options: '-c role=connect_runner' });
  });

  afterAll(async () => {
    await runnerPool?.end();
    await admin?.end();
    await idp?.close();
    if (root) await fs.rm(root, { recursive: true, force: true });
  });

  it('connects, relays the number, then disconnects and wipes; the canary is nowhere', async () => {
    const pair = await generateKeyPair('bb-v1');
    await admin.query('insert into public.bb_credential_keys (key_id, public_key, active) values ($1, $2, true)', ['bb-v1', Buffer.from(pair.publicKey)]);
    const keys = new Map([['bb-v1', pair]]);
    const rpc = pgConnectRpc(runnerPool, 'connect@test');
    await checkKeys(rpc, keys);
    expect((await rpc.activeFingerprints()).get('bb-v1')).toEqual({ fingerprint: fingerprintOf(pair.publicKey), active: true });
    await expect(checkKeys(rpc, new Map())).rejects.toThrow(/active key bb-v1 is not in this worker/);

    // The browser's half: seal, then call the put as the student under RLS.
    const sealed = await sealPassword(pair.publicKey, { owner: FAKE, netid: 'fakestu1', password: CANARY });
    await admin.query('begin');
    await admin.query(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: FAKE })]);
    await admin.query('set local role authenticated');
    const put = await admin.query<{ id: string }>(`select public.bb_credential_put($1, 'bb-v1', 'fa***') as id`, [Buffer.from(sealed)]);
    await admin.query('commit');
    const jobId = put.rows[0]?.id;
    expect(jobId).toBeTruthy();

    // The "phone": approve once the student's page would show the number.
    let seenNumber: string | null = null;
    const watch = new pg.Client({ connectionString: DSN });
    await watch.connect();
    const watcher = setInterval(() => {
      void watch.query<{ mfa_number: string | null }>('select mfa_number from public.bb_login_jobs where id = $1', [jobId]).then((r) => {
        const n = r.rows[0]?.mfa_number ?? null;
        if (n && !seenNumber) {
          seenNumber = n;
          idp.approve();
        }
      });
    }, 200);

    const browser = chromiumBrowserPort(root, idp.probeUrl);
    const clock = { now: () => Date.now(), sleep: (ms: number) => new Promise<void>((r) => setTimeout(r, ms)) };
    const config = { blackboardOrigin: idp.bbOrigin, loginHosts: [idp.idpHost], pollMs: 200, settleMs: 1_500, mfaTimeoutMs: 10_000 };
    const done = await runOnce({ rpc, browser, keys, clock, log: (l) => logs.push(l), config });
    clearInterval(watcher);
    await watch.end();

    expect(done).toEqual({ jobId, kind: 'sign_in', outcome: 'connected' });
    expect(seenNumber).toBe('37');
    const conn = await admin.query('select status from public.bb_connections where owner_id = $1', [FAKE]);
    expect(conn.rows[0]?.status).toBe('connected');
    const secret = await admin.query(`select status from public.user_secrets where owner_id = $1 and status <> 'revoked'`, [FAKE]);
    expect(secret.rows[0]?.status).toBe('valid');
    expect(idp.received.some((r) => r.body.passwd === CANARY)).toBe(true);

    // Disconnect as the student, then the worker wipes the profile.
    await admin.query('begin');
    await admin.query(`select set_config('request.jwt.claims', $1, true)`, [JSON.stringify({ sub: FAKE })]);
    await admin.query('set local role authenticated');
    await admin.query('select public.bb_disconnect()');
    await admin.query('commit');
    const wiped = await runOnce({ rpc, browser, keys, clock, log: (l) => logs.push(l), config });
    expect(wiped?.kind).toBe('profile_wipe');
    await expect(fs.stat(path.join(root, FAKE))).rejects.toThrow();

    // The canary: nowhere in the database (every text and bytea column of every public table), nor the logs.
    const dump = await admin.query<{ hit: string }>(
      `select c.table_name || '.' || c.column_name as hit
         from information_schema.columns c
        where c.table_schema = 'public' and c.data_type in ('text', 'bytea', 'jsonb', 'character varying')`,
    );
    const scan = async (): Promise<string[]> => {
      const hits: string[] = [];
      for (const { hit } of dump.rows) {
        const [table, column] = hit.split('.') as [string, string];
        const found = await admin.query(
          `select 1 from public.${pg.escapeIdentifier(table)} where ${pg.escapeIdentifier(column)}::text like $1 limit 1`,
          [`%${CANARY}%`],
        );
        if (found.rowCount) hits.push(hit);
      }
      return hits;
    };
    // Control: a canary planted in a text column is found, so an empty result below means something.
    await admin.query(`update public.bb_connect_allowlist set reason = $1 where owner_id = $2`, [`x${CANARY}x`, FAKE]);
    expect(await scan()).toEqual(['bb_connect_allowlist.reason']);
    await admin.query(`update public.bb_connect_allowlist set reason = 'seeded fake student' where owner_id = $1`, [FAKE]);
    expect(await scan()).toEqual([]);
    // bytea columns: the sealed box never holds the plaintext, and a revoked row holds no ciphertext at all.
    const live = await admin.query(`select count(*)::int as n from public.user_secrets where ciphertext is not null and owner_id = $1`, [FAKE]);
    expect(live.rows[0]?.n).toBe(0);
    expect(logs.join('\n')).not.toContain(CANARY);
    expect(logs.join('\n')).not.toContain('fakestu1');
    const events = await admin.query<{ e: string }>(`select string_agg(event, ',' order by id) as e from public.bb_credential_events where owner_id = $1`, [FAKE]);
    expect(events.rows[0]?.e).toBe('stored,used,signin_ok,revoked,profile_wiped');
  }, 90_000);
});
