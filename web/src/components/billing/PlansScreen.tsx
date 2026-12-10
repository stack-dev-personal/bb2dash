'use client';

/** `/billing/plans`' body (Phase 31, brief 127): the plans and the user's plan in force. */

import { usePlans, useEntitlements } from '@/lib/queries.billing';
import { queryErrorMessage } from '@/components/shared/QueryState';
import { PlanCards } from './PlanCards';
import styles from './Billing.module.css';

export function PlansScreen({ canceled = false }: { canceled?: boolean }) {
  const plans = usePlans();
  const ent = useEntitlements();
  if (plans.isPending || ent.isPending) return <p className={styles.muted}>Loading plans…</p>;
  if (plans.isError || ent.isError) {
    return (
      <p role="alert" className={styles.error}>
        Plans could not be read: {queryErrorMessage(plans.error ?? ent.error)}
      </p>
    );
  }
  return (
    <>
      {canceled && (
        <p role="status" className={styles.notice}>
          Checkout canceled. Nothing was charged.
        </p>
      )}
      {ent.data.source === 'grant' && (
        <p role="status" className={styles.notice}>
          Your account is comped on the {ent.data.plan_name} plan, so there is nothing to buy.
        </p>
      )}
      <PlanCards plans={plans.data} current={ent.data} />
    </>
  );
}
