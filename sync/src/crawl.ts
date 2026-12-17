/**
 * Steps 5–7 of a pass: mint the run id, run crawler v5 inside the logged-in tab, and wait for the
 * scheduled transform to fold it.
 *
 * The crawler is `ingest/bb_crawler.js` as Phase 18 left it, injected with `addScriptTag`, then
 * `installCrawler({ userId: '_21025199_1', … })` and `runAll({ termNames, since, until, runId })`, the
 * call its header documents. Since Phase 27 (migration 230) the term names and the calendar window come
 * from `sync_crawl_scope()` (every planned and active term), not from a constant. The run id is minted here and registered before the crawl starts
 * (register-first, Phase 19), so the transform folds it only once its calendar row has landed.
 */

import { randomUUID } from 'node:crypto';

import { BLACKBOARD_ORIGIN } from './login.js';
import type { CrawlScope, RunOutcome, SyncRpc } from './db.js';

/** Stack's Blackboard user id, the one `skills/bb-sync/SKILL.md` §Inputs names. */
export const BB_USER_ID = '_21025199_1';
/** How long a pass waits for the fold before it leaves the row claimed for Phase 19's 30-minute rule. */
export const FOLD_WAIT_MS = 600_000;
/** R2 item 5: the most one in-page runAll may take before the pass fails it cleanly. */
export const CRAWL_TIMEOUT_MS = 900_000;
/** How often the fold wait reads `sync_run_outcome`; the transform tick runs every two minutes. */
export const FOLD_POLL_MS = 15_000;

const HTTP_SUCCESS_MIN = 200;
const HTTP_SUCCESS_MAX = 299;

export interface CrawlPage {
  currentUrl(): string;
  goto(url: string): Promise<void>;
  addScriptTag(path: string): Promise<void>;
  /** Run a function in the page with one serialisable argument. */
  evaluate<A, R>(fn: (arg: A) => R | Promise<R>, arg: A): Promise<R>;
  /** Run a script's source in the page (the fallback when a Content-Security-Policy blocks the tag). */
  evaluateScript(source: string): Promise<void>;
}

export interface CrawlOptions {
  runId: string;
  /** What sync_crawl_scope() returned for this pass. */
  scope: CrawlScope;
  supabaseUrl: string;
  anonKey: string;
  crawlerPath: string;
  readSource: (path: string) => Promise<string>;
  log: (line: string) => void;
  /** Defaults to CRAWL_TIMEOUT_MS. */
  timeoutMs?: number;
}

export interface CrawlLog {
  runId: string;
  posts: [string, number, string?][];
}

export class CrawlError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'CrawlError';
  }
}

export function mintRunId(): string {
  return randomUUID();
}

function isBlackboardPage(url: string): boolean {
  try {
    return new URL(url).origin === BLACKBOARD_ORIGIN;
  } catch {
    return false;
  }
}

interface CrawlArgs {
  userId: string;
  supabaseUrl: string;
  anonKey: string;
  termNames: string[];
  since: string | null;
  until: string | null;
  runId: string;
}

/* The two functions below run in the page, not in Node: they read the crawler from the page's
   global scope, where its top-level `function installCrawler` lands. */
type PageGlobal = { installCrawler?: (o: object) => { runAll: (o: object) => Promise<unknown> } };

function crawlerInstalled(): boolean {
  return typeof (globalThis as PageGlobal).installCrawler === 'function';
}

async function crawlInPage(a: CrawlArgs): Promise<unknown> {
  const bb = (globalThis as PageGlobal).installCrawler!({ userId: a.userId, supabaseUrl: a.supabaseUrl, anonKey: a.anonKey });
  // A null window leaves the crawler's own default in place.
  const window = a.since && a.until ? { since: a.since, until: a.until } : {};
  return bb.runAll({ termNames: a.termNames, runId: a.runId, ...window });
}

/** Inject the crawler, run every current-term course and the calendar, and check every post landed. */
export async function runCrawl(page: CrawlPage, opts: CrawlOptions): Promise<CrawlLog> {
  if (!isBlackboardPage(page.currentUrl())) await page.goto(`${BLACKBOARD_ORIGIN}/ultra/`);

  await page.addScriptTag(opts.crawlerPath);
  if (!(await page.evaluate(crawlerInstalled, null))) {
    opts.log('crawl: the script tag did not install the crawler (a Content-Security-Policy?); evaluating its source');
    await page.evaluateScript(await opts.readSource(opts.crawlerPath));
    if (!(await page.evaluate(crawlerInstalled, null))) throw new CrawlError('the crawler did not install in the page');
  }

  opts.log(`crawl: terms ${opts.scope.terms.length > 0 ? opts.scope.terms.join(', ') : '(none planned or active)'}`);
  const timeoutMs = opts.timeoutMs ?? CRAWL_TIMEOUT_MS;
  let timer: ReturnType<typeof setTimeout> | null = null;
  const timedOut = new Promise<never>((_, reject) => {
    timer = setTimeout(() => reject(new CrawlError(`the crawl timed out after ${Math.round(timeoutMs / 1000)} s`)), timeoutMs);
  });
  let result: { run_id?: unknown; log?: unknown };
  try {
    result = (await Promise.race([
      page.evaluate(crawlInPage, {
        userId: BB_USER_ID,
        supabaseUrl: opts.supabaseUrl,
        anonKey: opts.anonKey,
        termNames: opts.scope.terms,
        since: opts.scope.since,
        until: opts.scope.until,
        runId: opts.runId,
      }),
      timedOut,
    ])) as { run_id?: unknown; log?: unknown };
  } finally {
    if (timer !== null) clearTimeout(timer);
  }

  if (result?.run_id !== opts.runId) {
    throw new CrawlError(`runAll returned run ${JSON.stringify(result?.run_id)}, not the registered ${opts.runId}`);
  }
  const posts = Array.isArray(result.log) ? (result.log as [string, number, string?][]) : [];
  const failed = posts.filter(([, status]) => !(Number(status) >= HTTP_SUCCESS_MIN && Number(status) <= HTTP_SUCCESS_MAX));
  if (failed.length > 0) {
    throw new CrawlError(`bb_raw refused ${failed.length} post(s): ${failed.map(([n, s]) => `${n} ${s}`).join(', ')}`);
  }
  if (!posts.some(([name]) => name === 'calendar')) throw new CrawlError('runAll posted no calendar row');
  // Migration 231: a course Blackboard lists but refuses (a new term before it opens) is posted as one
  // 'course_locked' row and not crawled. Named here so the log says why a course has no content yet.
  const locked = posts.filter(([, , note]) => note === 'locked').map(([name]) => name);
  if (locked.length > 0) opts.log(`crawl: ${locked.length} course(s) locked on Blackboard, not crawled: ${locked.join(', ')}`);
  opts.log(`crawl: run ${opts.runId} posted ${posts.length} rows`);
  return { runId: opts.runId, posts };
}

export interface FoldWaitDeps {
  rpc: Pick<SyncRpc, 'runOutcome'>;
  sleep: (ms: number) => Promise<void>;
  now: () => number;
  timeoutMs?: number;
  pollMs?: number;
  /** A stopping runner gives up the wait at once; the row stays claimed, as on a timeout. */
  shouldStop?: () => boolean;
  /** Called on every poll: the fold wait is progress for the watchdog and the heartbeat (R2 item 5). */
  onPoll?: () => void;
}

/** Poll `sync_run_outcome` until the run is no longer running; null when FOLD_WAIT_MS runs out. */
export async function waitForFold(runId: string, deps: FoldWaitDeps): Promise<RunOutcome | null> {
  const timeout = deps.timeoutMs ?? FOLD_WAIT_MS;
  const poll = deps.pollMs ?? FOLD_POLL_MS;
  const deadline = deps.now() + timeout;
  for (;;) {
    deps.onPoll?.();
    const outcome = await deps.rpc.runOutcome(runId);
    if (outcome && outcome.status !== 'running') return outcome;
    const left = deadline - deps.now();
    if (left <= 0 || deps.shouldStop?.()) return null;
    await deps.sleep(Math.min(poll, left));
  }
}
