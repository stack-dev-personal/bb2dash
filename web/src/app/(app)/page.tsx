import type { Metadata } from 'next';
import { redirect } from 'next/navigation';
import { needsOnboarding, readOnboardingProfile } from '@/lib/onboarding';
import { getSupabaseServerClient } from '@/lib/supabase/server';
import { Today } from './Today';

export const metadata: Metadata = {
  title: 'Today · bb2dash',
};

/**
 * Today (Home) — artboard 13-home-v2, owned by W-5.
 *
 * The whole screen (effort tracker, undated tray, status quick-edit, last-sync
 * line, course cards) is a client component so it can read live data through
 * the query layer and drive the click-to-select tracker + optimistic status
 * edits. The (app) layout supplies the top bar and the <main> wrapper.
 */
export default async function TodayPage() {
  // Phase 29: a new account lands on setup first (never the operator; see lib/onboarding.ts).
  if (needsOnboarding(await readOnboardingProfile(await getSupabaseServerClient()))) redirect('/onboarding');
  return <Today />;
}
