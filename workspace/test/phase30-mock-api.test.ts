/**
 * Phase 30: the Anthropic API provider through the real SDK (@anthropic-ai/sdk's client.messages.stream, its
 * HTTP, its server-sent-event parser, its error classes, its finalMessage accumulation) against a local HTTP
 * server that speaks the Messages streaming protocol. No key and no network: the server listens on
 * 127.0.0.1 and the client is pointed at it through sdkStreamer's baseURL, the one override of the pinned
 * https://api.anthropic.com.
 */

import fs from 'node:fs';
import http from 'node:http';
import type { AddressInfo } from 'node:net';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

import { afterAll, beforeAll, beforeEach, describe, expect, it } from 'vitest';

import { pricesOf } from '../src/ai-route.js';
import { ANTHROPIC_API_BASE_URL, createAnthropicApiProvider, sdkStreamer } from '../src/providers/anthropic-api.js';
import { openToolHost, type ToolHost } from '../src/providers/mcp-tools.js';
import type { ResultEvent, TurnEvent, TurnInput } from '../src/providers/types.js';

const KEY = 'sk-ant-api03-mock-server-key-not-real-x7Y6';
const PRICES = pricesOf({
  'claude-sonnet-5-5': { input: 2, output: 10, cache_write: 2.5, cache_read: 0.1, long_threshold: null, long_input: null, long_output: null },
  'claude-haiku-5-5': { input: 0.1, output: 0.5, cache_write: 0.125, cache_read: 0.01, long_threshold: 100000, long_input: 0.5, long_output: 2.5 },
});

/** What the server answers to one POST /v1/messages. */
type Reply =
  | { kind: 'stream'; text?: string; tool?: { id: string; name: string; input: unknown }; usage: { input: number; output: number; cacheRead?: number }; midStreamError?: boolean }
  | { kind: 'status'; status: number; type: string; message: string };

interface Seen {
  readonly url: string;
  readonly headers: http.IncomingHttpHeaders;
  readonly body: Record<string, unknown>;
}

const seen: Seen[] = [];
let replies: Reply[] = [];
let server: http.Server;
let baseURL = '';

function sse(res: http.ServerResponse, event: string, data: unknown): void {
  res.write(`event: ${event}\ndata: ${JSON.stringify(data)}\n\n`);
}

function answer(res: http.ServerResponse, reply: Reply, model: string): void {
  if (reply.kind === 'status') {
    res.writeHead(reply.status, { 'content-type': 'application/json', 'request-id': 'req_mock' });
    res.end(JSON.stringify({ type: 'error', error: { type: reply.type, message: reply.message } }));
    return;
  }
  res.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-cache', 'request-id': 'req_mock' });
  const usage = { input_tokens: reply.usage.input, output_tokens: 1, cache_creation_input_tokens: 0, cache_read_input_tokens: reply.usage.cacheRead ?? 0 };
  sse(res, 'message_start', { type: 'message_start', message: { id: 'msg_mock', type: 'message', role: 'assistant', model, content: [], stop_reason: null, stop_sequence: null, usage } });
  let index = 0;
  if (reply.text !== undefined) {
    sse(res, 'content_block_start', { type: 'content_block_start', index, content_block: { type: 'text', text: '' } });
    // Two deltas, so the provider's streaming (not only the final message) is what is checked.
    const half = Math.ceil(reply.text.length / 2);
    sse(res, 'content_block_delta', { type: 'content_block_delta', index, delta: { type: 'text_delta', text: reply.text.slice(0, half) } });
    if (reply.midStreamError === true) {
      sse(res, 'error', { type: 'error', error: { type: 'overloaded_error', message: 'Overloaded' } });
      res.end();
      return;
    }
    sse(res, 'content_block_delta', { type: 'content_block_delta', index, delta: { type: 'text_delta', text: reply.text.slice(half) } });
    sse(res, 'content_block_stop', { type: 'content_block_stop', index });
    index += 1;
  }
  if (reply.tool !== undefined) {
    sse(res, 'content_block_start', { type: 'content_block_start', index, content_block: { type: 'tool_use', id: reply.tool.id, name: reply.tool.name, input: {} } });
    sse(res, 'content_block_delta', { type: 'content_block_delta', index, delta: { type: 'input_json_delta', partial_json: JSON.stringify(reply.tool.input) } });
    sse(res, 'content_block_stop', { type: 'content_block_stop', index });
  }
  sse(res, 'message_delta', { type: 'message_delta', delta: { stop_reason: reply.tool !== undefined ? 'tool_use' : 'end_turn', stop_sequence: null }, usage: { output_tokens: reply.usage.output } });
  sse(res, 'message_stop', { type: 'message_stop' });
  res.end();
}

beforeAll(async () => {
  server = http.createServer((req, res) => {
    let raw = '';
    req.on('data', (chunk: Buffer) => { raw += chunk.toString('utf8'); });
    req.on('end', () => {
      const body = JSON.parse(raw || '{}') as Record<string, unknown>;
      seen.push({ url: req.url ?? '', headers: req.headers, body });
      const reply = replies.shift() ?? { kind: 'status', status: 500, type: 'api_error', message: 'no scripted reply' };
      answer(res, reply, typeof body.model === 'string' ? body.model : 'unknown');
    });
  });
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', resolve));
  baseURL = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
});

afterAll(async () => {
  await new Promise<void>((resolve) => server.close(() => resolve()));
});

beforeEach(() => {
  seen.length = 0;
  replies = [];
});

const turn = (overrides: Partial<TurnInput> = {}): TurnInput => ({
  requestId: '7', kind: 'answer', model: 'sonnet', prompt: 'Late work?', systemPrompt: 'You are the Workspace assistant.', budgetUsd: 1, ...overrides,
});

function hostWith(calls: Array<{ name: string; input: unknown }>): ToolHost {
  return {
    tools: [{ name: 'mcp__materials__search_materials', description: 'search', input_schema: { type: 'object', properties: { query: { type: 'string' } } } }],
    call: async (name, input) => {
      calls.push({ name, input });
      return { text: 'Syllabus p.3: late work loses 10% a day.', isError: false };
    },
    close: async () => undefined,
  };
}

async function run(input: TurnInput, host: ToolHost | null = null): Promise<{ events: TurnEvent[]; result: ResultEvent; logs: string[] }> {
  const logs: string[] = [];
  const provider = createAnthropicApiProvider({
    stream: sdkStreamer(KEY, { baseURL, maxRetries: 0 }),
    prices: PRICES,
    openToolHost: async () => {
      if (host === null) throw new Error('no host');
      return host;
    },
    log: (line) => logs.push(line),
  });
  const events: TurnEvent[] = [];
  for await (const event of provider.runTurn(input, new AbortController().signal)) events.push(event);
  const result = events.at(-1);
  if (result?.type !== 'result') throw new Error('no result last');
  return { events, result, logs };
}

describe('the API provider through the real SDK, against a local Messages server', () => {
  it('pins the base URL to Anthropic unless a test overrides it', () => {
    expect(ANTHROPIC_API_BASE_URL).toBe('https://api.anthropic.com');
  });

  it('streams an answer: the key as the bearer, the model id, streaming on, text deltas in order, usage summed by the SDK', async () => {
    replies = [{ kind: 'stream', text: 'Late work loses 10% a day.', usage: { input: 1200, output: 57, cacheRead: 300 } }];
    const { events, result, logs } = await run(turn());
    expect(seen).toHaveLength(1);
    expect(seen[0]!.url).toBe('/v1/messages');
    // SDK 1.x sends an API key as a bearer token (client.js apiKeyAuth), and nothing else that authenticates.
    expect(seen[0]!.headers.authorization).toBe(`Bearer ${KEY}`);
    expect(seen[0]!.headers['x-api-key']).toBeUndefined();
    expect(seen[0]!.headers['anthropic-version']).toBeTruthy();
    expect(seen[0]!.body).toMatchObject({ model: 'claude-sonnet-5-5', stream: true, output_config: { effort: 'medium' } });
    expect(events.filter((e) => e.type === 'delta').map((e) => (e.type === 'delta' ? e.text : '')).join('')).toBe('Late work loses 10% a day.');
    expect(result).toMatchObject({ ok: true, errorCode: null, model: 'claude-sonnet-5-5', usage: { inputTokens: 1200, outputTokens: 57, cacheWriteTokens: 0, cacheReadTokens: 300 } });
    // 1200 x 2 + 57 x 10 + 300 x 0.1 per million = 0.0024 + 0.00057 + 0.00003 = US$ 0.003
    expect(result.costUsd).toBeCloseTo(0.003, 9);
    expect(logs.join('\n')).not.toContain(KEY);
  });

  it('runs the tool loop: a tool_use streamed as JSON deltas, the tool called, its result sent back, then the answer', async () => {
    const calls: Array<{ name: string; input: unknown }> = [];
    replies = [
      { kind: 'stream', tool: { id: 'toolu_1', name: 'mcp__materials__search_materials', input: { query: 'late work' } }, usage: { input: 900, output: 30 } },
      { kind: 'stream', text: 'Ten percent a day [1].', usage: { input: 1500, output: 20 } },
    ];
    const { events, result } = await run(turn({ mcpConfig: '/tmp/mcp.json' }), hostWith(calls));
    expect(calls).toEqual([{ name: 'mcp__materials__search_materials', input: { query: 'late work' } }]);
    expect(seen).toHaveLength(2);
    expect((seen[0]!.body.tools as unknown[]).length).toBe(1);
    const second = seen[1]!.body.messages as Array<{ role: string; content: unknown }>;
    expect(second.map((m) => m.role)).toEqual(['user', 'assistant', 'user']);
    expect(second[2]!.content).toEqual([{ type: 'tool_result', tool_use_id: 'toolu_1', content: 'Syllabus p.3: late work loses 10% a day.' }]);
    expect(events.filter((e) => e.type === 'tool')).toHaveLength(2);
    expect(result).toMatchObject({ ok: true, usage: { inputTokens: 2400, outputTokens: 50 } });
  });

  it('a 401 from the API is a refused key: provider_not_configured and keyRejected, and the key is not logged', async () => {
    replies = [{ kind: 'status', status: 401, type: 'authentication_error', message: 'invalid x-api-key' }];
    const { result, logs } = await run(turn());
    expect(result).toMatchObject({ ok: false, errorCode: 'provider_not_configured', keyRejected: true });
    expect(logs.join('\n')).not.toContain(KEY);
  });

  it('a 403 is a refused key too', async () => {
    replies = [{ kind: 'status', status: 403, type: 'permission_error', message: 'not allowed' }];
    const { result } = await run(turn());
    expect(result).toMatchObject({ ok: false, errorCode: 'provider_not_configured', keyRejected: true });
  });

  it('a 429 is usage_limit and leaves the key alone', async () => {
    replies = [{ kind: 'status', status: 429, type: 'rate_limit_error', message: 'slow down' }];
    const { result } = await run(turn());
    expect(result).toMatchObject({ ok: false, errorCode: 'usage_limit', keyRejected: false });
  });

  it('an error event in the middle of the stream ends the turn as cli_error, after the text it had streamed', async () => {
    replies = [{ kind: 'stream', text: 'Late work loses', usage: { input: 100, output: 5 }, midStreamError: true }];
    const { events, result } = await run(turn());
    expect(events.some((e) => e.type === 'delta')).toBe(true);
    expect(result).toMatchObject({ ok: false, errorCode: 'cli_error', keyRejected: false });
  });

  it('a planning turn on Haiku runs with effort low and thinking disabled', async () => {
    replies = [{ kind: 'stream', text: '{"queries":["late work"]}', usage: { input: 200, output: 12 } }];
    const { result } = await run(turn({ kind: 'plan', model: 'haiku' }));
    expect(seen[0]!.body).toMatchObject({ model: 'claude-haiku-5-5', output_config: { effort: 'low' }, thinking: { type: 'disabled' } });
    expect(result.ok).toBe(true);
  });
});

describe('the tool host over real MCP stdio (a stub materials server), and a turn through it', () => {
  const fixture = path.join(path.dirname(fileURLToPath(import.meta.url)), 'fixtures', 'stub-mcp-server.mjs');
  let dir = '';
  let config = '';

  beforeAll(() => {
    dir = fs.mkdtempSync(path.join(os.tmpdir(), 'phase30-mcp-'));
    config = path.join(dir, 'mcp.json');
    fs.writeFileSync(config, JSON.stringify({ mcpServers: { bb2dash: { command: process.execPath, args: [fixture], env: {} } } }));
  });

  afterAll(() => {
    fs.rmSync(dir, { recursive: true, force: true });
  });

  it('offers only the allowed tools, under their CLI names, and passes text results on', async () => {
    const logs: string[] = [];
    const host = await openToolHost(config, (line) => logs.push(line));
    try {
      expect(host.tools.map((t) => t.name).sort()).toEqual(['mcp__bb2dash__get_material_text', 'mcp__bb2dash__search_materials']);
      const signal = new AbortController().signal;
      expect(await host.call('mcp__bb2dash__search_materials', { query: 'late work' }, signal)).toEqual({ text: 'hits for late work\n[image result left out]', isError: false });
      expect(await host.call('mcp__bb2dash__get_material_text', { id: 'x' }, signal)).toEqual({ text: 'no such material', isError: true });
      expect((await host.call('mcp__bb2dash__drop_tables', {}, signal)).isError).toBe(true);
      expect(await host.call('mcp__bb2dash__search_materials', 'not an object', signal)).toEqual({ text: 'the tool input is not an object', isError: true });
    } finally {
      await host.close();
    }
    expect(logs).toEqual([]);
  });

  it('a config with no servers is refused', async () => {
    const bad = path.join(dir, 'bad.json');
    fs.writeFileSync(bad, JSON.stringify({ servers: {} }));
    await expect(Promise.resolve().then(() => openToolHost(bad, () => undefined))).rejects.toThrow(/no mcpServers/);
  });

  it('a whole answer: the SDK against the local Messages server, the tool run on the stdio server', async () => {
    replies = [
      { kind: 'stream', tool: { id: 'toolu_9', name: 'mcp__bb2dash__search_materials', input: { query: 'late work' } }, usage: { input: 800, output: 25 } },
      { kind: 'stream', text: 'Ten percent a day.', usage: { input: 1100, output: 15 } },
    ];
    const provider = createAnthropicApiProvider({ stream: sdkStreamer(KEY, { baseURL, maxRetries: 0 }), prices: PRICES, openToolHost, log: () => undefined });
    const events: TurnEvent[] = [];
    for await (const event of provider.runTurn(turn({ mcpConfig: config }), new AbortController().signal)) events.push(event);
    expect(events.at(-1)).toMatchObject({ type: 'result', ok: true, usage: { inputTokens: 1900, outputTokens: 40 } });
    expect((seen[0]!.body.tools as Array<{ name: string }>).map((t) => t.name).sort()).toEqual(['mcp__bb2dash__get_material_text', 'mcp__bb2dash__search_materials']);
    const back = (seen[1]!.body.messages as Array<{ content: unknown }>)[2]!.content;
    expect(back).toEqual([{ type: 'tool_result', tool_use_id: 'toolu_9', content: 'hits for late work\n[image result left out]' }]);
  });
});
