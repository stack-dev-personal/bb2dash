'use client';

/**
 * /billing/fake-portal (Phase 31, brief 127): the fake provider's stand-in for Stripe's customer
 * portal, plus two test-clock steps Stripe offers its developers (a renewal, a failed renewal), so
 * every subscription state can be shown without waiting a month. Each button sends one `fake_portal`
 * action; the function turns it into Stripe-shaped events and the same reducer a real webhook uses
 * applies them.
 */

import Link from 'next/link';
import { describeStatus, formatBillingDate, formatUsdCents } from '@/lib/billing';
import { useBillingAction, useEntitlements, usePlans } from '@/lib/queries.billing';
import { queryErrorMessage } from '@/components/shared/QueryState';
import styles from './Billing.module.css';

export function FakePortal() {
  const ent = useEntitlements();
  const plans = usePlans();
  const act = useBillingAction();

  if (ent.isPending || plans.isPending) return <p className={styles.muted}>Loading…</p>;
  if (ent.isError || plans.isError) {
    return (
      <p role="alert" className={styles.error}>
        {queryErrorMessage(ent.error ?? plans.error)}
      </p>
    );
  }
  const e = ent.data;
  if (e.source !== 'subscription') {
    return (
      <div className={styles.locked}>
        <p>There is no subscription to manage.</p>
        <Link href="/billing" className={styles.btnSecondary}>
          Back to billing
        </Link>
      </div>
    );
  }

  const run = (op: string, plan_id?: string) => act.mutate({ action: 'fake_portal', op, ...(plan_id ? { plan_id } : {}) });
  const others = plans.data.filter((p) => p.is_public && p.price_cents > 0 && p.id !== e.plan_id);
  const busy = act.isPending;

  return (
    <div className={styles.stack}>
      {act.isError && (
        <p role="alert" className={styles.error}>
          {act.error.message}
        </p>
      )}
      <section className={styles.panel} aria-labelledby="portal-plan">
        <h2 id="portal-plan" className={styles.panelTitle}>
          {e.plan_name}
        </h2>
        <dl className={styles.facts}>
          <dt>Status</dt>
          <dd>{describeStatus(e)}</dd>
          <dt>{e.cancel_at_period_end ? 'Ends' : 'Renews'}</dt>
          <dd>{formatBillingDate(e.current_period_end)}</dd>
        </dl>
        <div className={styles.actions}>
          {e.cancel_at_period_end ? (
            <button type="button" className={styles.btnPrimary} disabled={busy} onClick={() => run('resume')}>
              Keep my plan
            </button>
          ) : (
            <button type="button" className={styles.btnSecondary} disabled={busy} onClick={() => run('cancel_at_period_end')}>
              Cancel at period end
            </button>
          )}
          <button type="button" className={styles.btnSecondary} disabled={busy} onClick={() => run('cancel_now')}>
            Cancel now
          </button>
          {others.map((p) => (
            <button key={p.id} type="button" className={styles.btnSecondary} disabled={busy} onClick={() => run('switch_plan', p.id)}>
              Switch to {p.name} ({formatUsdCents(p.price_cents)} a month)
            </button>
          ))}
        </div>
      </section>

      <section className={styles.panel} aria-labelledby="portal-clock">
        <h2 id="portal-clock" className={styles.panelTitle}>
          Test clock
        </h2>
        <p className={styles.muted}>Move this subscription to its next billing date, as Stripe&apos;s test clocks do.</p>
        <div className={styles.actions}>
          <button type="button" className={styles.btnSecondary} disabled={busy} onClick={() => run('renew')}>
            Renew (payment succeeds)
          </button>
          <button type="button" className={styles.btnSecondary} disabled={busy} onClick={() => run('payment_failed')}>
            Renew (payment fails)
          </button>
        </div>
      </section>

      <Link href="/billing" className={styles.btnGhost}>
        Return to bb2dash billing
      </Link>
    </div>
  );
}
