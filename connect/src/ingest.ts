/**
 * A student's Blackboard crawl (Phase 29, migration 254): the first ingest after onboarding and every sync
 * after it. The sync container is the operator's (247); this worker crawls for the other accounts, each in
 * its own Chromium profile, the one its sign-in job left signed in.
 *
 *   claim      connect_ingest_claim: the next queued sync of a non-operator account whose Blackboard is
 *              connected
 *   context    connect_ingest_context: that account's active term (Blackboard's name and dates)
 *   probe      Blackboard's users/me with the profile's cookie. Dead: the session lapsed, so the student
 *              must sign in again (a fresh sign-in needs their phone); the request fails `signin_needed`
 *              and the connection shows "Sign in again". The password is never read here.
 *   register   connect_ingest_register with a new run id, BEFORE the crawl (register-first, 135)
 *   crawl      ingest/bb_crawler.js in the page, under that run id; each row lands through bb_raw_put (244)
 *              as the request's owner
 *   fold       the scheduled transform folds it as that account (247); poll connect_ingest_outcome
 *   close      connect_ingest_close done or failed
 *
 * The in-page crawl step is adapted from sync/src/crawl.ts (runCrawl), with the operator's constants
 * (his Blackboard user id, "Fall 2026", the fixed date window) replaced by the account's own: the user id
 * read from users/me in the page, the term name and window from the account's active term.
 */

import { randomUUID } from 'node:crypto';

/** Report lines and error codes only: never a NetID, a name or anything Blackboard returned. */
export interface IngestReport {
  lines: string[];
  error?: string;
}

export interface IngestContext {
  ownerId: string;
  bbTermName: string | null;
  startDate: string | null;
  endDate: string | null;
}

export interface IngestRpc {
  ingestClaim(): Promise<{ requestId: string; ownerId: string } | null>;
  ingestContext(requestId: string): Promise<IngestContext | null>;
  ingestRegister(requestId: string, runId: string): Promise<boolean>;
  ingestOutcome(requestId: string): Promise<{ status: string } | null>;
  ingestClose(requestId: string, state: 'done' | 'failed', report: IngestReport): Promise<void>;
  ingestSigninLapsed(requestId: string): Promise<void>;
}

export interface CrawlPage {
  currentUrl(): string;
  goto(url: string): Promise<void>;
  addScriptTag(path: string): Promise<void>;
  /** Runs a function in the page with one serialisable argument. */
  evaluate<A, R>(fn: (arg: A) => R | Promise<R>, arg: A): Promise<R>;
  /** Runs a script's source in the page (the fallback when a Content-Security-Policy blocks the tag). */
  evaluateScript(source: string): Promise<void>;
}

export interface IngestSession {
  probe(): Promise<'alive' | 'dead' | 'error'>;
  crawl: CrawlPage;
  close(): Promise<void>;
}

export interface IngestConfig {
  blackboardOrigin: string;
  supabaseUrl: string;
  /** The publishable key: the in-page crawler posts to bb_raw_put with it, as the sync container's does. */
  anonKey: string;
  crawlerPath: string;
  readSource: (path: string) => Promise<string>;
  crawlTimeoutMs: number;
  foldWaitMs: number;
  foldPollMs: number;
}

export const INGEST_DEFAULTS = Object.freeze({
  crawlTimeoutMs: 900_000,
  foldWaitMs: 600_000,
  foldPollMs: 15_000,
});

export interface IngestDeps {
  rpc: IngestRpc;
  open(ownerId: string): Promise<IngestSession>;
  clock: { now(): number; sleep(ms: number): Promise<void> };
  log: (line: string) => void;
  config: IngestConfig;
  mintRunId?: () => string;
}

export type IngestOutcome =
  | 'done'
  | 'fold_failed'
  | 'fold_pending'
  | 'signin_needed'
  | 'blackboard_unreachable'
  | 'no_term'
  | 'register_refused'
  | 'crawl_failed'
  | 'error';

/** An error whose message is ours (no page text, no Blackboard payload), so it may reach the report. */
export class IngestError extends Error {
  constructor(
    readonly code: IngestOutcome,
    message: string,
  ) {
    super(message);
    this.name = 'IngestError';
  }
}

const BB_USER_ID = /^_[0-9]+_1$/;
const DAY_MS = 86_400_000;
const WINDOW_MARGIN_DAYS = 21;

/** The calendar window the crawler reads: the term's dates with three weeks either side. */
export function crawlWindow(startDate: string, endDate: string): { since: string; until: string } {
  const start = Date.parse(`${startDate}T00:00:00.000Z`);
  const end = Date.parse(`${endDate}T00:00:00.000Z`);
  if (Number.isNaN(start) || Number.isNaN(end) || end < start) {
    throw new IngestError('no_term', 'the active term has no usable dates');
  }
  return {
    since: new Date(start - WINDOW_MARGIN_DAYS * DAY_MS).toISOString(),
    until: new Date(end + WINDOW_MARGIN_DAYS * DAY_MS).toISOString(),
  };
}

/* The functions below run in the page, not in Node. */
type PageGlobal = { installCrawler?: (o: object) => { runAll: (o: object) => Promise<unknown> } };

function crawlerInstalled(): boolean {
  return typeof (globalThis as PageGlobal).installCrawler === 'function';
}

/** Blackboard's id for the signed-in user (`_123_1`): the one field of users/me the worker keeps. */
async function whoAmI(): Promise<string | null> {
  const res = await fetch('/learn/api/public/v1/users/me', { credentials: 'include' });
  if (!res.ok) return null;
  const body = (await res.json()) as { id?: unknown };
  return typeof body.id === 'string' ? body.id : null;
}

interface CrawlArgs {
  userId: string;
  supabaseUrl: string;
  anonKey: string;
  termName: string;
  runId: string;
  since: string;
  until: string;
}

async function crawlInPage(a: CrawlArgs): Promise<unknown> {
  const bb = (globalThis as PageGlobal).installCrawler!({ userId: a.userId, supabaseUrl: a.supabaseUrl, anonKey: a.anonKey });
  return bb.runAll({ termName: a.termName, runId: a.runId, since: a.since, until: a.until });
}

async function crawl(page: CrawlPage, args: CrawlArgs, cfg: IngestConfig, log: (l: string) => void): Promise<number> {
  await page.addScriptTag(cfg.crawlerPath);
  if (!(await page.evaluate(crawlerInstalled, null))) {
    log('ingest: the script tag did not install the crawler; evaluating its source');
    await page.evaluateScript(await cfg.readSource(cfg.crawlerPath));
    if (!(await page.evaluate(crawlerInstalled, null))) throw new IngestError('crawl_failed', 'the crawler did not install in the page');
  }
  let timer: ReturnType<typeof setTimeout> | null = null;
  const timedOut = new Promise<never>((_, reject) => {
    timer = setTimeout(
      () => reject(new IngestError('crawl_failed', `the crawl timed out after ${Math.round(cfg.crawlTimeoutMs / 1000)} s`)),
      cfg.crawlTimeoutMs,
    );
  });
  let result: { run_id?: unknown; log?: unknown };
  try {
    result = (await Promise.race([page.evaluate(crawlInPage, args), timedOut])) as { run_id?: unknown; log?: unknown };
  } finally {
    if (timer !== null) clearTimeout(timer);
  }
  if (result?.run_id !== args.runId) throw new IngestError('crawl_failed', 'the crawler returned another run id');
  const posts = Array.isArray(result.log) ? (result.log as [string, number][]) : [];
  const failed = posts.filter(([, status]) => !(Number(status) >= 200 && Number(status) <= 299));
  if (failed.length > 0) throw new IngestError('crawl_failed', `bb_raw_put refused ${failed.length} post(s)`);
  if (!posts.some(([name]) => name === 'calendar')) throw new IngestError('crawl_failed', 'the crawl posted no calendar row');
  return posts.length;
}

async function waitForFold(deps: IngestDeps, requestId: string): Promise<string | null> {
  const deadline = deps.clock.now() + deps.config.foldWaitMs;
  for (;;) {
    const outcome = await deps.rpc.ingestOutcome(requestId);
    if (outcome && outcome.status !== 'running') return outcome.status;
    const left = deadline - deps.clock.now();
    if (left <= 0) return null;
    await deps.clock.sleep(Math.min(deps.config.foldPollMs, left));
  }
}

/** Claims and runs one student's crawl if one is queued. Returns what happened, for the log and tests. */
export async function runIngestOnce(deps: IngestDeps): Promise<{ requestId: string; outcome: IngestOutcome } | null> {
  const { rpc, log } = deps;
  const claim = await rpc.ingestClaim();
  if (!claim) return null;
  const { requestId, ownerId } = claim;
  log(`ingest: claimed sync ${requestId}`);

  const fail = async (outcome: IngestOutcome, line: string): Promise<{ requestId: string; outcome: IngestOutcome }> => {
    await rpc.ingestClose(requestId, 'failed', { lines: [line], error: outcome });
    log(`ingest: sync ${requestId} failed: ${outcome}`);
    return { requestId, outcome };
  };

  const ctx = await rpc.ingestContext(requestId);
  if (!ctx || ctx.ownerId !== ownerId) return fail('error', 'the request changed hands');
  if (!ctx.bbTermName || !ctx.startDate || !ctx.endDate) return fail('no_term', 'no active term with a Blackboard name');
  let window: { since: string; until: string };
  try {
    window = crawlWindow(ctx.startDate, ctx.endDate);
  } catch {
    return fail('no_term', 'the active term has no usable dates');
  }

  const session = await deps.open(ownerId);
  try {
    const alive = await session.probe();
    if (alive === 'dead') {
      await rpc.ingestSigninLapsed(requestId);
      return await fail('signin_needed', 'Blackboard signed this account out; sign in again from Connections');
    }
    if (alive === 'error') return await fail('blackboard_unreachable', 'Blackboard did not answer');

    const page = session.crawl;
    if (!page.currentUrl().startsWith(deps.config.blackboardOrigin)) await page.goto(`${deps.config.blackboardOrigin}/ultra/`);
    const userId = await page.evaluate(whoAmI, null);
    if (!userId || !BB_USER_ID.test(userId)) return await fail('signin_needed', 'Blackboard did not say who is signed in');

    const runId = (deps.mintRunId ?? randomUUID)();
    if (!(await rpc.ingestRegister(requestId, runId))) return await fail('register_refused', 'the run id was refused');

    const posted = await crawl(
      page,
      { userId, supabaseUrl: deps.config.supabaseUrl, anonKey: deps.config.anonKey, termName: ctx.bbTermName, runId, ...window },
      deps.config,
      log,
    );
    log(`ingest: run ${runId} posted ${posted} rows`);

    const status = await waitForFold(deps, requestId);
    if (status === null) {
      // Left claimed: the transform may still fold it; connect_ingest_sweep fails it after 30 minutes.
      log(`ingest: sync ${requestId} not folded yet; left for the sweep`);
      return { requestId, outcome: 'fold_pending' };
    }
    // sync_runs.status: running | ok | partial | failed.
    if (status === 'failed') return await fail('fold_failed', `crawled ${posted} rows; the transform failed`);
    const lines = [`crawled ${posted} rows from Blackboard`];
    if (status === 'partial') lines.push('the transform finished with some stages failed');
    await rpc.ingestClose(requestId, 'done', { lines });
    return { requestId, outcome: 'done' };
  } catch (error) {
    if (error instanceof IngestError) return await fail(error.code, error.message);
    // Anything else may carry page text: only its type reaches the report.
    return await fail('error', `the crawl stopped (${error instanceof Error ? error.name : 'unknown'})`);
  } finally {
    await session.close();
  }
}

/**
 * The crawler runs inside a Blackboard page, so the key it posts with is visible to that page: it must be
 * the publishable key (or the legacy anon JWT), never a secret or service-role key. Refuses anything else.
 */
export function assertPublishableKey(key: string): void {
  if (key.startsWith('sb_publishable_')) return;
  if (key.startsWith('sb_secret_')) throw new IngestError('error', 'SB_ANON_KEY holds a secret key; the crawler takes the publishable key');
  const parts = key.split('.');
  if (parts.length === 3) {
    let role: unknown;
    try {
      role = (JSON.parse(Buffer.from(parts[1]!, 'base64url').toString('utf8')) as { role?: unknown }).role;
    } catch {
      role = undefined;
    }
    if (role === 'anon') return;
    throw new IngestError('error', 'SB_ANON_KEY is a JWT whose role is not anon');
  }
  throw new IngestError('error', 'SB_ANON_KEY is not a publishable key');
}
