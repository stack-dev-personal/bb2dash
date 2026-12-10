/**
 * The `connect` worker's entry point (Phase 29). Laptop now, hosted later: everything it needs comes from
 * the environment and file secrets, never the repo.
 *
 *   CONNECT_RUNNER_DB_URL  or the file /run/secrets/connect_runner_db_url   the connect_runner DSN
 *   BB_CRED_PRIVATE_KEY_FILE (default /run/secrets/bb_cred_private_key)     scripts/ai-box-keygen.mjs JSON
 *   CONNECT_PROFILE_ROOT   (default /home/pwuser/connect-profiles)          one directory per tenant
 *   CONNECT_RUNNER_NAME    (default connect@<hostname>)
 *   CONNECT_POLL_MS        (default 5000)
 *   SB_ANON_KEY            or the file /run/secrets/supabase_publishable_key  the in-page crawler's posts
 *   SUPABASE_URL           (default the bb2dash project)
 *   BB_CRAWLER_PATH        (default /app/ingest/bb_crawler.js)
 *   CONNECT_INGEST         (default on; "0" turns the crawl step off and leaves student syncs queued)
 *
 * It refuses to start with Playwright's API logging on, or with a key file that disagrees with the
 * database's fingerprints. It never prints the DSN, a key or anything a job decrypts.
 */

import fs from 'node:fs/promises';
import os from 'node:os';

import pg from 'pg';
import { chromium } from 'playwright';

import { pgConnectRpc, pgIngestRpc } from './db.js';
import { assertQuietEnvironment, DEFAULT_CONFIG } from './driver.js';
import { assertPublishableKey, INGEST_DEFAULTS, runIngestOnce, type IngestSession } from './ingest.js';
import { playwrightCrawlPage, playwrightSignInPage, profileDirFor, quietProfile, wipeProfile } from './playwright-page.js';
import { loadKeyPairs } from './sealed.js';
import { checkKeys, runOnce, type BrowserPort } from './worker.js';

async function secret(envName: string, file: string): Promise<string> {
  const direct = process.env[envName];
  if (direct) return direct.trim();
  return (await fs.readFile(file, 'utf8')).replace(/^﻿/, '').trim();
}

export const DEFAULT_SUPABASE_URL = 'https://goultdzqcavefcgnifdy.supabase.co';

/** The same tenant profile, opened for a crawl: the probe and the page the crawler runs in. */
export async function openIngestSession(root: string, probeUrl: string, ownerId: string): Promise<IngestSession> {
  const dir = profileDirFor(root, ownerId);
  await quietProfile(dir);
  const context = await chromium.launchPersistentContext(dir, { headless: true });
  const page = context.pages()[0] ?? (await context.newPage());
  const signIn = playwrightSignInPage(context, page, probeUrl);
  return { probe: () => signIn.probe(), crawl: playwrightCrawlPage(page), close: () => context.close() };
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
  const profileRoot = process.env.CONNECT_PROFILE_ROOT ?? '/home/pwuser/connect-profiles';
  const probeUrl = `${DEFAULT_CONFIG.blackboardOrigin}/learn/api/public/v1/users/me`;
  const browser = chromiumBrowserPort(profileRoot, probeUrl);
  const clock = { now: () => Date.now(), sleep: (ms: number) => new Promise<void>((r) => setTimeout(r, ms)) };
  const ingestOn = process.env.CONNECT_INGEST !== '0';
  const anonKey = ingestOn ? await secret('SB_ANON_KEY', '/run/secrets/supabase_publishable_key') : '';
  if (ingestOn) assertPublishableKey(anonKey);
  const ingest = ingestOn
    ? {
        rpc: pgIngestRpc(pool, runner),
        open: (ownerId: string) => openIngestSession(profileRoot, probeUrl, ownerId),
        clock,
        log,
        config: {
          ...INGEST_DEFAULTS,
          blackboardOrigin: DEFAULT_CONFIG.blackboardOrigin,
          supabaseUrl: process.env.SUPABASE_URL ?? DEFAULT_SUPABASE_URL,
          anonKey,
          crawlerPath: process.env.BB_CRAWLER_PATH ?? '/app/ingest/bb_crawler.js',
          readSource: (p: string) => fs.readFile(p, 'utf8'),
        },
      }
    : null;
  log(`connect: ${runner} up with ${keys.size} key(s)`);
  for (;;) {
    try {
      // Sign-in and wipe jobs first: a student is waiting on the page for them.
      const done = await runOnce({ rpc, browser, keys, clock, log });
      if (done) {
        log(`connect: ${done.kind} ${done.jobId}: ${done.outcome}`);
        continue;
      }
      const crawled = ingest ? await runIngestOnce(ingest) : null;
      if (crawled) log(`connect: sync ${crawled.requestId}: ${crawled.outcome}`);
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
