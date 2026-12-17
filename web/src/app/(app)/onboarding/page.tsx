import type { Metadata } from 'next';
import { TermOnboarding } from '@/components/onboarding/TermOnboarding';
import styles from '../Shell.module.css';

export const metadata: Metadata = {
  title: 'Terms and courses · bb2dash',
};

/**
 * /onboarding — the terms bb2dash knows, and next term's courses entered before Blackboard has
 * them (Phase 27, migration 230). Reached from the account menu.
 */
export default function OnboardingPage() {
  return (
    <>
      <header className={styles.header}>
        <div className={styles.headerText}>
          <span className={styles.kicker}>Set up</span>
          <h1 className={styles.title}>Terms and courses</h1>
        </div>
      </header>

      <TermOnboarding />
    </>
  );
}
