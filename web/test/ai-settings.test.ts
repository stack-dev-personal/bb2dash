/**
 * Phase 30: the pure half of the AI provider settings (`src/lib/ai-settings.ts`) and the key's trip to
 * the `ai-key` function (`saveAiKey`): the view is normalised without trusting it, money is shown from
 * micro-dollars, the key never goes anywhere but the function, and each refusal reads as a sentence.
 */

import { describe, expect, it, vi } from 'vitest';

vi.mock('@/lib/supabase/client', () => ({
  getSupabaseBrowserClient: () => ({
    auth: { getSession: async () => ({ data: { session: { access_token: 'user-jwt' } } }) },
  }),
}));
vi.mock('@/lib/supabase/env', () => ({
  supabaseUrl: () => 'https://project.test',
  supabaseAnonKey: () => 'anon-jwt',
}));

import {
  aiKeyErrorLine,
  capLine,
  capShare,
  formatUsd,
  keyShapeProblem,
  modeProblem,
  normalizeAiSettings,
  setModeErrorLine,
} from '@/lib/ai-settings';
import { saveAiKey } from '@/lib/queries.ai-settings';

const VIEW = {
  mode: 'app_key',
  chosen_mode: null,
  modes: ['byok', 'app_key', 'telepathy'],
  model_tiers: ['haiku', 'sonnet'],
  cap_usd_micros: 2000000,
  plan_known: true,
  key: { status: 'valid', hint: 'a1B2', created_at: '2026-12-01T00:00:00Z', verified_at: null, last_used_at: null, ciphertext: 'x' },
  month: '2026-12',
  usage: { cost_usd_micros: 1500000, app_key_cost_usd_micros: '500000', byok_cost_usd_micros: 1000000, input_tokens: 10, output_tokens: 5, calls: 2 },
};

describe('normalizeAiSettings', () => {
  it('keeps what it knows and drops the rest', () => {
    const s = normalizeAiSettings(VIEW)!;
    expect(s.mode).toBe('app_key');
    expect(s.chosenMode).toBeNull();
    expect(s.modes).toEqual(['byok', 'app_key']);
    expect(s.capMicros).toBe(2000000);
    expect(s.key).toEqual({ status: 'valid', hint: 'a1B2', createdAt: '2026-12-01T00:00:00Z', verifiedAt: null, lastUsedAt: null });
    expect(s.usage.appKeyCostMicros).toBe(500000);
  });
  it('reads a null cap as no cap, a bad key as none, and a non-object as nothing', () => {
    const s = normalizeAiSettings({ ...VIEW, cap_usd_micros: null, key: { status: 'revoked' }, usage: null })!;
    expect(s.capMicros).toBeNull();
    expect(s.key).toBeNull();
    expect(s.usage.calls).toBe(0);
    expect(normalizeAiSettings([])).toBeNull();
    expect(normalizeAiSettings('x')).toBeNull();
  });
});

describe('money and the cap', () => {
  it('formats micro-dollars', () => {
    expect(formatUsd(0)).toBe('$0.00');
    expect(formatUsd(12_000_000)).toBe('$12.00');
    expect(formatUsd(10_000)).toBe('$0.01');
    expect(formatUsd(1_000)).toBe('$0.001');
    expect(formatUsd(1)).toBe('under $0.0001');
    expect(formatUsd(250)).toBe('$0.0003');
  });
  it('words the cap and the share', () => {
    expect(capLine(null)).toBe('No monthly limit');
    expect(capLine(0)).toBe('Not included in your plan');
    expect(capLine(5_000_000)).toBe('$5.00 a month');
    expect(capShare(1, null)).toBeNull();
    expect(capShare(1, 0)).toBeNull();
    expect(capShare(500_000, 2_000_000)).toBe(0.25);
    expect(capShare(3, 2)).toBe(1);
  });
});

describe('modeProblem', () => {
  const base = normalizeAiSettings(VIEW)!;
  it('is quiet when answers can run', () => {
    expect(modeProblem(base)).toBeNull();
  });
  it('says the assistant is off with no mode, and why', () => {
    expect(modeProblem({ ...base, mode: null, modes: ['byok'] })).toMatch(/add your Anthropic API key/);
    expect(modeProblem({ ...base, mode: null })).toMatch(/pick how it is paid for/);
  });
  it('flags a rejected or unchecked key in byok, and a spent month in app_key', () => {
    expect(modeProblem({ ...base, mode: 'byok', key: { ...base.key!, status: 'invalid' } })).toMatch(/rejected/);
    expect(modeProblem({ ...base, mode: 'byok', key: null })).toMatch(/needs a working key/);
    expect(modeProblem({ ...base, usage: { ...base.usage, appKeyCostMicros: 2_000_000 } })).toMatch(/used up/);
  });
});

describe('the key', () => {
  it('checks the shape before anything is sent', () => {
    expect(keyShapeProblem('  ')).toMatch(/Paste/);
    expect(keyShapeProblem('sk-proj-abc')).toMatch(/starts with sk-ant-/);
    expect(keyShapeProblem('sk-ant-short')).toMatch(/whole/);
    expect(keyShapeProblem(`sk-ant-api03-${'a'.repeat(40)}`)).toBeNull();
  });
  it('words every refusal and says nothing was saved', () => {
    for (const code of ['key_rejected', 'bad_key_shape', 'not_configured', null]) {
      expect(aiKeyErrorLine(code, 500)).toMatch(/Nothing was saved/);
    }
    expect(setModeErrorLine('ai_settings_set_mode: add and test an Anthropic API key first')).toMatch(/working key/);
    expect(setModeErrorLine('ai_settings_set_mode: the plan does not include app_key')).toMatch(/plan/);
  });
  it('posts the trimmed key to the ai-key function under the user JWT, and only there', async () => {
    const key = `sk-ant-api03-${'b'.repeat(40)}`;
    const fetchImpl = vi.fn(async () => new Response(JSON.stringify({ status: 'valid', hint: 'bbbb' }), { status: 200 }));
    await expect(saveAiKey(`  ${key}\n`, fetchImpl as unknown as typeof fetch)).resolves.toEqual({ status: 'valid', hint: 'bbbb' });
    expect(fetchImpl).toHaveBeenCalledTimes(1);
    const [url, init] = fetchImpl.mock.calls[0] as unknown as [string, RequestInit];
    expect(url).toBe('https://project.test/functions/v1/ai-key');
    expect((init.headers as Record<string, string>).Authorization).toBe('Bearer user-jwt');
    expect(JSON.parse(String(init.body))).toEqual({ key });
  });
  it('turns a refusal into the sentence for its code', async () => {
    const fetchImpl = vi.fn(async () => new Response(JSON.stringify({ code: 'key_rejected', error: 'x' }), { status: 422 }));
    await expect(saveAiKey(`sk-ant-${'c'.repeat(30)}`, fetchImpl as unknown as typeof fetch)).rejects.toThrow(/did not accept/);
  });
});
