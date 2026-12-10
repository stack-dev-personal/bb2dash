/**
 * Phase 30 against a real database: the runner's three calls (createAiRpc) and the router (createAiRouter)
 * over migrations 260-264, as the login role workspace_runner, with the real function signatures, a real
 * sealed box and the real list prices. Only the Messages API is scripted.
 *
 * Skipped unless BB2DASH_LOCALDB_URL names a superuser connection to Phase 28's local chain with 260-264
 * (scripts/tenancy-localdb/up.sh with EXTRA = 260-264), for example
 *   BB2DASH_LOCALDB_URL=postgres://supabase_admin:postgres@127.0.0.1:54322/postgres npx vitest run test/phase30-localdb.test.ts
 * Never point it at prod: everything runs in one transaction that is rolled back, but it inserts users and
 * turns the single-tenant bridge off inside that transaction.
 */

import Anthropic from '@anthropic-ai/sdk';
import sodium from 'libsodium-wrappers';
import pg from 'pg';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';

import { createAiRouter, createAiRpc, type RunnerKeyPair } from '../src/ai-route.js';
import type { QueryFn } from '../src/db.js';
import type { MessageStreamLike, StreamMessages } from '../src/providers/anthropic-api.js';
import type { Provider, TurnEvent, TurnInput } from '../src/providers/types.js';
import { sealSecret, toByteaHex } from '../src/secrets/sealed.js';

const URL = process.env.BB2DASH_LOCALDB_URL ?? '';
const RUNNER = 'workspace@test-30';
const A = '00000000-0000-4000-8000-0000000000a1';
const B = '00000000-0000-4000-8000-0000000000b1';
const C = '00000000-0000-4000-8000-0000000000c1';
const B_KEY = 'sk-ant-api03-localdb-test-key-not-real-q9Z8';
const APP_KEY = 'sk-ant-api03-app-key-not-real-0000';

/** One scripted Messages call (Sonnet, end_turn) with the given usage; records the key it was made for. */
function scriptedFor(seen: string[], usage: { input: number; output: number }): (apiKey: string) => StreamMessages {
  return (apiKey) => {
    seen.push(apiKey);
    return () => {
      const u = { input_tokens: usage.input, output_tokens: usage.output, cache_creation_input_tokens: 0, cache_read_input_tokens: 0 };
      const message = {
        id: 'msg_local', type: 'message', role: 'assistant', model: 'claude-sonnet-5-5',
        content: [{ type: 'text', text: 'From the syllabus: 10% a day.', citations: null }],
        stop_reason: 'end_turn', stop_sequence: null, usage: u,
      } as unknown as Anthropic.Message;
      const events = (async function* (): AsyncGenerator<Anthropic.MessageStreamEvent> {
        yield { type: 'message_start', message: { ...message, content: [], usage: { ...u, output_tokens: 1 } } } as unknown as Anthropic.MessageStreamEvent;
        yield { type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: 'From the syllabus: 10% a day.' } } as unknown as Anthropic.MessageStreamEvent;
        yield { type: 'message_delta', delta: { stop_reason: 'end_turn', stop_sequence: null }, usage: { output_tokens: u.output_tokens } } as unknown as Anthropic.MessageStreamEvent;
      })();
      const out: MessageStreamLike = { [Symbol.asyncIterator]: () => events, finalMessage: async () => message };
      return out;
    };
  };
}

/** A scripted call the API refuses with 401 (a revoked key). */
function refusingFor(seen: string[]): (apiKey: string) => StreamMessages {
  return (apiKey) => {
    seen.push(apiKey);
    return () => {
      const events = (async function* (): AsyncGenerator<Anthropic.MessageStreamEvent> {
        throw new Anthropic.AuthenticationError(401, { type: 'error', error: { type: 'authentication_error', message: 'invalid x-api-key' } }, 'invalid x-api-key', new Headers());
      })();
      const out: MessageStreamLike = { [Symbol.asyncIterator]: () => events, finalMessage: async () => { throw new Error('no message'); } };
      return out;
    };
  };
}

const input = (requestId: string): TurnInput => ({
  requestId, kind: 'answer', model: 'sonnet', prompt: 'Late work?', systemPrompt: 'You are the Workspace assistant.', budgetUsd: 1,
});

async function drain(provider: Provider, turn: TurnInput): Promise<TurnEvent[]> {
  const out: TurnEvent[] = [];
  for await (const event of provider.runTurn(turn, new AbortController().signal)) out.push(event);
  return out;
}

const noHost = async () => ({ tools: [], call: async () => ({ text: '', isError: true }), close: async () => undefined });
const cli: Provider = {
  id: 'claude-cli',
  async *runTurn() {
    yield { type: 'result', ok: true, errorCode: null, costUsd: 0.0123, claudeSessionId: null, model: 'claude-sonnet-5-5' } as TurnEvent;
  },
};

describe.skipIf(URL === '')('Phase 30 runner calls on the local chain (260-264)', () => {
  const client = new pg.Client({ connectionString: URL });
  const query: QueryFn = async (sql, params) => client.query(sql, params as unknown[] | undefined);
  const ids: Record<string, string> = {};
  let pair: RunnerKeyPair;
  const logs: string[] = [];

  async function asRunner<T>(fn: () => Promise<T>): Promise<T> {
    // Clear any signed-in user first: acting_owner() reads auth.uid() before the job's own setting.
    await query("select set_config('request.jwt.claims', '', true), set_config('request.jwt.claim.sub', '', true)");
    await query('set local role workspace_runner');
    try {
      return await fn();
    } finally {
      await query('reset role');
    }
  }

  async function asUser(uid: string, sql: string, params: unknown[] = []): Promise<void> {
    await query('set local role authenticated');
    await query("select set_config('request.jwt.claims', $1, true), set_config('request.jwt.claim.sub', $2, true)",
      [JSON.stringify({ sub: uid, role: 'authenticated' }), uid]);
    await query(sql, params);
    await query('reset role');
  }

  beforeAll(async () => {
    await sodium.ready;
    const kp = sodium.crypto_box_keypair();
    pair = { keyId: 'ai-v1', publicKey: kp.publicKey, privateKey: kp.privateKey };
    await client.connect();
    await query('begin');
    await query(`do $$ begin
      if to_regclass('public.tenancy_settings') is not null then execute 'update public.tenancy_settings set single_tenant_bridge = false'; end if;
      if to_regclass('public.invite_codes') is not null then execute $q$insert into public.invite_codes (code, max_uses) values ('PHASE30LOCAL', 3)$q$; end if;
    end $$`);
    await query(`insert into auth.users (id, email, aud, role, raw_user_meta_data) values
      ($1, 'operator30l@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE30LOCAL"}'),
      ($2, 'student-b30l@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE30LOCAL"}'),
      ($3, 'student-c30l@syr.edu', 'authenticated', 'authenticated', '{"invite_code":"PHASE30LOCAL"}')
      on conflict (id) do nothing`, [A, B, C]);
    await query('delete from public.ai_operator_cli_owners');
    await query("insert into public.ai_operator_cli_owners (owner_id, note) values ($1, 'localdb test operator')", [A]);

    // B's key, sealed the way the ai-key function seals it, stored and marked valid as service_role.
    const box = sealSecret(sodium, pair.publicKey, { v: 1, owner: B, kind: 'anthropic_api_key', secret: B_KEY });
    await query('set local role service_role');
    await query(`select set_config('request.jwt.claims', '{"role":"service_role"}', true), set_config('request.jwt.claim.sub', '', true)`);
    const stored = await query("select public.user_secret_store($1, 'anthropic_api_key', 'ai-v1', $2::bytea, 'q9Z8', 'unverified') as id",
      [B, toByteaHex(box)]);
    ids.secret = String(stored.rows[0]?.id);
    await query("select public.user_secret_mark($1::uuid, $2::uuid, 'valid')", [ids.secret, B]);
    await query('reset role');
    await asUser(B, "select public.ai_settings_set_mode('byok')");
    await asUser(A, "select public.ai_settings_set_mode('subscription_cli')");

    // Phase 31's function, stubbed: C's plan allows app_key under a US$ 0.001 cap, Haiku and Sonnet only.
    await query(`create function public.billing_entitlements(p_user uuid)
      returns table (plan_id text, ai_modes text[], ai_monthly_cap_usd_micros bigint, allowed_model_tiers text[], max_courses integer, status text)
      language sql stable as $$ select 'test', array['byok', 'app_key'], 1000::bigint, array['haiku', 'sonnet'], 6, 'active' $$`);
    await query('grant execute on function public.billing_entitlements(uuid) to tenant_job, authenticated');

    for (const [who, uid, conv, msg] of [['a', A, '00000000-0000-4000-8000-00000000da01', '00000000-0000-4000-8000-00000000fa01'],
                                         ['b', B, '00000000-0000-4000-8000-00000000db01', '00000000-0000-4000-8000-00000000fb01'],
                                         ['c', C, '00000000-0000-4000-8000-00000000dc01', '00000000-0000-4000-8000-00000000fc01']] as const) {
      await query("insert into public.workspace_conversations (id, owner_id, title) values ($1, $2, 'phase30 local')", [conv, uid]);
      await query("insert into public.workspace_messages (id, owner_id, conversation_id, role, content) values ($1, $2, $3, 'user', 'q')", [msg, uid, conv]);
      const r = await query(`insert into public.workspace_requests (owner_id, conversation_id, user_message_id, state, claimed_by)
                             values ($1, $2, $3, 'claimed', $4) returning id`, [uid, conv, msg, RUNNER]);
      ids[`req_${who}`] = String(r.rows[0]?.id);
      ids[`conv_${who}`] = conv;
    }
  });

  afterAll(async () => {
    await query('rollback').catch(() => undefined);
    await client.end();
  });

  const router = (streamerFor: (apiKey: string) => StreamMessages, appKey: string | null = null) => createAiRouter({
    rpc: createAiRpc(query),
    runnerName: RUNNER,
    cliProvider: cli,
    appKey: () => appKey,
    keyPairs: () => new Map([[pair.keyId, pair]]),
    sodium,
    openToolHost: noHost,
    streamerFor,
    log: (line) => logs.push(line),
  });

  it('byok: routes B to the frontier-api with B\'s own key, opened from the row, and records the turn at list price', async () => {
    const seen: string[] = [];
    const route = await asRunner(() => router(scriptedFor(seen, { input: 1000, output: 500 })).forRequest(ids.req_b!));
    expect(route.mode).toBe('byok');
    expect(route.refusal).toBeNull();
    expect(route.routes.mid.provider).toBe('frontier-api');
    expect(seen).toEqual([B_KEY]);
    const events = await asRunner(() => drain(route.providers['frontier-api'], input(ids.req_b!)));
    expect(events.at(-1)?.type).toBe('result');
    const rows = await query("select owner_id, billing_mode, provider, model, input_tokens, output_tokens, cost_usd_micros from public.ai_usage_events where request_id = $1", [ids.req_b]);
    // Sonnet 5.5 at US$ 2 / 10 per MTok: 1000 in + 500 out = 0.002 + 0.005 = US$ 0.007 = 7000 micros.
    expect(rows.rows).toEqual([{ owner_id: B, billing_mode: 'byok', provider: 'frontier-api', model: 'claude-sonnet-5-5', input_tokens: '1000', output_tokens: '500', cost_usd_micros: '7000' }]);
    const uses = await query('select count(*)::int as n from public.user_secret_uses where secret_id = $1', [ids.secret]);
    expect(uses.rows[0]?.n).toBeGreaterThanOrEqual(1);
    expect(logs.join('\n')).not.toContain(B_KEY);
  });

  it('subscription_cli: routes the operator to the CLI and records its reported cost', async () => {
    const route = await asRunner(() => router(scriptedFor([], { input: 1, output: 1 })).forRequest(ids.req_a!));
    expect(route.mode).toBe('subscription_cli');
    expect(route.routes.mid.provider).toBe('claude-cli');
    await asRunner(() => drain(route.providers['claude-cli'], input(ids.req_a!)));
    const rows = await query("select owner_id, billing_mode, cost_usd_micros from public.ai_usage_events where request_id = $1", [ids.req_a]);
    expect(rows.rows).toEqual([{ owner_id: A, billing_mode: 'subscription_cli', cost_usd_micros: '12300' }]);
  });

  it('app_key: routes C to the app key under the cap, clamps to the plan\'s tiers, and refuses once the month is spent', async () => {
    const seen: string[] = [];
    const route = await asRunner(() => router(scriptedFor(seen, { input: 400, output: 100 }), APP_KEY).forRequest(ids.req_c!));
    expect(route.mode).toBe('app_key');
    expect(seen).toEqual([APP_KEY]);
    expect(route.allowedTiers).toEqual(['low', 'mid']);
    expect(route.capRemainingUsd).toBeCloseTo(0.001, 9);
    // 400 in + 100 out of Sonnet = 0.0008 + 0.001 = US$ 0.0018, over the US$ 0.001 cap.
    await asRunner(() => drain(route.providers['frontier-api'], input(ids.req_c!)));
    const again = await asRunner(() => router(scriptedFor([], { input: 1, output: 1 }), APP_KEY).forRequest(ids.req_c!));
    expect(again.refusal).toBe('usage_limit');
    const month = await query('select cost_usd_micros, app_key_cost_usd_micros, byok_cost_usd_micros from public.ai_usage_month($1)', [C]);
    expect(month.rows).toEqual([{ cost_usd_micros: '1800', app_key_cost_usd_micros: '1800', byok_cost_usd_micros: '0' }]);
  });

  it('a key the API refuses is marked invalid, and B\'s next request is refused before anything runs', async () => {
    const seen: string[] = [];
    const route = await asRunner(() => router(refusingFor(seen)).forRequest(ids.req_b!));
    const events = await asRunner(() => drain(route.providers['frontier-api'], input(ids.req_b!)));
    const last = events.at(-1);
    expect(last?.type).toBe('result');
    const status = await query('select status from public.user_secrets where id = $1', [ids.secret]);
    expect(status.rows[0]?.status).toBe('invalid');
    const next = await asRunner(() => router(scriptedFor([], { input: 1, output: 1 })).forRequest(ids.req_b!));
    expect(next.refusal).toBe('provider_not_configured');
    expect(logs.join('\n')).not.toContain(B_KEY);
  });

  it('a request this runner does not hold gets no route', async () => {
    await query("update public.workspace_requests set claimed_by = 'workspace@someone-else' where id = $1", [ids.req_a]);
    await query('savepoint s');
    await expect(asRunner(() => router(scriptedFor([], { input: 1, output: 1 })).forRequest(ids.req_a!))).rejects.toThrow();
    await query('rollback to savepoint s');
    await query('reset role');
  });
});
