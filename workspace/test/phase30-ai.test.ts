/**
 * Phase 30: the sealed-box module and its copy, the box-key file, the Anthropic API provider (text, the tool
 * loop, usage, the budget, a refused key, a stop), the MCP tool host, the router (the three modes, its
 * refusals, metering, the tier clamp) and a turn routed through it.
 */

import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import Anthropic from '@anthropic-ai/sdk';
import sodium from 'libsodium-wrappers';
import { beforeAll, describe, expect, it, vi } from 'vitest';

import {
  allowedTiersOf,
  clampTier,
  createAiRouter,
  pricesOf,
  type AiRpc,
  type RunnerKeyPair,
  type UsageEvent,
} from '../src/ai-route.js';
import {
  apiModelFor,
  costUsd,
  createAnthropicApiProvider,
  type MessageStreamLike,
  type PriceTable,
  type StreamMessages,
} from '../src/providers/anthropic-api.js';
import { openToolHostWith, resultText, type McpClientLike, type ToolHost } from '../src/providers/mcp-tools.js';
import type { Provider, ResultEvent, TurnEvent, TurnInput } from '../src/providers/types.js';
import { parseBoxKeys } from '../src/secrets/keys.js';
import { hintOf, keyIdFitsKind, openSecret, sealSecret, SealedSecretError, toBase64 } from '../src/secrets/sealed.js';
import { startTurn } from '../src/turn.js';
import { claimOf, contextJson } from './helpers/fakes.js';
import { turnHarness, useFakeClock } from './helpers/turn-harness.js';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const OWNER_B = '00000000-0000-4000-8000-0000000000b1';
const OWNER_C = '00000000-0000-4000-8000-0000000000c1';
const KEY = 'sk-ant-api03-test-key-not-real-a1B2';

beforeAll(async () => {
  await sodium.ready;
});

const PRICES: PriceTable = pricesOf({
  'claude-sonnet-5-5': { input: '2.000000', output: '10.000000', cache_write: '2.500000', cache_read: '0.100000', long_threshold: null, long_input: null, long_output: null },
  'claude-haiku-5-5': { input: 0.1, output: 0.5, cache_write: 0.125, cache_read: 0.01, long_threshold: 100000, long_input: 0.5, long_output: 2.5 },
  'claude-opus-5-5': { input: 4, output: 20, cache_write: 5, cache_read: 0.2, long_threshold: null, long_input: null, long_output: null },
});

const input = (overrides: Partial<TurnInput> = {}): TurnInput => ({
  requestId: '41',
  kind: 'answer',
  model: 'sonnet',
  prompt: 'What does the syllabus say about late work?',
  systemPrompt: 'You are the Workspace assistant.',
  budgetUsd: 1,
  ...overrides,
});

async function collect(events: AsyncIterable<TurnEvent>): Promise<TurnEvent[]> {
  const out: TurnEvent[] = [];
  for await (const event of events) out.push(event);
  return out;
}

const lastResult = (events: readonly TurnEvent[]): ResultEvent => {
  const last = events[events.length - 1];
  if (last?.type !== 'result') throw new Error('no result last');
  return last;
};

/** One scripted model call: its text, its tool calls, its stop reason and usage. */
interface ScriptedCall {
  readonly text?: string;
  readonly tools?: ReadonlyArray<{ id: string; name: string; input: unknown }>;
  readonly stop?: Anthropic.StopReason;
  readonly usage?: { input: number; output: number; cacheRead?: number };
  readonly error?: unknown;
}

function scripted(calls: readonly ScriptedCall[]): { stream: StreamMessages; params: Anthropic.MessageStreamParams[] } {
  const params: Anthropic.MessageStreamParams[] = [];
  let at = 0;
  const stream: StreamMessages = (p) => {
    params.push(structuredClone(p));
    const call = calls[at] ?? { text: '' };
    at += 1;
    const usage = { input_tokens: call.usage?.input ?? 10, output_tokens: call.usage?.output ?? 5, cache_creation_input_tokens: 0, cache_read_input_tokens: call.usage?.cacheRead ?? 0 };
    const content = [
      ...(call.text !== undefined ? [{ type: 'text', text: call.text, citations: null }] : []),
      ...(call.tools ?? []).map((tool) => ({ type: 'tool_use', id: tool.id, name: tool.name, input: tool.input })),
    ];
    const message = { id: `msg_${at}`, type: 'message', role: 'assistant', model: 'claude-sonnet-5-5', content, stop_reason: call.stop ?? (call.tools ? 'tool_use' : 'end_turn'), stop_sequence: null, usage } as unknown as Anthropic.Message;
    const events = async function* (): AsyncGenerator<Anthropic.MessageStreamEvent> {
      yield { type: 'message_start', message: { ...message, content: [], usage: { ...usage, output_tokens: 1 } } } as unknown as Anthropic.MessageStreamEvent;
      if (call.error !== undefined) throw call.error;
      if (call.text !== undefined) {
        yield { type: 'content_block_delta', index: 0, delta: { type: 'text_delta', text: call.text } } as unknown as Anthropic.MessageStreamEvent;
      }
      yield { type: 'message_delta', delta: { stop_reason: message.stop_reason, stop_sequence: null }, usage: { output_tokens: usage.output_tokens } } as unknown as Anthropic.MessageStreamEvent;
    };
    const iterable = events();
    const out: MessageStreamLike = {
      [Symbol.asyncIterator]: () => iterable,
      finalMessage: async () => message,
    };
    return out;
  };
  return { stream, params };
}

function fakeHost(answers: Record<string, string>): { host: ToolHost; calls: string[]; closed: () => boolean } {
  const calls: string[] = [];
  let closed = false;
  return {
    calls,
    closed: () => closed,
    host: {
      tools: Object.keys(answers).map((name) => ({ name, description: name, input_schema: { type: 'object' as const } })),
      call: async (name) => {
        calls.push(name);
        return { text: answers[name] ?? 'no such tool', isError: answers[name] === undefined };
      },
      close: async () => {
        closed = true;
      },
    },
  };
}

// =============================================================================================
describe('the sealed-box module', () => {
  it('is a byte-identical copy of supabase/functions/_shared/sealed.ts', () => {
    const shared = fs.readFileSync(path.join(HERE, '../../supabase/functions/_shared/sealed.ts'), 'utf8');
    const copy = fs.readFileSync(path.join(HERE, '../src/secrets/sealed.ts'), 'utf8');
    expect(copy).toBe(shared);
  });

  it('opens what it sealed for the same owner and kind, extra fields kept', () => {
    const pair = sodium.crypto_box_keypair();
    const box = sealSecret(sodium, pair.publicKey, { v: 1, owner: OWNER_B, kind: 'blackboard_password', secret: 'hunter2', netid: 'abc123' });
    expect(box.length).toBe(48 + new TextEncoder().encode(JSON.stringify({ v: 1, owner: OWNER_B, kind: 'blackboard_password', secret: 'hunter2', netid: 'abc123' })).length);
    const opened = openSecret(sodium, pair, box, { owner: OWNER_B, kind: 'blackboard_password' });
    expect(opened.secret).toBe('hunter2');
    expect(opened.netid).toBe('abc123');
  });

  it('refuses another owner, another kind, another key, and garbage', () => {
    const pair = sodium.crypto_box_keypair();
    const other = sodium.crypto_box_keypair();
    const box = sealSecret(sodium, pair.publicKey, { v: 1, owner: OWNER_B, kind: 'anthropic_api_key', secret: KEY });
    const reason = (fn: () => unknown): string => {
      try {
        fn();
        return 'opened';
      } catch (error) {
        expect(error).toBeInstanceOf(SealedSecretError);
        expect(String(error)).not.toContain(KEY);
        return (error as SealedSecretError).reason;
      }
    };
    expect(reason(() => openSecret(sodium, pair, box, { owner: OWNER_C, kind: 'anthropic_api_key' }))).toBe('owner_mismatch');
    expect(reason(() => openSecret(sodium, pair, box, { owner: OWNER_B, kind: 'blackboard_password' }))).toBe('kind_mismatch');
    expect(reason(() => openSecret(sodium, other, box, { owner: OWNER_B, kind: 'anthropic_api_key' }))).toBe('open_failed');
    const flipped = box.slice();
    flipped[60] = (flipped[60] ?? 0) ^ 1;
    expect(reason(() => openSecret(sodium, pair, flipped, { owner: OWNER_B, kind: 'anthropic_api_key' }))).toBe('open_failed');
    const notJson = sodium.crypto_box_seal(new TextEncoder().encode('not json'), pair.publicKey);
    expect(reason(() => openSecret(sodium, pair, notJson, { owner: OWNER_B, kind: 'anthropic_api_key' }))).toBe('not_json');
    expect(reason(() => sealSecret(sodium, pair.publicKey, { v: 1, owner: 'not-a-uuid', kind: 'anthropic_api_key', secret: KEY }))).toBe('bad_payload');
    expect(reason(() => sealSecret(sodium, pair.publicKey, { v: 1, owner: OWNER_B, kind: 'anthropic_api_key', secret: 'x'.repeat(9000) }))).toBe('too_large');
  });

  it('shows at most four characters, of a key only, and binds kinds to their workers', () => {
    expect(hintOf('anthropic_api_key', KEY)).toBe('a1B2');
    expect(hintOf('anthropic_api_key', 'short')).toBeNull();
    expect(hintOf('blackboard_password', 'a long password')).toBeNull();
    expect(keyIdFitsKind('ai-v1', 'anthropic_api_key')).toBe(true);
    expect(keyIdFitsKind('bb-v1', 'anthropic_api_key')).toBe(false);
    expect(keyIdFitsKind('ai-v1', 'blackboard_password')).toBe(false);
  });

  it('reads the box-key file, and refuses one that is malformed', () => {
    const pair = sodium.crypto_box_keypair();
    const file = JSON.stringify({ 'ai-v1': { public: toBase64(pair.publicKey), private: toBase64(pair.privateKey) } });
    const keys = parseBoxKeys(file);
    expect([...keys.keys()]).toEqual(['ai-v1']);
    expect(keys.get('ai-v1')?.privateKey).toEqual(pair.privateKey);
    expect(parseBoxKeys(null).size).toBe(0);
    expect(() => parseBoxKeys(JSON.stringify({ 'bb-v1': { public: 'x', private: 'y' } }))).toThrow(/ai-v/);
    expect(() => parseBoxKeys(JSON.stringify({ 'ai-v1': { public: toBase64(new Uint8Array(5)), private: toBase64(pair.privateKey) } }))).toThrow(/32-byte/);
  });
});

// =============================================================================================
describe('the Anthropic API provider', () => {
  const noTools = async (): Promise<ToolHost> => fakeHost({}).host;

  it('maps the tier aliases to the current models, and costs at list price', () => {
    expect(apiModelFor('haiku')).toBe('claude-haiku-5-5');
    expect(apiModelFor('opus')).toBe('claude-opus-5-5');
    expect(() => apiModelFor('gpt-9')).toThrow();
    expect(costUsd(PRICES, 'claude-sonnet-5-5', { inputTokens: 1_000_000, outputTokens: 1_000_000, cacheWriteTokens: 0, cacheReadTokens: 0 })).toBe(12);
    // Haiku over 100K prompt tokens: the long rate on every token (matches 262's guard: 102,500 micro-dollars).
    expect(costUsd(PRICES, 'claude-haiku-5-5', { inputTokens: 200_000, outputTokens: 1000, cacheWriteTokens: 0, cacheReadTokens: 0 })).toBeCloseTo(0.1025, 10);
  });

  it('streams the text, ends ok, and reports usage and cost', async () => {
    const { stream, params } = scripted([{ text: 'Late work loses 10% a day.', usage: { input: 1000, output: 100, cacheRead: 50 } }]);
    const provider = createAnthropicApiProvider({ stream, prices: PRICES, openToolHost: noTools, log: () => undefined });
    const events = await collect(provider.runTurn(input({ mcpConfig: '/run/workspace/mcp-41.json' }), new AbortController().signal));
    expect(events.filter((e) => e.type === 'delta').map((e) => (e as { text: string }).text).join('')).toBe('Late work loses 10% a day.');
    const end = lastResult(events);
    expect(end).toMatchObject({ ok: true, errorCode: null, model: 'claude-sonnet-5-5', reported: true, claudeSessionId: null });
    expect(end.usage).toEqual({ inputTokens: 1000, outputTokens: 100, cacheWriteTokens: 0, cacheReadTokens: 50 });
    expect(end.costUsd).toBeCloseTo((1000 * 2 + 100 * 10 + 50 * 0.1) / 1e6, 12);
    expect(params[0]).toMatchObject({ model: 'claude-sonnet-5-5', output_config: { effort: 'medium' } });
    expect(params[0]?.system).toEqual([{ type: 'text', text: 'You are the Workspace assistant.', cache_control: { type: 'ephemeral' } }]);
    expect(params[0]?.thinking).toBeUndefined();
  });

  it('runs a tool round through the host, sends every result back in one message, and closes the host', async () => {
    const { stream, params } = scripted([
      { text: 'Searching. ', tools: [{ id: 'toolu_1', name: 'mcp__bb2dash__search_materials', input: { q: 'late work', course: 'IST.323' } }, { id: 'toolu_2', name: 'mcp__bb2dash__get_material_text', input: { text_id: 77 } }] },
      { text: 'It loses 10% a day.' },
    ]);
    const fake = fakeHost({ mcp__bb2dash__search_materials: '[hit 77]', mcp__bb2dash__get_material_text: 'the passage' });
    const provider = createAnthropicApiProvider({ stream, prices: PRICES, openToolHost: async () => fake.host, log: () => undefined });
    const events = await collect(provider.runTurn(input({ mcpConfig: '/run/workspace/mcp-41.json' }), new AbortController().signal));
    expect(fake.calls).toEqual(['mcp__bb2dash__search_materials', 'mcp__bb2dash__get_material_text']);
    expect(fake.closed()).toBe(true);
    const toolEvents = events.filter((e) => e.type === 'tool');
    expect(toolEvents.map((e) => (e as { call: { ok: boolean } }).call.ok)).toEqual([false, true, false, true]);
    expect(toolEvents[1]).toMatchObject({ id: 'toolu_1', call: { tool: 'search_materials', query: 'late work', scope: 'IST.323', ok: true } });
    expect(params).toHaveLength(2);
    expect(params[1]?.tools?.map((t) => (t as { name: string }).name)).toEqual(['mcp__bb2dash__search_materials', 'mcp__bb2dash__get_material_text']);
    const last = params[1]?.messages[params[1].messages.length - 1];
    expect(last?.role).toBe('user');
    expect((last?.content as Anthropic.ToolResultBlockParam[]).map((b) => [b.tool_use_id, b.content])).toEqual([['toolu_1', '[hit 77]'], ['toolu_2', 'the passage']]);
    expect(lastResult(events)).toMatchObject({ ok: true, usage: { inputTokens: 20, outputTokens: 10 } });
  });

  it('holds a turn to its budget: the output cap shrinks, and a call that cannot fit is not made', async () => {
    const { stream, params } = scripted([
      { tools: [{ id: 'toolu_1', name: 'mcp__bb2dash__search_materials', input: { q: 'x' } }], usage: { input: 1000, output: 400 } },
      { text: 'never sent' },
    ]);
    const fake = fakeHost({ mcp__bb2dash__search_materials: 'hit' });
    const provider = createAnthropicApiProvider({ stream, prices: PRICES, openToolHost: async () => fake.host, log: () => undefined });
    // US$ 0.01 on Sonnet: 1,000 output tokens of room at first; after a call costing 0.002 + 0.004, 400 tokens.
    const events = await collect(provider.runTurn(input({ budgetUsd: 0.01, mcpConfig: 'f' }), new AbortController().signal));
    expect(params[0]?.max_tokens).toBe(1000);
    expect(params[1]?.max_tokens).toBe(400);
    const tight = scripted([{ tools: [{ id: 't', name: 'mcp__bb2dash__search_materials', input: { q: 'x' } }], usage: { input: 1000, output: 700 } }]);
    const p2 = createAnthropicApiProvider({ stream: tight.stream, prices: PRICES, openToolHost: async () => fakeHost({ mcp__bb2dash__search_materials: 'hit' }).host, log: () => undefined });
    const ended = lastResult(await collect(p2.runTurn(input({ budgetUsd: 0.01, mcpConfig: 'f' }), new AbortController().signal)));
    expect(ended).toMatchObject({ ok: false, errorCode: 'budget_exceeded' });
    expect(tight.params).toHaveLength(1);
    expect(events.length).toBeGreaterThan(0);
  });

  it('marks a refused key, maps a rate limit, and leaves a stop to the runner', async () => {
    const headers = new Headers();
    const refused = scripted([{ error: new Anthropic.AuthenticationError(401, { type: 'error', error: { type: 'authentication_error', message: 'invalid x-api-key' } }, 'invalid x-api-key', headers) }]);
    const p1 = createAnthropicApiProvider({ stream: refused.stream, prices: PRICES, openToolHost: noTools, log: () => undefined });
    expect(lastResult(await collect(p1.runTurn(input(), new AbortController().signal)))).toMatchObject({ ok: false, errorCode: 'provider_not_configured', keyRejected: true, usage: { inputTokens: 10 } });

    const limited = scripted([{ error: new Anthropic.RateLimitError(429, { type: 'error', error: { type: 'rate_limit_error', message: 'slow down' } }, 'slow down', headers) }]);
    const p2 = createAnthropicApiProvider({ stream: limited.stream, prices: PRICES, openToolHost: noTools, log: () => undefined });
    expect(lastResult(await collect(p2.runTurn(input(), new AbortController().signal)))).toMatchObject({ ok: false, errorCode: 'usage_limit' });

    const controller = new AbortController();
    controller.abort();
    const stopped = scripted([{ error: new Anthropic.APIUserAbortError() }]);
    const p3 = createAnthropicApiProvider({ stream: stopped.stream, prices: PRICES, openToolHost: noTools, log: () => undefined });
    expect(lastResult(await collect(p3.runTurn(input(), controller.signal)))).toMatchObject({ ok: false, errorCode: 'cancelled', reported: false });
  });

  it('runs a planning turn on Haiku with thinking off, low effort and a small output cap, offering no tool', async () => {
    const { stream, params } = scripted([{ text: '{"queries":[]}' }]);
    const opened = vi.fn(noTools);
    const provider = createAnthropicApiProvider({ stream, prices: PRICES, openToolHost: opened, log: () => undefined });
    await collect(provider.runTurn(input({ kind: 'plan', model: 'haiku', budgetUsd: 0.05 }), new AbortController().signal));
    expect(params[0]).toMatchObject({ model: 'claude-haiku-5-5', max_tokens: 2048, thinking: { type: 'disabled' }, output_config: { effort: 'low' } });
    expect(params[0]?.tools).toBeUndefined();
    expect(opened).not.toHaveBeenCalled();
  });

  it('refuses a model with no price before calling anything', async () => {
    const { stream, params } = scripted([]);
    const provider = createAnthropicApiProvider({ stream, prices: {}, openToolHost: noTools, log: () => undefined });
    expect(lastResult(await collect(provider.runTurn(input(), new AbortController().signal)))).toMatchObject({ ok: false, errorCode: 'provider_not_configured' });
    expect(params).toHaveLength(0);
  });
});

// =============================================================================================
describe('the MCP tool host', () => {
  const server = (tools: string[], seen: string[]): McpClientLike => ({
    listTools: async () => ({ tools: tools.map((name) => ({ name, description: `${name} tool`, inputSchema: { type: 'object', properties: {} } })) }),
    callTool: async (params) => {
      seen.push(params.name);
      return { content: [{ type: 'text', text: `${params.name}:${JSON.stringify(params.arguments)}` }, { type: 'image', data: 'x' }] };
    },
    close: async () => undefined,
  });

  it('offers only the allow-listed tools under their CLI names, and routes each call to its server', async () => {
    const seen: string[] = [];
    const host = await openToolHostWith(
      {
        mcpServers: {
          bb2dash: { command: 'node', args: [], env: {} },
          planner: { command: 'node', args: [], env: {} },
        },
      },
      async (name) => server(name === 'bb2dash' ? ['search_materials', 'get_material_text', 'delete_everything'] : ['propose_planner_change'], seen),
      () => undefined,
    );
    expect(host.tools.map((tool) => tool.name)).toEqual([
      'mcp__bb2dash__search_materials',
      'mcp__bb2dash__get_material_text',
      'mcp__planner__propose_planner_change',
    ]);
    const ok = await host.call('mcp__bb2dash__search_materials', { q: 'late' }, new AbortController().signal);
    expect(ok).toEqual({ text: 'search_materials:{"q":"late"}\n[image result left out]', isError: false });
    expect(await host.call('mcp__bb2dash__delete_everything', {}, new AbortController().signal)).toMatchObject({ isError: true });
    expect(await host.call('mcp__bb2dash__search_materials', 'not an object', new AbortController().signal)).toMatchObject({ isError: true });
    expect(seen).toEqual(['search_materials']);
  });

  it('cuts a long result', () => {
    expect(resultText([{ type: 'text', text: 'x'.repeat(70_000) }])).toHaveLength(60_000 + '\n[cut]'.length);
    expect(resultText('nope')).toBe('');
  });
});

// =============================================================================================
interface FakeAiRpc {
  readonly rpc: AiRpc;
  readonly usage: UsageEvent[];
  readonly rejected: string[];
  route: unknown;
}

function fakeAiRpc(route: unknown): FakeAiRpc {
  const fake: FakeAiRpc = {
    usage: [],
    rejected: [],
    route,
    rpc: {
      route: async () => fake.route,
      usagePut: async (_runner, _request, _conversation, event) => {
        fake.usage.push(event);
      },
      keyRejected: async (_runner, _request, _conversation, secretId) => {
        fake.rejected.push(secretId);
        return true;
      },
    },
  };
  return fake;
}

const cliResult: ResultEvent = { type: 'result', ok: true, errorCode: null, costUsd: 0.0123, claudeSessionId: null, model: 'claude-sonnet-5-5', reported: true };
const fakeCli: Provider = {
  id: 'claude-cli',
  runTurn: async function* () {
    yield { type: 'delta', text: 'from the CLI' };
    yield cliResult;
  },
};
const RAW_PRICES = {
  'claude-sonnet-5-5': { input: 2, output: 10, cache_write: 2.5, cache_read: 0.1, long_threshold: null, long_input: null, long_output: null },
  'claude-haiku-5-5': { input: 0.1, output: 0.5, cache_write: 0.125, cache_read: 0.01, long_threshold: 100000, long_input: 0.5, long_output: 2.5 },
};

describe('the router', () => {
  let pair: RunnerKeyPair;
  beforeAll(() => {
    const kp = sodium.crypto_box_keypair();
    pair = { keyId: 'ai-v1', publicKey: kp.publicKey, privateKey: kp.privateKey };
  });

  const routerWith = (fake: FakeAiRpc, extra: { appKey?: string | null; keys?: Map<string, RunnerKeyPair>; keysSeen?: string[] } = {}) =>
    createAiRouter({
      rpc: fake.rpc,
      runnerName: 'workspace@test',
      cliProvider: fakeCli,
      appKey: () => extra.appKey ?? null,
      keyPairs: () => extra.keys ?? new Map([['ai-v1', pair]]),
      sodium,
      openToolHost: async () => fakeHost({}).host,
      streamerFor: (apiKey) => {
        extra.keysSeen?.push(apiKey);
        return scripted([{ text: 'from the API', usage: { input: 100, output: 20 } }]).stream;
      },
      log: () => undefined,
    });

  it('keeps the operator on the CLI and records the CLI\'s own cost', async () => {
    const fake = fakeAiRpc({ owner_id: OWNER_B, mode: 'subscription_cli', model_tiers: ['haiku', 'sonnet', 'opus'], refusal: null, secret: null, prices: RAW_PRICES });
    const route = await routerWith(fake).forRequest('41');
    expect(route).toMatchObject({ mode: 'subscription_cli', refusal: null, allowedTiers: ['low', 'mid', 'high'] });
    expect(route.routes.mid).toEqual({ provider: 'claude-cli', model: 'sonnet' });
    await collect(route.providers['claude-cli'].runTurn(input(), new AbortController().signal));
    expect(fake.usage).toEqual([
      { billing_mode: 'subscription_cli', provider: 'claude-cli', model: 'claude-sonnet-5-5', turn_kind: 'answer', input_tokens: 0, output_tokens: 0, cache_write_tokens: 0, cache_read_tokens: 0, reported_cost_usd: 0.0123 },
    ]);
  });

  it('opens the owner\'s sealed key for byok, hands it only to the client, and meters the API turn', async () => {
    const box = sealSecret(sodium, pair.publicKey, { v: 1, owner: OWNER_B, kind: 'anthropic_api_key', secret: KEY });
    const fake = fakeAiRpc({ owner_id: OWNER_B, mode: 'byok', model_tiers: ['haiku', 'sonnet'], refusal: null, secret: { id: 'sec-1', key_id: 'ai-v1', ciphertext: toBase64(box) }, prices: RAW_PRICES });
    const keysSeen: string[] = [];
    const route = await routerWith(fake, { keysSeen }).forRequest('41');
    expect(route).toMatchObject({ mode: 'byok', refusal: null, allowedTiers: ['low', 'mid'] });
    expect(route.routes.high).toEqual({ provider: 'frontier-api', model: 'opus' });
    expect(keysSeen).toEqual([KEY]);
    const events = await collect(route.providers['frontier-api'].runTurn(input(), new AbortController().signal));
    expect(lastResult(events)).toMatchObject({ ok: true });
    expect(fake.usage).toEqual([
      { billing_mode: 'byok', provider: 'frontier-api', model: 'claude-sonnet-5-5', turn_kind: 'answer', input_tokens: 100, output_tokens: 20, cache_write_tokens: 0, cache_read_tokens: 0, reported_cost_usd: null },
    ]);
    // The CLI is out of reach on this route.
    expect(() => route.providers['claude-cli'].runTurn(input(), new AbortController().signal)).toThrow(/not configured/);
  });

  it('refuses a key sealed for another owner, one with no private key here, and an app key it does not hold', async () => {
    const box = sealSecret(sodium, pair.publicKey, { v: 1, owner: OWNER_C, kind: 'anthropic_api_key', secret: KEY });
    const stolen = fakeAiRpc({ owner_id: OWNER_B, mode: 'byok', model_tiers: ['sonnet'], refusal: null, secret: { id: 'sec-c', key_id: 'ai-v1', ciphertext: toBase64(box) }, prices: RAW_PRICES });
    expect((await routerWith(stolen).forRequest('41')).refusal).toBe('provider_not_configured');
    const rotated = fakeAiRpc({ owner_id: OWNER_C, mode: 'byok', model_tiers: ['sonnet'], refusal: null, secret: { id: 'sec-c', key_id: 'ai-v2', ciphertext: toBase64(box) }, prices: RAW_PRICES });
    expect((await routerWith(rotated).forRequest('41')).refusal).toBe('provider_not_configured');
    const app = fakeAiRpc({ owner_id: OWNER_C, mode: 'app_key', model_tiers: ['haiku'], refusal: null, secret: null, cap_remaining_usd_micros: 500000, prices: RAW_PRICES });
    expect((await routerWith(app).forRequest('41')).refusal).toBe('provider_not_configured');
    const withKey = await routerWith(app, { appKey: 'sk-ant-app' }).forRequest('41');
    expect(withKey).toMatchObject({ mode: 'app_key', refusal: null, capRemainingUsd: 0.5 });
  });

  it('passes the database\'s refusal through, and reports a key the API refused', async () => {
    const spent = fakeAiRpc({ owner_id: OWNER_C, mode: 'app_key', model_tiers: ['haiku'], refusal: 'usage_limit', secret: null, cap_remaining_usd_micros: 0, prices: RAW_PRICES });
    expect((await routerWith(spent).forRequest('41')).refusal).toBe('usage_limit');

    const box = sealSecret(sodium, pair.publicKey, { v: 1, owner: OWNER_B, kind: 'anthropic_api_key', secret: KEY });
    const fake = fakeAiRpc({ owner_id: OWNER_B, mode: 'byok', model_tiers: ['sonnet'], refusal: null, secret: { id: 'sec-1', key_id: 'ai-v1', ciphertext: toBase64(box) }, prices: RAW_PRICES });
    const router = createAiRouter({
      rpc: fake.rpc,
      runnerName: 'workspace@test',
      cliProvider: fakeCli,
      appKey: () => null,
      keyPairs: () => new Map([['ai-v1', pair]]),
      sodium,
      openToolHost: async () => fakeHost({}).host,
      streamerFor: () => scripted([{ error: new Anthropic.AuthenticationError(401, undefined, 'invalid x-api-key', new Headers()) }]).stream,
      log: () => undefined,
    });
    const route = await router.forJob('00000000-0000-4000-8000-00000000cc01');
    await collect(route.providers['frontier-api'].runTurn(input({ kind: 'rolling', model: 'haiku' }), new AbortController().signal));
    expect(fake.rejected).toEqual(['sec-1']);
  });

  it('clamps a tier to the plan', () => {
    expect(allowedTiersOf(['opus', 'haiku', 'nonsense'])).toEqual(['low', 'high']);
    expect(clampTier('high', ['low', 'mid'])).toBe('mid');
    expect(clampTier('mid', ['low'])).toBe('low');
    expect(clampTier('low', ['mid', 'high'])).toBe('mid');
    expect(clampTier('mid', [])).toBe('mid');
  });
});

// =============================================================================================
describe('a turn routed by its owner', () => {
  useFakeClock();
  const context = () => contextJson({ options: { depth: 'standard', format: 'plain', routine_id: null, course_display_id: null, course_ids: null } });

  it('closes a refused request before it begins, and runs nothing', async () => {
    const cli = vi.fn();
    const { fake, deps } = turnHarness(cli as never, {
      router: {
        forRequest: async () => ({ mode: 'app_key', refusal: 'usage_limit', routes: { low: { provider: 'frontier-api', model: 'haiku' }, mid: { provider: 'frontier-api', model: 'sonnet' }, high: { provider: 'frontier-api', model: 'opus' } }, providers: {} as never, allowedTiers: [], capRemainingUsd: 0 }),
        forJob: async () => {
          throw new Error('not here');
        },
      },
    });
    fake.context = context();
    const handle = startTurn(deps, claimOf());
    await vi.advanceTimersByTimeAsync(200);
    expect(await handle.done).toEqual({ state: 'failed', errorCode: 'usage_limit' });
    expect(fake.begins).toEqual([]);
    expect(fake.finishes.map((f) => [f.state, f.errorCode, f.content])).toEqual([['failed', 'usage_limit', '']]);
    expect(cli).not.toHaveBeenCalled();
  });

  it('begins on the owner\'s provider and allowed tier, plans and answers on it, within the month\'s allowance', async () => {
    const cli = vi.fn();
    const inputs: TurnInput[] = [];
    const api: Provider = {
      id: 'frontier-api',
      runTurn: async function* (turn) {
        inputs.push(turn);
        if (turn.kind === 'plan') yield { type: 'delta', text: '```json\n{"queries":[],"feed":{"from":null,"to":null}}\n```' };
        else yield { type: 'delta', text: 'API answer' };
        yield { type: 'result', ok: true, errorCode: null, costUsd: 0.001, claudeSessionId: null, model: 'claude-haiku-5-5', reported: true };
      },
    };
    const routes = { low: { provider: 'frontier-api', model: 'haiku' }, mid: { provider: 'frontier-api', model: 'sonnet' }, high: { provider: 'frontier-api', model: 'opus' } } as const;
    const { fake, deps } = turnHarness(cli as never, {
      router: {
        forRequest: async () => ({ mode: 'app_key', refusal: null, routes, providers: { 'claude-cli': api, ollama: api, 'frontier-api': api }, allowedTiers: ['low'], capRemainingUsd: 0.3 }),
        forJob: async () => {
          throw new Error('not here');
        },
      },
    });
    fake.context = context();
    const handle = startTurn(deps, claimOf());
    await vi.advanceTimersByTimeAsync(500);
    expect(await handle.done).toEqual({ state: 'done', errorCode: null });
    // Standard asks for mid; the plan allows only low (Haiku), so no planning turn runs and Haiku answers.
    expect(fake.begins).toEqual([{ requestId: '41', tier: 'low', provider: 'frontier-api', model: 'haiku' }]);
    expect(inputs.map((i) => [i.kind, i.model])).toEqual([['answer', 'haiku']]);
    expect(inputs[0]?.budgetUsd).toBeLessThanOrEqual(0.3);
    expect(cli).not.toHaveBeenCalled();
    expect(fake.finishes[0]?.content).toContain('API answer');
  });
});
