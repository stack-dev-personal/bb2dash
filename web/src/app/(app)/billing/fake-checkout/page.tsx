import type { Metadata } from 'next';
import { FakeCheckout } from '@/components/billing/FakeCheckout';
import { TestModeNotice } from '@/components/billing/TestModeNotice';
import styles from '../../Shell.module.css';

export const metadata: Metadata = {
  title: 'Checkout · bb2dash',
};

/** `/billing/fake-checkout?session=` (Phase 31, brief 127): the fake provider's checkout page. */
export default async function FakeCheckoutPage({
  searchParams,
}: {
  searchParams: Promise<Record<string, string | string[] | undefined>>;
}) {
  const query = await searchParams;
  const session = (Array.isArray(query.session) ? query.session[0] : query.session) ?? '';
  return (
    <>
      <header className={styles.header}>
        <div className={styles.headerText}>
          <span className={styles.kicker}>Checkout</span>
          <h1 className={styles.title}>Subscribe</h1>
        </div>
      </header>
      <TestModeNotice />
      <FakeCheckout sessionId={session} />
    </>
  );
}
