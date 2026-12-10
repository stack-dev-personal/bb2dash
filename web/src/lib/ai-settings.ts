/**
 * bb2dash — the AI provider settings (Phase 30), the pure half.
 *
 * `ai_settings_view()` (migration 264) returns one jsonb for the signed-in user:
 * the mode their Workspace answers run under, the modes their plan lets them
 * pick, the plan's tiers and app-key cap, their Anthropic key's status and last
 * four characters (never the key), and this month's spend in micro-dollars.
 * Nothing in it is trusted: `normalizeAiSettings` drops what it does not know
 * rather than guessing a line for it.
 *
 * Money is micro-dollars (US$ x 10^-6) end to end, as the database keeps it;
 * this module turns it into dollars only for display.
 */

import { asRecord } from './json-record';

export type AiMode = 'byok' | 'app_key' | 'subscription_cli';
export type AiKeyStatus = 'unverified' | 'valid' | 'invalid';
export type ModelTier = 'haiku' | 'sonnet' | 'opus';

const MODES: readonly AiMode[] = ['byok', 'app_key', 'subscription_cli'];
const KEY_STATUSES: readonly AiKeyStatus[] = ['unverified', 'valid', 'invalid'];
const TIERS: readonly ModelTier[] = ['haiku', 'sonnet', 'opus'];

export interface AiKeyFacts {
  status: AiKeyStatus;
  hint: string | null;
  createdAt: string | null;
  verifiedAt: string | null;
  lastUsedAt: string | null;
}

export interface AiUsage {
  costMicros: number;
  appKeyCostMicros: number;
  byokCostMicros: number;
  inputTokens: number;
  outputTokens: number;
  calls: number;
}

export interface AiSettings {
  /** The mode answers run under now; null when none is set up (the runner refuses). */
  mode: AiMode | null;
  /** The mode the user picked, or null when they never picked one (the default applies). */
  chosenMode: AiMode | null;
  /** The modes the user may pick, in the page's order. */
  modes: AiMode[];
  modelTiers: ModelTier[];
  /** The plan's monthly cap on app-key spend: null = no cap, 0 = none. */
  capMicros: number | null;
  /** False while the billing layer does not exist yet (the built-in default plan applies). */
  planKnown: boolean;
  key: AiKeyFacts | null;
  /** 'YYYY-MM', UTC. */
  month: string;
  usage: AiUsage;
}

const oneOf = <T extends string>(list: readonly T[], value: unknown): T | null =>
  typeof value === 'string' && (list as readonly string[]).includes(value) ? (value as T) : null;

const listOf = <T extends string>(list: readonly T[], value: unknown): T[] =>
  Array.isArray(value) ? value.map((v) => oneOf(list, v)).filter((v): v is T => v !== null) : [];

const count = (value: unknown): number => {
  const n = typeof value === 'number' ? value : typeof value === 'string' ? Number(value) : NaN;
  return Number.isFinite(n) && n >= 0 ? n : 0;
};

const text = (value: unknown): string | null => (typeof value === 'string' && value !== '' ? value : null);

/** The view's jsonb as settings, or null when it is not an object at all. */
export function normalizeAiSettings(raw: unknown): AiSettings | null {
  const v = asRecord(raw);
  if (!v) return null;
  const k = asRecord(v.key);
  const keyStatus = k ? oneOf(KEY_STATUSES, k.status) : null;
  const u = asRecord(v.usage) ?? {};
  const cap = v.cap_usd_micros;
  return {
    mode: oneOf(MODES, v.mode),
    chosenMode: oneOf(MODES, v.chosen_mode),
    modes: listOf(MODES, v.modes),
    modelTiers: listOf(TIERS, v.model_tiers),
    capMicros: cap === null || cap === undefined ? null : count(cap),
    planKnown: v.plan_known === true,
    key:
      k && keyStatus
        ? {
            status: keyStatus,
            hint: text(k.hint),
            createdAt: text(k.created_at),
            verifiedAt: text(k.verified_at),
            lastUsedAt: text(k.last_used_at),
          }
        : null,
    month: text(v.month) ?? '',
    usage: {
      costMicros: count(u.cost_usd_micros),
      appKeyCostMicros: count(u.app_key_cost_usd_micros),
      byokCostMicros: count(u.byok_cost_usd_micros),
      inputTokens: count(u.input_tokens),
      outputTokens: count(u.output_tokens),
      calls: count(u.calls),
    },
  };
}

export const MODE_LABEL: Record<AiMode, string> = {
  byok: 'Your own Anthropic API key',
  app_key: 'Included with your plan',
  subscription_cli: "Operator's Claude subscription",
};

export const MODE_DETAIL: Record<AiMode, string> = {
  byok: 'Answers are billed to your Anthropic account. Your key is encrypted and never shown again.',
  app_key: 'Answers run on the app’s key, up to your plan’s monthly limit.',
  subscription_cli: 'Answers run through the Claude CLI on the operator’s own subscription. Only the operator can pick this.',
};

export const KEY_STATUS_LABEL: Record<AiKeyStatus, string> = {
  valid: 'Working',
  unverified: 'Saved, not yet checked',
  invalid: 'Rejected by Anthropic',
};

/** Micro-dollars as US dollars: cents for a cent or more, else up to four places (a hundredth of a cent). */
export function formatUsd(micros: number): string {
  const dollars = micros / 1_000_000;
  if (micros === 0) return '$0.00';
  if (dollars >= 0.01) return `$${dollars.toFixed(2)}`;
  if (micros < 100) return 'under $0.0001';
  return `$${dollars.toFixed(4).replace(/0+$/, '')}`;
}

/** The plan's cap in words. */
export function capLine(capMicros: number | null): string {
  if (capMicros === null) return 'No monthly limit';
  if (capMicros === 0) return 'Not included in your plan';
  return `${formatUsd(capMicros)} a month`;
}

/** The share of the cap spent, 0 to 1, or null when there is no finite cap. */
export function capShare(spentMicros: number, capMicros: number | null): number | null {
  if (capMicros === null || capMicros <= 0) return null;
  return Math.min(1, spentMicros / capMicros);
}

/** The same loose shape the `ai-key` function checks, so an obvious typo never leaves the page. */
export const KEY_SHAPE = /^sk-ant-[A-Za-z0-9_-]{20,256}$/;

export function keyShapeProblem(value: string): string | null {
  const key = value.trim();
  if (key === '') return 'Paste your key first.';
  if (!key.startsWith('sk-ant-')) return 'An Anthropic API key starts with sk-ant-.';
  if (!KEY_SHAPE.test(key)) return 'That does not look like a whole Anthropic API key.';
  return null;
}

/** The `ai-key` function's refusal codes, in words for this page. */
export function aiKeyErrorLine(code: string | null, status: number): string {
  switch (code) {
    case 'key_rejected':
      return 'Anthropic did not accept that key. Check it in the Anthropic Console and try again. Nothing was saved.';
    case 'bad_key_shape':
    case 'bad_body':
      return 'That does not look like an Anthropic API key. Nothing was saved.';
    case 'not_signed_in':
      return 'Your session has expired. Sign in again, then save the key.';
    case 'not_configured':
      return 'Keys cannot be saved right now: the server is not set up for them yet. Nothing was saved.';
    default:
      return `The key could not be saved (${status}). Nothing was saved.`;
  }
}

/** Postgres refusals from `ai_settings_set_mode`, in words. */
export function setModeErrorLine(message: string): string {
  if (/add and test an Anthropic API key first/.test(message)) return 'Save a working key before you pick this.';
  if (/plan does not include/.test(message)) return 'Your plan does not include this option.';
  if (/operator/.test(message)) return 'Only the operator can pick this.';
  return 'The choice could not be saved. Try again.';
}

/** What the page says above the choices when answers cannot run at all. */
export function modeProblem(s: AiSettings): string | null {
  if (s.mode === null) {
    return s.modes.includes('byok') && !s.modes.includes('app_key')
      ? 'The Workspace assistant is off until you add your Anthropic API key.'
      : 'The Workspace assistant is off until you pick how it is paid for.';
  }
  if (s.mode === 'byok' && s.key?.status !== 'valid') {
    return s.key?.status === 'invalid'
      ? 'Anthropic rejected your key, so the assistant is off. Save a new key.'
      : 'The assistant needs a working key. Save your key again to check it.';
  }
  if (s.mode === 'app_key') {
    const share = capShare(s.usage.appKeyCostMicros, s.capMicros);
    if (s.capMicros === 0 || share === 1) return 'This month’s included AI is used up. It resets on the 1st (UTC).';
  }
  return null;
}
