/**
 * The Anthropic Messages API provider (Phase 30): the path every owner who is not the operator runs on,
 * with their own API key ('byok') or the app's ('app_key'). Stored under the provider id 'frontier-api',
 * the slot migration 140 kept for a frontier model's API, so the frozen workspace_begin and message checks
 * need no change; the stored model column says which Claude model answered.
 *
 * Why not the claude CLI here: Anthropic's terms let a product run Claude Code only on each end user's own
 * credentials and forbid routing other users through a subscription (intake 122, R-2), so the app-paid and
 * bring-your-own modes call the Messages API with an API key. The CLI path (`claude-cli.ts`) stays the
 * operator's own.
 *
 * One turn is a manual tool loop (the pattern of the claude-api reference, "Streaming Manual Loop"): stream
 * a message, pass its text on as deltas, run its tool calls through the tool host (`mcp-tools.ts`: the same
 * MCP servers and allow-list as the CLI), send the results back, until the model ends the turn. Usage is
 * read from the stream's own events, so a turn stopped part-way is still metered. The turn is held to its
 * budget: before each call the output it may write is capped to what the budget has left at the model's
 * output price, and a call that cannot fit 256 tokens is not made ('budget_exceeded').
 *
 * Client: `@anthropic-ai/sdk` (MIT, https://github.com/anthropics/anthropic-sdk-typescript). The key is
 * handed in per turn from the router; it is never read from the environment (the runner refuses
 * ANTHROPIC_API_KEY at start, config.ts) and never logged.
 */

import Anthropic from '@anthropic-ai/sdk';

import { messageOf, type ErrorCode } from '../errors.js';
import { toStoredToolCall } from '../stream-json.js';
import type { OpenToolHost, ToolHost } from './mcp-tools.js';
import type { ModelUsage, Provider, ResultEvent, TurnEvent, TurnInput } from './types.js';

/** The CLI's model aliases, as the tiers and PLAN_MODEL name them, and the API model each means. */
export const API_MODEL_FOR_ALIAS: Readonly<Record<string, string>> = Object.freeze({
  haiku: 'claude-haiku-5-5',
  sonnet: 'claude-sonnet-5-5',
  opus: 'claude-opus-5-5',
});

/** At most this many model calls in one turn (tool rounds included). */
export const MAX_MODEL_CALLS = 8;
export const ANSWER_MAX_TOKENS = 16_000;
export const BACKGROUND_MAX_TOKENS = 2_048;
/** Below this much room in the budget, no further call is made. */
export const MIN_CALL_TOKENS = 256;

/** US$ per million tokens of one model, as `workspace_ai_route` returns them (migration 262's table). */
export interface ModelPrice {
  readonly input: number;
  readonly output: number;
  readonly cacheWrite: number;
  readonly cacheRead: number;
  readonly longThreshold: number | null;
  readonly longInput: number | null;
  readonly longOutput: number | null;
}

export type PriceTable = Readonly<Record<string, ModelPrice>>;

export const ZERO_USAGE: ModelUsage = Object.freeze({ inputTokens: 0, outputTokens: 0, cacheWriteTokens: 0, cacheReadTokens: 0 });

export function addUsage(a: ModelUsage, b: ModelUsage): ModelUsage {
  return {
    inputTokens: a.inputTokens + b.inputTokens,
    outputTokens: a.outputTokens + b.outputTokens,
    cacheWriteTokens: a.cacheWriteTokens + b.cacheWriteTokens,
    cacheReadTokens: a.cacheReadTokens + b.cacheReadTokens,
  };
}

/**
 * A call's cost in US$ at list price: the same sum as migration 262's ai_price_micros, here only to hold a
 * turn to its budget. Null for a model with no price (the turn is then refused before it starts).
 */
export function costUsd(prices: PriceTable, model: string, usage: ModelUsage): number | null {
  const p = prices[model];
  if (p === undefined) return null;
  const prompt = usage.inputTokens + usage.cacheWriteTokens + usage.cacheReadTokens;
  const long = p.longThreshold !== null && prompt > p.longThreshold;
  const input = long && p.longInput !== null ? p.longInput : p.input;
  const output = long && p.longOutput !== null ? p.longOutput : p.output;
  const micros = usage.inputTokens * input + usage.outputTokens * output + usage.cacheWriteTokens * p.cacheWrite + usage.cacheReadTokens * p.cacheRead;
  return micros / 1_000_000;
}

export function apiModelFor(alias: string): string {
  const mapped = API_MODEL_FOR_ALIAS[alias];
  if (mapped !== undefined) return mapped;
  if (/^claude-[a-z0-9.-]{1,60}$/.test(alias)) return alias;
  throw new Error(`anthropic-api: no API model for ${alias.slice(0, 40)}`);
}

/** The narrow part of a message stream the loop reads: its events, then the whole message. */
export interface MessageStreamLike extends AsyncIterable<Anthropic.MessageStreamEvent> {
  finalMessage(): Promise<Anthropic.Message>;
}

/** `client.messages.stream`, or a fake in tests. */
export type StreamMessages = (params: Anthropic.MessageStreamParams, options: { signal: AbortSignal }) => MessageStreamLike;

/** Where a user's key may be sent. Named here, so nothing in the environment can point the SDK elsewhere. */
export const ANTHROPIC_API_BASE_URL = 'https://api.anthropic.com';

/**
 * A stream function on a real client with this key. Retries are the SDK's own (2 by default). The base URL
 * is pinned (config.ts also refuses ANTHROPIC_BASE_URL at start); only a test passes another, a local mock.
 */
export function sdkStreamer(apiKey: string, fetchOptions: { maxRetries?: number; baseURL?: string } = {}): StreamMessages {
  const client = new Anthropic({ apiKey, baseURL: fetchOptions.baseURL ?? ANTHROPIC_API_BASE_URL, maxRetries: fetchOptions.maxRetries ?? 2 });
  return (params, options) => client.messages.stream(params, { signal: options.signal });
}

export interface AnthropicApiDeps {
  readonly stream: StreamMessages;
  readonly prices: PriceTable;
  readonly openToolHost: OpenToolHost;
  readonly log: (line: string) => void;
}

function usageOfStart(usage: Anthropic.Usage | undefined): ModelUsage {
  return {
    inputTokens: usage?.input_tokens ?? 0,
    outputTokens: usage?.output_tokens ?? 0,
    cacheWriteTokens: usage?.cache_creation_input_tokens ?? 0,
    cacheReadTokens: usage?.cache_read_input_tokens ?? 0,
  };
}

/** message_delta carries cumulative counts; a field it leaves out keeps the start's value. */
function usageAfterDelta(start: ModelUsage, delta: Anthropic.MessageDeltaUsage): ModelUsage {
  return {
    inputTokens: delta.input_tokens ?? start.inputTokens,
    outputTokens: delta.output_tokens ?? start.outputTokens,
    cacheWriteTokens: delta.cache_creation_input_tokens ?? start.cacheWriteTokens,
    cacheReadTokens: delta.cache_read_input_tokens ?? start.cacheReadTokens,
  };
}

/** The error code for an API failure; a refused key is marked so the router can record it. */
export function failureOf(error: unknown): { errorCode: ErrorCode; keyRejected: boolean } {
  if (error instanceof Anthropic.AuthenticationError || error instanceof Anthropic.PermissionDeniedError) {
    return { errorCode: 'provider_not_configured', keyRejected: true };
  }
  if (error instanceof Anthropic.RateLimitError) return { errorCode: 'usage_limit', keyRejected: false };
  return { errorCode: 'cli_error', keyRejected: false };
}

export function createAnthropicApiProvider(deps: AnthropicApiDeps): Provider {
  return {
    id: 'frontier-api',
    runTurn: (input, signal) => runApiTurn(deps, input, signal),
  };
}

async function* runApiTurn(deps: AnthropicApiDeps, input: TurnInput, signal: AbortSignal): AsyncGenerator<TurnEvent> {
  const model = apiModelFor(input.model);
  const answering = input.kind === 'answer';
  const end = (fields: Partial<ResultEvent> & Pick<ResultEvent, 'ok' | 'errorCode'>, usage: ModelUsage, reported: boolean, servedModel: string | null): ResultEvent => ({
    type: 'result',
    costUsd: costUsd(deps.prices, model, usage),
    claudeSessionId: null,
    model: servedModel,
    reported,
    usage,
    ...fields,
  });

  if (deps.prices[model] === undefined) {
    yield end({ ok: false, errorCode: 'provider_not_configured' }, ZERO_USAGE, true, null);
    return;
  }

  let host: ToolHost | null = null;
  if (answering && input.mcpConfig !== undefined) {
    try {
      host = await deps.openToolHost(input.mcpConfig, deps.log);
    } catch (error) {
      deps.log(`anthropic-api: the tool servers did not start: ${messageOf(error)}`);
      yield end({ ok: false, errorCode: 'cli_error' }, ZERO_USAGE, true, null);
      return;
    }
  }

  const messages: Anthropic.MessageParam[] = [{ role: 'user', content: input.prompt }];
  let total: ModelUsage = ZERO_USAGE;
  let servedModel: string | null = null;
  const price = deps.prices[model];
  try {
    for (let call = 0; call < MAX_MODEL_CALLS; call += 1) {
      const spent = costUsd(deps.prices, model, total) ?? 0;
      const room = input.budgetUsd - spent;
      const roomTokens = price.output > 0 ? Math.floor((room * 1_000_000) / price.output) : Number.MAX_SAFE_INTEGER;
      const maxTokens = Math.min(answering ? ANSWER_MAX_TOKENS : BACKGROUND_MAX_TOKENS, roomTokens);
      if (maxTokens < MIN_CALL_TOKENS) {
        yield end({ ok: false, errorCode: 'budget_exceeded' }, total, true, servedModel);
        return;
      }

      const params: Anthropic.MessageStreamParams = {
        model,
        max_tokens: maxTokens,
        system: [{ type: 'text', text: input.systemPrompt, cache_control: { type: 'ephemeral' } }],
        messages,
        output_config: { effort: answering ? 'medium' : 'low' },
        ...(host !== null && host.tools.length > 0 ? { tools: [...host.tools] } : {}),
        // The CLI runs its planning and summary turns with thinking off (F-1); Haiku 5.5 accepts that.
        ...(!answering && model === API_MODEL_FOR_ALIAS.haiku ? { thinking: { type: 'disabled' as const } } : {}),
      };

      let callUsage: ModelUsage = ZERO_USAGE;
      let message: Anthropic.Message;
      try {
        const stream = deps.stream(params, { signal });
        for await (const event of stream) {
          if (event.type === 'message_start') {
            callUsage = usageOfStart(event.message.usage);
            servedModel = event.message.model;
          } else if (event.type === 'message_delta') {
            callUsage = usageAfterDelta(callUsage, event.usage);
          } else if (event.type === 'content_block_delta' && event.delta.type === 'text_delta') {
            // An answer's text is streamed to the page; a planning or summary turn's caller reads its
            // output from the same deltas, as it does on the CLI path.
            yield { type: 'delta', text: event.delta.text };
          }
        }
        message = await stream.finalMessage();
        callUsage = usageOfStart(message.usage);
      } catch (error) {
        total = addUsage(total, callUsage);
        if (signal.aborted) {
          // The runner's own stop: its code decides the stored end (turn.ts, endingOf).
          yield end({ ok: false, errorCode: 'cancelled' }, total, false, servedModel);
          return;
        }
        const failure = failureOf(error);
        deps.log(`anthropic-api: the call failed (${failure.errorCode}): ${messageOf(error).slice(0, 200)}`);
        yield end({ ok: false, errorCode: failure.errorCode, keyRejected: failure.keyRejected }, total, true, servedModel);
        return;
      }
      total = addUsage(total, callUsage);
      servedModel = message.model;

      if (message.stop_reason === 'refusal') {
        yield end({ ok: false, errorCode: 'cli_error' }, total, true, servedModel);
        return;
      }
      if (message.stop_reason === 'pause_turn') {
        messages.push({ role: 'assistant', content: message.content });
        continue;
      }
      const toolUses = message.content.filter((block): block is Anthropic.ToolUseBlock => block.type === 'tool_use');
      if (toolUses.length === 0 || host === null) {
        yield end({ ok: true, errorCode: null }, total, true, servedModel);
        return;
      }
      if (message.stop_reason === 'max_tokens') {
        // A tool input cut off by the output cap is not run.
        yield end({ ok: false, errorCode: 'budget_exceeded' }, total, true, servedModel);
        return;
      }

      messages.push({ role: 'assistant', content: message.content });
      const results: Anthropic.ToolResultBlockParam[] = [];
      for (const use of toolUses) {
        yield { type: 'tool', id: use.id, call: toStoredToolCall(use.name, use.input, false) };
        const result = await host.call(use.name, use.input, signal);
        yield { type: 'tool', id: use.id, call: toStoredToolCall(use.name, use.input, !result.isError) };
        results.push({ type: 'tool_result', tool_use_id: use.id, content: result.text, ...(result.isError ? { is_error: true } : {}) });
      }
      // All results of one assistant message go back in one user message.
      messages.push({ role: 'user', content: results });
      if (signal.aborted) {
        yield end({ ok: false, errorCode: 'cancelled' }, total, false, servedModel);
        return;
      }
    }
    deps.log(`anthropic-api: the turn used its ${MAX_MODEL_CALLS} model calls`);
    yield end({ ok: false, errorCode: 'budget_exceeded' }, total, true, servedModel);
  } finally {
    if (host !== null) await host.close();
  }
}
