import type { Metadata } from 'next';
import { PlansScreen } from '@/components/billing/PlansScreen';
import { TestModeNotice } from '@/components/billing/TestModeNotice';
import styles from '../../Shell.module.css';

export const metadata: Metadata = {
  title: 'Plans · bb2dash',
};

/** `/billing/plans` (Phase 31, brief 127): compare and choose. Stripe's cancel URL lands here. */
export default async function PlansPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const query = await searchParams;
  const checkout = Array.isArray(query.checkout) ? query.checkout[0] : query.checkout;
  return (
    <>
      <header className={styles.header}>
        <div className={styles.headerText}>
          <span className={styles.kicker}>Account</span>
          <h1 className={styles.title}>Plans</h1>
        </div>
      </header>
      <TestModeNotice />
      <PlansScreen canceled={checkout === 'canceled'} />
    </>
  );
}
