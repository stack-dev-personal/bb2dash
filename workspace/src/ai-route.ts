/**
 * Who pays for a turn, and with what (Phase 30). Before a request or a background job runs, the router asks
 * `workspace_ai_route` (migration 263) about the row the runner holds, and gets back the owner's mode:
 *
 *   subscription_cli  the operator's own `claude -p` path, as before Phase 30 (the claude-cli provider);
 *   app_key           the Messages API with the app's own key (a file secret), under the plan's monthly cap;
 *   byok              the Messages API with the owner's own key: a sealed box (260) only this runner's
 *                     private key opens, checked against the owner and kind it was read for.
 *
 * Or a refusal: no mode, no usable key, the plan dropped the mode ('provider_not_configured'), or the
 * app-key month is spent ('usage_limit'). The route's providers are wrapped so each turn's usage is recorded
 * with `workspace_ai_usage_put` for that owner, and a key the API refused is reported with
 * `workspace_ai_key_rejected` (so the settings page and the next request know). The plaintext key lives only
 * in this process, in the closure of that turn's client; it is never logged, stored or passed to a child.
 */

import type { QueryFn } from './db.js';
import type { ErrorCode } from './errors.js';
import { messageOf } from './errors.js';
import {
  createAnthropicApiProvider,
  sdkStreamer,
  type ModelPrice,
  type PriceTable,
  type StreamMessages,
} from './providers/anthropic-api.js';
import type { Providers } from './providers/index.js';
import type { OpenToolHost } from './providers/mcp-tools.js';
import { createOllamaProvider } from './providers/ollama.js';
import type { Provider, ProviderId, ResultEvent, TurnEvent, TurnInput } from './providers/types.js';
import { openSecret, fromBase64, type SodiumLike } from './secrets/sealed.js';
import { TIERS, type Tier, type TierRoute } from './tiers.js';

export const AI_MODES = ['subscription_cli', 'app_key', 'byok'] as const;
export type AiMode = (typeof AI_MODES)[number];

/** The plan's tier names (Phase 31's allowed_model_tiers) and the runner's tiers. */
const TIER_FOR_MODEL_TIER: Readonly<Record<string, Tier>> = { haiku: 'low', sonnet: 'mid', opus: 'high' };
const ALIAS_FOR_TIER: Readonly<Record<Tier, string>> = { low: 'haiku', mid: 'sonnet', high: 'opus' };

/** The three functions of 263, as typed calls. */
export interface AiRpc {
  route(runner: string, requestId: string | null, conversationId: string | null): Promise<unknown>;
  usagePut(runner: string, requestId: string | null, conversationId: string | null, event: UsageEvent): Promise<void>;
  keyRejected(runner: string, requestId: string | null, conversationId: string | null, secretId: string): Promise<boolean>;
}

export interface UsageEvent {
  readonly billing_mode: AiMode;
  readonly provider: ProviderId;
  readonly model: string;
  readonly turn_kind: TurnInput['kind'];
  readonly input_tokens: number;
  readonly output_tokens: number;
  readonly cache_write_tokens: number;
  readonly cache_read_tokens: number;
  readonly reported_cost_usd: number | null;
}

export function createAiRpc(query: QueryFn): AiRpc {
  return {
    async route(runner, requestId, conversationId) {
      const result = await query('select public.workspace_ai_route($1, $2::bigint, $3::uuid) as route', [runner, requestId, conversationId]);
      return result.rows[0]?.route ?? null;
    },
    async usagePut(runner, requestId, conversationId, event) {
      await query('select public.workspace_ai_usage_put($1, $2::bigint, $3::uuid, $4::jsonb)', [runner, requestId, conversationId, JSON.stringify(event)]);
    },
    async keyRejected(runner, requestId, conversationId, secretId) {
      const result = await query('select public.workspace_ai_key_rejected($1, $2::bigint, $3::uuid, $4::uuid) as marked', [
        runner,
        requestId,
        conversationId,
        secretId,
      ]);
      return result.rows[0]?.marked === true;
    },
  };
}

/** What a turn runs on, once routed. */
export interface OwnerRoute {
  readonly mode: AiMode | null;
  /** Null: run. Otherwise the code the request is closed with, before anything runs. */
  readonly refusal: ErrorCode | null;
  readonly routes: Readonly<Record<Tier, TierRoute>>;
  readonly providers: Providers;
  readonly allowedTiers: readonly Tier[];
  /** The app-key allowance left this month in US$, or null (no cap, or not app_key). */
  readonly capRemainingUsd: number | null;
}

export interface AiRouter {
  forRequest(requestId: string): Promise<OwnerRoute>;
  forJob(conversationId: string): Promise<OwnerRoute>;
}

export interface RunnerKeyPair {
  readonly keyId: string;
  readonly publicKey: Uint8Array;
  readonly privateKey: Uint8Array;
}

export interface AiRouterDeps {
  readonly rpc: AiRpc;
  readonly runnerName: string;
  /** The operator's provider: the claude CLI, as before Phase 30. */
  readonly cliProvider: Provider;
  /** The app's own API key (a file secret), or null when this runner has none. */
  readonly appKey: () => string | null;
  /** The runner's sealed-box key pairs by key_id ('ai-v1', ...), or empty when it holds none. */
  readonly keyPairs: () => ReadonlyMap<string, RunnerKeyPair>;
  readonly sodium: SodiumLike;
  readonly openToolHost: OpenToolHost;
  /** How a client for a key is made: the SDK in the container, a fake in tests. */
  readonly streamerFor?: (apiKey: string) => StreamMessages;
  readonly log: (line: string) => void;
}

interface RouteJson {
  readonly owner_id?: unknown;
  readonly mode?: unknown;
  readonly model_tiers?: unknown;
  readonly cap_remaining_usd_micros?: unknown;
  readonly secret?: unknown;
  readonly refusal?: unknown;
  readonly prices?: unknown;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

const finiteOr = (value: unknown, fallback: number | null): number | null => {
  const n = typeof value === 'string' ? Number(value) : value;
  return typeof n === 'number' && Number.isFinite(n) ? n : fallback;
};

/** The prices as 263 returns them (numerics may arrive as strings). */
export function pricesOf(value: unknown): PriceTable {
  if (!isRecord(value)) return {};
  const out: Record<string, ModelPrice> = {};
  for (const [model, row] of Object.entries(value)) {
    if (!isRecord(row)) continue;
    const input = finiteOr(row.input, null);
    const output = finiteOr(row.output, null);
    const cacheWrite = finiteOr(row.cache_write, null);
    const cacheRead = finiteOr(row.cache_read, null);
    if (input === null || output === null || cacheWrite === null || cacheRead === null) continue;
    out[model] = {
      input,
      output,
      cacheWrite,
      cacheRead,
      longThreshold: finiteOr(row.long_threshold, null),
      longInput: finiteOr(row.long_input, null),
      longOutput: finiteOr(row.long_output, null),
    };
  }
  return out;
}

/** The plan's model tiers as runner tiers, in tier order. */
export function allowedTiersOf(value: unknown): Tier[] {
  if (!Array.isArray(value)) return [];
  const named = new Set(value.flatMap((entry: unknown) => (typeof entry === 'string' && TIER_FOR_MODEL_TIER[entry] !== undefined ? [TIER_FOR_MODEL_TIER[entry]] : [])));
  return TIERS.filter((tier) => named.has(tier));
}

/**
 * The tier a turn runs on: the one the depth chose when the plan allows it, else the highest allowed tier
 * below it, else the lowest allowed tier. A plan with no tier leaves the choice as it is (the route then
 * refuses on its own).
 */
export function clampTier(chosen: Tier, allowed: readonly Tier[]): Tier {
  if (allowed.length === 0 || allowed.includes(chosen)) return chosen;
  const at = TIERS.indexOf(chosen);
  const below = allowed.filter((tier) => TIERS.indexOf(tier) < at);
  return below.length > 0 ? (below[below.length - 1] as Tier) : (allowed[0] as Tier);
}

function routesFor(provider: ProviderId): Record<Tier, TierRoute> {
  return {
    low: { provider, model: ALIAS_FOR_TIER.low },
    mid: { provider, model: ALIAS_FOR_TIER.mid },
    high: { provider, model: ALIAS_FOR_TIER.high },
  };
}

const refusedRoute = (refusal: ErrorCode, mode: AiMode | null): OwnerRoute => ({
  mode,
  refusal,
  routes: routesFor('claude-cli'),
  providers: { 'claude-cli': createOllamaProvider(), ollama: createOllamaProvider(), 'frontier-api': createOllamaProvider() },
  allowedTiers: [],
  capRemainingUsd: null,
});

type Target = { readonly requestId: string | null; readonly conversationId: string | null };

/** A provider whose result is recorded as usage (and a refused key reported) before it reaches the caller. */
function metered(provider: Provider, mode: AiMode, deps: AiRouterDeps, target: Target, secretId: string | null): Provider {
  return {
    id: provider.id,
    async *runTurn(input: TurnInput, signal: AbortSignal): AsyncGenerator<TurnEvent> {
      for await (const event of provider.runTurn(input, signal)) {
        if (event.type === 'result') await record(event, input);
        yield event;
      }
    },
  };

  async function record(result: ResultEvent, input: TurnInput): Promise<void> {
    const usage = result.usage ?? null;
    const anything = usage !== null ? usage.inputTokens + usage.outputTokens + usage.cacheWriteTokens + usage.cacheReadTokens > 0 : (result.costUsd ?? 0) > 0;
    if (anything) {
      const event: UsageEvent = {
        billing_mode: mode,
        provider: provider.id,
        model: result.model ?? input.model,
        turn_kind: input.kind,
        input_tokens: usage?.inputTokens ?? 0,
        output_tokens: usage?.outputTokens ?? 0,
        cache_write_tokens: usage?.cacheWriteTokens ?? 0,
        cache_read_tokens: usage?.cacheReadTokens ?? 0,
        reported_cost_usd: provider.id === 'claude-cli' ? result.costUsd : null,
      };
      try {
        await deps.rpc.usagePut(deps.runnerName, target.requestId, target.conversationId, event);
      } catch (error) {
        // The answer is kept; the miss is in the log, where a reconciliation against Anthropic's own usage
        // report would find it.
        deps.log(`usage not recorded (${input.kind}, ${event.model}): ${messageOf(error)}`);
      }
    }
    if (result.keyRejected === true && mode === 'byok' && secretId !== null) {
      try {
        await deps.rpc.keyRejected(deps.runnerName, target.requestId, target.conversationId, secretId);
        deps.log('the owner\'s API key was refused by Anthropic; it is marked invalid');
      } catch (error) {
        deps.log(`the refused key could not be marked: ${messageOf(error)}`);
      }
    } else if (result.keyRejected === true) {
      deps.log('the app\'s API key was refused by Anthropic: check the anthropic_app_api_key secret');
    }
  }
}

export function createAiRouter(deps: AiRouterDeps): AiRouter {
  const streamerFor = deps.streamerFor ?? ((apiKey: string) => sdkStreamer(apiKey));

  async function resolve(target: Target): Promise<OwnerRoute> {
    const raw = (await deps.rpc.route(deps.runnerName, target.requestId, target.conversationId)) as RouteJson | null;
    if (!isRecord(raw)) throw new Error('workspace_ai_route: no route came back');
    const mode = (AI_MODES as readonly unknown[]).includes(raw.mode) ? (raw.mode as AiMode) : null;
    const refusal = typeof raw.refusal === 'string' ? (raw.refusal as ErrorCode) : null;
    if (refusal !== null || mode === null) return refusedRoute(refusal ?? 'provider_not_configured', mode);
    const allowedTiers = allowedTiersOf(raw.model_tiers);
    const capMicros = finiteOr(raw.cap_remaining_usd_micros, null);
    const capRemainingUsd = capMicros === null ? null : capMicros / 1_000_000;

    if (mode === 'subscription_cli') {
      return {
        mode,
        refusal: null,
        routes: routesFor('claude-cli'),
        providers: { 'claude-cli': metered(deps.cliProvider, mode, deps, target, null), ollama: createOllamaProvider(), 'frontier-api': createOllamaProvider() },
        allowedTiers,
        capRemainingUsd: null,
      };
    }

    let apiKey: string | null;
    let secretId: string | null = null;
    if (mode === 'app_key') {
      apiKey = deps.appKey();
      if (apiKey === null) {
        deps.log('app_key mode, but this runner holds no anthropic_app_api_key secret');
        return refusedRoute('provider_not_configured', mode);
      }
    } else {
      const opened = openOwnerKey(raw, deps);
      if (opened === null) return refusedRoute('provider_not_configured', mode);
      ({ apiKey, secretId } = opened);
    }

    const api = createAnthropicApiProvider({ stream: streamerFor(apiKey), prices: pricesOf(raw.prices), openToolHost: deps.openToolHost, log: deps.log });
    return {
      mode,
      refusal: null,
      routes: routesFor('frontier-api'),
      // The CLI is not reachable from this route: a slip that asked for it would run nothing.
      providers: { 'claude-cli': createOllamaProvider(), ollama: createOllamaProvider(), 'frontier-api': metered(api, mode, deps, target, secretId) },
      allowedTiers,
      capRemainingUsd,
    };
  }

  return {
    forRequest: (requestId) => resolve({ requestId, conversationId: null }),
    forJob: (conversationId) => resolve({ requestId: null, conversationId }),
  };
}

/** The owner's key out of its sealed box, or null (logged without the key) when it cannot be used. */
function openOwnerKey(raw: RouteJson, deps: AiRouterDeps): { apiKey: string; secretId: string } | null {
  const secret = raw.secret;
  const owner = raw.owner_id;
  if (!isRecord(secret) || typeof secret.id !== 'string' || typeof secret.key_id !== 'string' || typeof secret.ciphertext !== 'string' || typeof owner !== 'string') {
    deps.log('byok mode, but the route carried no sealed key');
    return null;
  }
  const pair = deps.keyPairs().get(secret.key_id);
  if (pair === undefined) {
    deps.log(`byok mode, but this runner holds no private key ${secret.key_id.slice(0, 20)}`);
    return null;
  }
  try {
    const payload = openSecret(deps.sodium, pair, fromBase64(secret.ciphertext), { owner, kind: 'anthropic_api_key' });
    return { apiKey: payload.secret, secretId: secret.id };
  } catch (error) {
    deps.log(`the owner's sealed key could not be used: ${messageOf(error)}`);
    return null;
  }
}
