import { describe, expect, it } from 'vitest';

import {
  assertPublishableKey,
  crawlWindow,
  INGEST_DEFAULTS,
  runIngestOnce,
  type CrawlPage,
  type IngestContext,
  type IngestDeps,
  type IngestReport,
  type IngestRpc,
} from '../src/ingest.js';

const OWNER = '00000000-0000-4000-8000-0000000000f1';
const RUN = 'aaaaaaaa-2900-4000-8000-000000000001';

interface Calls {
  closes: { state: string; report: IngestReport }[];
  registered: string[];
  lapsed: number;
  closed: number;
  pageArgs: unknown[];
}

function harness(opts: {
  claim?: { requestId: string; ownerId: string } | null;
  ctx?: Partial<IngestContext> | null;
  probe?: 'alive' | 'dead' | 'error';
  userId?: string | null;
  register?: boolean;
  installs?: boolean;
  crawlResult?: unknown;
  crawlThrows?: Error;
  outcomes?: (string | null)[];
}) {
  const calls: Calls = { closes: [], registered: [], lapsed: 0, closed: 0, pageArgs: [] };
  const outcomes = [...(opts.outcomes ?? ['ok'])];
  let now = 0;
  const rpc: IngestRpc = {
    ingestClaim: async () => (opts.claim === undefined ? { requestId: '7', ownerId: OWNER } : opts.claim),
    ingestContext: async () =>
      opts.ctx === null
        ? null
        : { ownerId: OWNER, bbTermName: 'Spring 2027', startDate: '2027-01-20', endDate: '2027-05-10', ...opts.ctx },
    ingestRegister: async (_id, runId) => {
      calls.registered.push(runId);
      return opts.register ?? true;
    },
    ingestOutcome: async () => {
      const s = outcomes.length > 1 ? outcomes.shift()! : outcomes[0]!;
      return s === null ? null : { status: s };
    },
    ingestClose: async (_id, state, report) => {
      calls.closes.push({ state, report });
    },
    ingestSigninLapsed: async () => {
      calls.lapsed += 1;
    },
  };
  let installed = false;
  const page: CrawlPage = {
    currentUrl: () => 'about:blank',
    goto: async () => undefined,
    addScriptTag: async () => {
      installed = opts.installs ?? true;
    },
    evaluateScript: async () => undefined,
    evaluate: async (fn: (a: never) => unknown, arg: unknown) => {
      calls.pageArgs.push(arg);
      if (fn.name === 'crawlerInstalled') return installed as never;
      if (fn.name === 'whoAmI') return (opts.userId === undefined ? '_4242_1' : opts.userId) as never;
      if (opts.crawlThrows) throw opts.crawlThrows;
      return (opts.crawlResult ?? { run_id: RUN, log: [['IST.445', 201], ['calendar', 201]] }) as never;
    },
  };
  const deps: IngestDeps = {
    rpc,
    open: async () => ({ probe: async () => opts.probe ?? 'alive', crawl: page, close: async () => void (calls.closed += 1) }),
    clock: { now: () => now, sleep: async (ms) => void (now += ms) },
    log: () => undefined,
    config: {
      ...INGEST_DEFAULTS,
      blackboardOrigin: 'https://blackboard.syracuse.edu',
      supabaseUrl: 'https://example.invalid',
      anonKey: 'sb_publishable_test',
      crawlerPath: '/app/ingest/bb_crawler.js',
      readSource: async () => '',
    },
    mintRunId: () => RUN,
  };
  return { deps, calls };
}

describe('runIngestOnce', () => {
  it('does nothing when no student sync is queued', async () => {
    const { deps } = harness({ claim: null });
    expect(await runIngestOnce(deps)).toBeNull();
  });

  it('registers first, crawls with the account\'s own user id, term and window, then closes done', async () => {
    const { deps, calls } = harness({ outcomes: ['running', 'running', 'ok'] });
    expect(await runIngestOnce(deps)).toEqual({ requestId: '7', outcome: 'done' });
    expect(calls.registered).toEqual([RUN]);
    const crawlArg = calls.pageArgs.find((a) => a && typeof a === 'object' && 'termName' in (a as object)) as Record<string, string>;
    expect(crawlArg).toMatchObject({ userId: '_4242_1', termName: 'Spring 2027', runId: RUN, anonKey: 'sb_publishable_test' });
    expect(crawlArg.since).toBe('2026-12-30T00:00:00.000Z');
    expect(crawlArg.until).toBe('2027-05-31T00:00:00.000Z');
    expect(calls.closes).toEqual([{ state: 'done', report: { lines: ['crawled 2 rows from Blackboard'] } }]);
    expect(calls.closed).toBe(1);
  });

  it('a lapsed session marks the connection and fails without crawling or registering', async () => {
    const { deps, calls } = harness({ probe: 'dead' });
    expect((await runIngestOnce(deps))?.outcome).toBe('signin_needed');
    expect(calls.lapsed).toBe(1);
    expect(calls.registered).toEqual([]);
    expect(calls.closes[0]?.state).toBe('failed');
    expect(calls.closed).toBe(1);
  });

  it('Blackboard not answering fails as unreachable, not as a lapsed sign-in', async () => {
    const { deps, calls } = harness({ probe: 'error' });
    expect((await runIngestOnce(deps))?.outcome).toBe('blackboard_unreachable');
    expect(calls.lapsed).toBe(0);
  });

  it('no active term, or a context for someone else, fails before any browser opens', async () => {
    const a = harness({ ctx: { bbTermName: null } });
    expect((await runIngestOnce(a.deps))?.outcome).toBe('no_term');
    expect(a.calls.closed).toBe(0);
    const b = harness({ ctx: { ownerId: '00000000-0000-4000-8000-0000000000b1' } });
    expect((await runIngestOnce(b.deps))?.outcome).toBe('error');
    expect(b.calls.closed).toBe(0);
  });

  it('refuses a user id that is not Blackboard\'s shape', async () => {
    const { deps, calls } = harness({ userId: 'fakestu1' });
    expect((await runIngestOnce(deps))?.outcome).toBe('signin_needed');
    expect(calls.registered).toEqual([]);
  });

  it('a refused register stops before the crawl', async () => {
    const { deps, calls } = harness({ register: false });
    expect((await runIngestOnce(deps))?.outcome).toBe('register_refused');
    expect(calls.pageArgs.some((a) => a && typeof a === 'object' && 'termName' in (a as object))).toBe(false);
  });

  it('a refused post, a missing calendar row or another run id fails the crawl', async () => {
    for (const crawlResult of [
      { run_id: RUN, log: [['IST.445', 401], ['calendar', 201]] },
      { run_id: RUN, log: [['IST.445', 201]] },
      { run_id: 'bbbbbbbb-0000-4000-8000-000000000000', log: [['calendar', 201]] },
    ]) {
      const { deps } = harness({ crawlResult });
      expect((await runIngestOnce(deps))?.outcome).toBe('crawl_failed');
    }
  });

  it('a page error reaches the report only by its type, never its text', async () => {
    const { deps, calls } = harness({ crawlThrows: new TypeError('fakestu1 secret page text') });
    expect((await runIngestOnce(deps))?.outcome).toBe('error');
    expect(JSON.stringify(calls.closes)).not.toContain('fakestu1');
    expect(calls.closes[0]?.report.lines[0]).toContain('TypeError');
  });

  it('a partial fold closes done and says so', async () => {
    const { deps, calls } = harness({ outcomes: ['partial'] });
    expect((await runIngestOnce(deps))?.outcome).toBe('done');
    expect(calls.closes[0]?.report.lines).toEqual(['crawled 2 rows from Blackboard', 'the transform finished with some stages failed']);
  });

  it('a fold that fails closes failed; one that never comes is left for the sweep', async () => {
    const failed = harness({ outcomes: ['failed'] });
    expect((await runIngestOnce(failed.deps))?.outcome).toBe('fold_failed');
    const pending = harness({ outcomes: ['running'] });
    expect((await runIngestOnce(pending.deps))?.outcome).toBe('fold_pending');
    expect(pending.calls.closes).toEqual([]);
    expect(pending.calls.closed).toBe(1);
  });

  it('falls back to evaluating the source when the script tag is blocked', async () => {
    const { deps } = harness({ installs: false });
    expect((await runIngestOnce(deps))?.outcome).toBe('crawl_failed');
  });
});

describe('crawlWindow and the key check', () => {
  it('pads the term by three weeks and refuses bad dates', () => {
    expect(crawlWindow('2026-08-24', '2026-12-15')).toEqual({
      since: '2026-08-03T00:00:00.000Z',
      until: '2027-01-05T00:00:00.000Z',
    });
    expect(() => crawlWindow('2026-12-15', '2026-08-24')).toThrow(/usable dates/);
  });

  it('takes only a publishable key or an anon JWT', () => {
    const jwt = (role: string) =>
      `x.${Buffer.from(JSON.stringify({ role })).toString('base64url')}.y`;
    expect(() => assertPublishableKey('sb_publishable_abc')).not.toThrow();
    expect(() => assertPublishableKey(jwt('anon'))).not.toThrow();
    expect(() => assertPublishableKey('sb_secret_abc')).toThrow(/secret/);
    expect(() => assertPublishableKey(jwt('service_role'))).toThrow(/not anon/);
    expect(() => assertPublishableKey('plain')).toThrow(/not a publishable/);
  });
});
