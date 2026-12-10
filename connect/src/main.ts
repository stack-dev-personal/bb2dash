/**
 * The `connect` worker's entry point (Phase 29). Laptop now, hosted later: everything it needs comes from
 * the environment and file secrets, never the repo.
 *
 *   CONNECT_RUNNER_DB_URL  or the file /run/secrets/connect_runner_db_url   the connect_runner DSN
 *   BB_CRED_PRIVATE_KEY_FILE (default /run/secrets/bb_cred_private_key)     scripts/ai-box-keygen.mjs JSON
 *   CONNECT_PROFILE_ROOT   (default /home/pwuser/connect-profiles)          one directory per tenant
 *   CONNECT_RUNNER_NAME    (default connect@<hostname>)
 *   CONNECT_POLL_MS        (default 5000)
 *
 * It refuses to start with Playwright's API logging on, or with a key file that disagrees with the
 * database's fingerprints. It never prints the DSN, a key or anything a job decrypts.
 */

import fs from 'node:fs/promises';
import os from 'node:os';

import pg from 'pg';
import { chromium } from 'playwright';

import { pgConnectRpc } from './db.js';
import { assertQuietEnvironment, DEFAULT_CONFIG } from './driver.js';
import { playwrightSignInPage, profileDirFor, quietProfile, wipeProfile } from './playwright-page.js';
import { loadKeyPairs } from './sealed.js';
import { checkKeys, runOnce, type BrowserPort } from './worker.js';

async function secret(envName: string, file: string): Promise<string> {
  const direct = process.env[envName];
  if (direct) return direct.trim();
  return (await fs.readFile(file, 'utf8')).replace(/^﻿/, '').trim();
}

export function chromiumBrowserPort(root: string, probeUrl: string): BrowserPort {
  return {
    async open(ownerId) {
      const dir = profileDirFor(root, ownerId);
      await quietProfile(dir);
      const context = await chromium.launchPersistentContext(dir, { headless: true });
      const page = context.pages()[0] ?? (await context.newPage());
      return { page: playwrightSignInPage(context, page, probeUrl), close: () => context.close() };
    },
    wipe: (ownerId) => wipeProfile(root, ownerId),
  };
}

async function main(): Promise<void> {
  assertQuietEnvironment(process.env);
  const log = (line: string): void => console.log(`${new Date().toISOString()} ${line}`);
  const dsn = await secret('CONNECT_RUNNER_DB_URL', '/run/secrets/connect_runner_db_url');
  const keys = await loadKeyPairs(await fs.readFile(process.env.BB_CRED_PRIVATE_KEY_FILE ?? '/run/secrets/bb_cred_private_key', 'utf8'));
  const runner = process.env.CONNECT_RUNNER_NAME ?? `connect@${os.hostname()}`;
  const pollMs = Number(process.env.CONNECT_POLL_MS ?? 5_000);
  const pool = new pg.Pool({ connectionString: dsn, max: 2 });
  pool.on('error', () => log('connect: database connection error'));
  const rpc = pgConnectRpc(pool, runner);
  await checkKeys(rpc, keys);
  const browser = chromiumBrowserPort(
    process.env.CONNECT_PROFILE_ROOT ?? '/home/pwuser/connect-profiles',
    `${DEFAULT_CONFIG.blackboardOrigin}/learn/api/public/v1/users/me`,
  );
  const clock = { now: () => Date.now(), sleep: (ms: number) => new Promise<void>((r) => setTimeout(r, ms)) };
  log(`connect: ${runner} up with ${keys.size} key(s)`);
  for (;;) {
    try {
      const done = await runOnce({ rpc, browser, keys, clock, log });
      if (done) log(`connect: ${done.kind} ${done.jobId}: ${done.outcome}`);
      else await clock.sleep(pollMs);
    } catch (error) {
      log(`connect: job loop error: ${error instanceof Error ? error.name : 'unknown'}`);
      await clock.sleep(pollMs);
    }
  }
}

if (import.meta.url === `file://${process.argv[1]}`) {
  main().catch((error: unknown) => {
    console.error(`connect: failed to start: ${error instanceof Error ? error.message : 'unknown'}`);
    process.exit(1);
  });
}
