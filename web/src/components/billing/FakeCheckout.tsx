'use client';

/**
 * /billing/fake-checkout?session=cs_fake_… (Phase 31, brief 127): the fake provider's stand-in for
 * Stripe's hosted Checkout page. It shows the order and takes a TEST card number only; the card never
 * leaves this page except as the number the `billing` function checks against Stripe's two test cards
 * (4242… pays, 4000 0000 0000 0002 is declined). Expiry and CVC are asked for the look and not sent.
 * With the Stripe provider this page answers "not available": Stripe's own page is used instead.
 */

import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { useState, type FormEvent } from 'react';
import { formatUsdCents } from '@/lib/billing';
import { useBillingAction, useFakeSession } from '@/lib/queries.billing';
import { queryErrorMessage } from '@/components/shared/QueryState';
import styles from './Billing.module.css';

export function FakeCheckout({ sessionId }: { sessionId: string }) {
  const router = useRouter();
  const session = useFakeSession(sessionId);
  const pay = useBillingAction();
  const [card, setCard] = useState('');
  const [expiry, setExpiry] = useState('');
  const [cvc, setCvc] = useState('');

  if (!sessionId) return <p className={styles.error}>No checkout session was given.</p>;
  if (session.isPending) return <p className={styles.muted}>Loading checkout…</p>;
  if (session.isError) {
    return (
      <p role="alert" className={styles.error}>
        {queryErrorMessage(session.error)}
      </p>
    );
  }
  const s = session.data;
  if (s.status !== 'open') {
    return (
      <div className={styles.locked}>
        <p>This checkout is {s.status === 'complete' ? 'already paid' : 'no longer open'}.</p>
        <Link href="/billing" className={styles.btnSecondary}>
          Back to billing
        </Link>
      </div>
    );
  }

  async function submit(ev: FormEvent) {
    ev.preventDefault();
    const res = await pay.mutateAsync({ action: 'fake_complete', session_id: sessionId, card_number: card }).catch(() => null);
    if (res) router.push('/billing?checkout=success');
  }

  return (
    <div className={styles.checkout}>
      <section className={styles.panel} aria-labelledby="order">
        <h2 id="order" className={styles.panelTitle}>
          bb2dash {s.plan_name}
        </h2>
        <p className={styles.muted}>Billed monthly. Cancel any time in Manage billing.</p>
        <div className={styles.total}>
          <span>Due today</span>
          <span>{formatUsdCents(s.amount_cents)}</span>
        </div>
      </section>

      <form className={styles.form} onSubmit={submit} aria-label="Pay with a test card">
        <label className={styles.field}>
          Card number
          <input
            className={styles.input}
            inputMode="numeric"
            autoComplete="off"
            placeholder="4242 4242 4242 4242"
            value={card}
            onChange={(e) => setCard(e.target.value)}
            required
          />
        </label>
        <div className={styles.row}>
          <label className={styles.field}>
            Expiry
            <input className={styles.input} autoComplete="off" placeholder="12 / 34" value={expiry} onChange={(e) => setExpiry(e.target.value)} required />
          </label>
          <label className={styles.field}>
            CVC
            <input className={styles.input} inputMode="numeric" autoComplete="off" placeholder="123" value={cvc} onChange={(e) => setCvc(e.target.value)} required />
          </label>
        </div>
        <p className={styles.hint}>Test mode: 4242 4242 4242 4242 pays, 4000 0000 0000 0002 is declined. Nothing is charged.</p>
        {pay.isError && (
          <p role="alert" className={styles.error}>
            {pay.error.message}
          </p>
        )}
        <button type="submit" className={styles.btnPrimary} disabled={pay.isPending} aria-busy={pay.isPending || undefined}>
          {pay.isPending ? 'Paying…' : `Pay ${formatUsdCents(s.amount_cents)}`}
        </button>
        <Link href="/billing/plans?checkout=canceled" className={styles.btnGhost}>
          Cancel and go back
        </Link>
      </form>
    </div>
  );
}
