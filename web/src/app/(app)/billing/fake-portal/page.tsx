import type { Metadata } from 'next';
import { FakePortal } from '@/components/billing/FakePortal';
import { TestModeNotice } from '@/components/billing/TestModeNotice';
import styles from '../../Shell.module.css';

export const metadata: Metadata = {
  title: 'Manage billing · bb2dash',
};

/** `/billing/fake-portal` (Phase 31, brief 127): the fake provider's customer portal. */
export default function FakePortalPage() {
  return (
    <>
      <header className={styles.header}>
        <div className={styles.headerText}>
          <span className={styles.kicker}>Account</span>
          <h1 className={styles.title}>Manage billing</h1>
        </div>
      </header>
      <TestModeNotice />
      <FakePortal />
    </>
  );
}
