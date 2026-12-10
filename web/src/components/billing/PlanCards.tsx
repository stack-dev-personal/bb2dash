'use client';

/**
 * The plan cards (Phase 31, brief 127): /billing/plans, and Phase 29's onboarding "plan" step may
 * reuse this as is. Each card's button follows `planAction`: the plan in force says so, a user on Free
 * goes to checkout, a subscriber changes plan in the portal, a comped account changes nothing.
 * Checkout answers with a URL (Stripe's hosted page, or the fake one) and the browser goes there.
 */

import Link from 'next/link';
import { formatUsdCents, planAction, type Entitlements } from '@/lib/billing';
import { useBillingAction, type PlanRow } from '@/lib/queries.billing';
import styles from './Billing.module.css';

export interface PlanCardsProps {
  plans: PlanRow[];
  current: Entitlements | null | undefined;
  /** Where the browser goes with a checkout or portal URL. Injected so tests need no navigation. */
  go?: (url: string) => void;
}

function defaultGo(url: string) {
  window.location.assign(url);
}

export function PlanCards({ plans, current, go = defaultGo }: PlanCardsProps) {
  const action = useBillingAction();
  const pending = action.isPending ? action.variables : undefined;
  const visible = plans.filter((p) => p.is_public);

  async function start(planId: string) {
    const res = await action.mutateAsync({ action: 'checkout', plan_id: planId }).catch(() => null);
    if (res?.url) go(res.url);
  }

  async function manage() {
    const res = await action.mutateAsync({ action: 'portal' }).catch(() => null);
    if (res?.url) go(res.url);
  }

  return (
    <div className={styles.stack}>
      {action.isError && (
        <p role="alert" className={styles.error}>
          {action.error.message}
        </p>
      )}
      <ul className={styles.plans} aria-label="Plans">
        {visible.map((plan) => {
          const kind = planAction(plan, current);
          const busy = pending?.action === 'checkout' && pending.plan_id === plan.id;
          return (
            <li key={plan.id} className={kind === 'current' ? `${styles.plan} ${styles.planCurrent}` : styles.plan} aria-current={kind === 'current' ? 'true' : undefined}>
              <div className={styles.planHead}>
                <h2 className={styles.planName}>{plan.name}</h2>
                {kind === 'current' && <span className={styles.currentTag}>Your plan</span>}
              </div>
              <div className={styles.price}>
                <span className={styles.priceFigure}>{formatUsdCents(plan.price_cents)}</span>
                <span className={styles.priceUnit}>a {plan.billing_interval}</span>
              </div>
              <p className={styles.tagline}>{plan.tagline}</p>
              <ul className={styles.features}>
                {plan.features.map((f) => (
                  <li key={f}>{f}</li>
                ))}
              </ul>
              <div className={styles.planAction}>
                {kind === 'checkout' && (
                  <button
                    type="button"
                    className={styles.btnPrimary}
                    onClick={() => start(plan.id)}
                    disabled={action.isPending}
                    aria-busy={busy || undefined}
                  >
                    {busy ? 'Opening checkout…' : `Choose ${plan.name}`}
                  </button>
                )}
                {kind === 'manage' && (
                  <button type="button" className={styles.btnSecondary} onClick={manage} disabled={action.isPending}>
                    Switch in Manage billing
                  </button>
                )}
                {kind === 'current' && (
                  <Link href="/billing" className={styles.btnGhost}>
                    See your billing
                  </Link>
                )}
              </div>
            </li>
          );
        })}
      </ul>
    </div>
  );
}
