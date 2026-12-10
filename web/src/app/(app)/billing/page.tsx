import type { Metadata } from 'next';
import { BillingOverview } from '@/components/billing/BillingOverview';
import { TestModeNotice } from '@/components/billing/TestModeNotice';
import styles from '../Shell.module.css';

export const metadata: Metadata = {
  title: 'Plan and billing · bb2dash',
};

/**
 * `/billing` (Phase 31, brief 127): the plan in force, this month's AI use, the invoices. Stripe's
 * success URL lands here with `?checkout=success`. Next 16: `searchParams` is a promise.
 */
export default async function BillingPage({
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
          <h1 className={styles.title}>Plan and billing</h1>
        </div>
      </header>
      <TestModeNotice />
      <BillingOverview justCheckedOut={checkout === 'success'} />
    </>
  );
}
