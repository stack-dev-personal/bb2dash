import type { Metadata } from 'next';
import { OnboardingWizard } from '@/components/connections/OnboardingWizard';

export const metadata: Metadata = {
  title: 'Set up · bb2dash',
};

/** New-user onboarding (Phase 29). Not linked from the shell until the sprint's phases meet on one branch. */
export default function OnboardingPage() {
  return <OnboardingWizard />;
}
