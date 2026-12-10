import { describe, expect, it } from 'vitest';
import { needsOnboarding, readOnboardingProfile } from '@/lib/onboarding';

const client = (res: { data: unknown; error: unknown } | Error) => ({
  from: () => ({
    select: () => ({ limit: () => (res instanceof Error ? Promise.reject(res) : Promise.resolve(res)) }),
  }),
});

describe('first run (Phase 29)', () => {
  it('sends a new or half-done student to setup, never a finished one or the operator', () => {
    expect(needsOnboarding({ onboarding_state: 'new', is_operator: false })).toBe(true);
    expect(needsOnboarding({ onboarding_state: 'in_progress', is_operator: false })).toBe(true);
    expect(needsOnboarding({ onboarding_state: 'complete', is_operator: false })).toBe(false);
    expect(needsOnboarding({ onboarding_state: 'new', is_operator: true })).toBe(false);
    expect(needsOnboarding(null)).toBe(false);
  });

  it('reads the own profile row, and nothing when profiles is missing or the read fails', async () => {
    expect(await readOnboardingProfile(client({ data: [{ onboarding_state: 'new', is_operator: false }], error: null })))
      .toEqual({ onboarding_state: 'new', is_operator: false });
    expect(await readOnboardingProfile(client({ data: null, error: { code: '42P01' } }))).toBeNull();
    expect(await readOnboardingProfile(client({ data: [], error: null }))).toBeNull();
    expect(await readOnboardingProfile(client(new Error('network')))).toBeNull();
  });
});
