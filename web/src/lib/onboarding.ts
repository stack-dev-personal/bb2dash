/**
 * First run (Phase 29): a new account goes to /onboarding until it finishes or skips setup. Reads Phase 28's
 * `profiles.onboarding_state` ('new' | 'in_progress' | 'complete', 240), which the owner may update.
 *
 * The operator (Stack) is never sent there: 240 back-fills his profile with the default 'new', and his data
 * predates onboarding. Where `profiles` does not exist yet (prod before the tenancy cut-over) the read fails
 * and nobody is redirected: this is navigation only, never an access check.
 */

export type OnboardingState = 'new' | 'in_progress' | 'complete';

export interface OnboardingProfile {
  onboarding_state: OnboardingState;
  is_operator: boolean;
}

export function needsOnboarding(profile: OnboardingProfile | null): boolean {
  if (!profile || profile.is_operator) return false;
  return profile.onboarding_state !== 'complete';
}

interface ProfilesReader {
  from(table: 'profiles'): {
    select(cols: string): { limit(n: number): PromiseLike<{ data: unknown; error: unknown }> };
  };
}

/** The signed-in account's own profile row (row security returns only it), or null on any error. */
export async function readOnboardingProfile(client: unknown): Promise<OnboardingProfile | null> {
  try {
    const res = await (client as ProfilesReader).from('profiles').select('onboarding_state, is_operator').limit(1);
    if (res.error || !Array.isArray(res.data)) return null;
    const row = res.data[0] as Partial<OnboardingProfile> | undefined;
    if (!row || typeof row.onboarding_state !== 'string') return null;
    return { onboarding_state: row.onboarding_state as OnboardingState, is_operator: row.is_operator === true };
  } catch {
    return null;
  }
}
