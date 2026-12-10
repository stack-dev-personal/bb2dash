'use client';

/**
 * /billing (Phase 31, brief 127): the plan in force, this month's AI use against the plan's allowance,
 * and the invoice history. Every figure is a database row: billing_entitlements() (272), the user's
 * invoices (270) and Phase 30's ai_usage_month(). A figure the database does not have yet is said to
 * be missing, never estimated.
 *
 * After a Stripe checkout the browser returns here before Stripe's webhook may have arrived, so while
 * `?checkout=success` is on the URL and the account is still on Free, entitlements are read again
 * every two seconds for up to thirty.
 */

import Link from 'next/link';
import { useEffect, useState } from 'react';
import { useQuery } from '@tanstack/react-query';
import {
  capShare,
  describeAiAllowance,
  describeStatus,
  formatBillingDate,
  formatUsdCents,
  formatUsdMicros,
} from '@/lib/billing';
import { entitlementsOptions, useAiUsage, useBillingAction, useInvoices } from '@/lib/queries.billing';
import { queryErrorMessage } from '@/components/shared/QueryState';
import styles from './Billing.module.css';

const WEBHOOK_WAIT_MS = 30_000;
const WEBHOOK_POLL_MS = 2_000;

export interface BillingOverviewProps {
  /** `?checkout=success` was on the URL. */
  justCheckedOut?: boolean;
  go?: (url: string) => void;
}

export function BillingOverview({ justCheckedOut = false, go = (u) => window.location.assign(u) }: BillingOverviewProps) {
  const [waiting, setWaiting] = useState(justCheckedOut);
  useEffect(() => {
    if (!justCheckedOut) return;
    const t = setTimeout(() => setWaiting(false), WEBHOOK_WAIT_MS);
    return () => clearTimeout(t);
  }, [justCheckedOut]);

  const ent = useQuery({
    ...entitlementsOptions(),
    refetchInterval: (q) => (waiting && q.state.data?.source === 'default' ? WEBHOOK_POLL_MS : false),
  });
  const usage = useAiUsage();
  const invoices = useInvoices();
  const action = useBillingAction();

  async function manage() {
    const res = await action.mutateAsync({ action: 'portal' }).catch(() => null);
    if (res?.url) go(res.url);
  }

  if (ent.isPending) return <p className={styles.muted}>Loading your plan…</p>;
  if (ent.isError) {
    return (
      <p role="alert" className={styles.error}>
        Your plan could not be read: {queryErrorMessage(ent.error)}
      </p>
    );
  }
  const e = ent.data;
  const share = capShare(usage.data?.app_key_cost_usd_micros, e.ai_monthly_cap_usd_micros);
  const appPays = e.ai_modes.includes('app_key');

  return (
    <div className={styles.stack}>
      {justCheckedOut && (
        <p role="status" className={styles.notice}>
          {e.source === 'default'
            ? waiting
              ? 'Payment received. Waiting for the payment provider to confirm it…'
              : 'Payment received, but the confirmation has not arrived yet. Reload in a minute.'
            : `You are on ${e.plan_name}.`}
        </p>
      )}

      {action.isError && (
        <p role="alert" className={styles.error}>
          {action.error.message}
        </p>
      )}

      <section className={styles.panel} aria-labelledby="billing-plan">
        <h2 id="billing-plan" className={styles.panelTitle}>
          {e.plan_name}
        </h2>
        <dl className={styles.facts}>
          <dt>Status</dt>
          <dd>{describeStatus(e)}</dd>
          {e.source === 'subscription' && (
            <>
              <dt>{e.cancel_at_period_end ? 'Ends' : 'Renews'}</dt>
              <dd>{formatBillingDate(e.current_period_end)}</dd>
            </>
          )}
          <dt>AI</dt>
          <dd>{describeAiAllowance(e)}</dd>
          <dt>Courses</dt>
          <dd>{e.max_courses === null ? 'Unlimited' : `Up to ${e.max_courses} a term`}</dd>
        </dl>
        <div className={styles.actions}>
          {e.source !== 'grant' && (
            <Link href="/billing/plans" className={styles.btnSecondary}>
              {e.source === 'default' ? 'Choose a plan' : 'Compare plans'}
            </Link>
          )}
          {e.source === 'subscription' && (
            <button type="button" className={styles.btnPrimary} onClick={manage} disabled={action.isPending} aria-busy={action.isPending || undefined}>
              {action.isPending ? 'Opening…' : 'Manage billing'}
            </button>
          )}
        </div>
      </section>

      <section className={styles.panel} aria-labelledby="billing-usage">
        <h2 id="billing-usage" className={styles.panelTitle}>
          AI this month
        </h2>
        {usage.isPending ? (
          <p className={styles.muted}>Loading usage…</p>
        ) : usage.isError ? (
          <p role="alert" className={styles.error}>
            Usage could not be read: {queryErrorMessage(usage.error)}
          </p>
        ) : usage.data === null ? (
          <p className={styles.muted}>Usage tracking is not on this database yet.</p>
        ) : (
          <>
            {appPays && e.ai_monthly_cap_usd_micros !== null ? (
              <>
                <progress
                  className={share === 1 ? `${styles.meter} ${styles.meterOver}` : styles.meter}
                  aria-label="Included AI used this month"
                  max={e.ai_monthly_cap_usd_micros}
                  value={Math.min(usage.data.app_key_cost_usd_micros, e.ai_monthly_cap_usd_micros)}
                />
                <p className={styles.muted}>
                  {formatUsdMicros(usage.data.app_key_cost_usd_micros)} of {formatUsdMicros(e.ai_monthly_cap_usd_micros)} included
                  {share === 1 ? '. The included allowance is used up until next month; your own key still works.' : '.'}
                </p>
              </>
            ) : (
              <p className={styles.muted}>
                {appPays ? `${formatUsdMicros(usage.data.app_key_cost_usd_micros)} on the app's key, uncapped.` : 'The app pays for no AI on this plan.'}
              </p>
            )}
            <p className={styles.muted}>
              {usage.data.calls} requests, {usage.data.input_tokens.toLocaleString('en-US')} tokens in,{' '}
              {usage.data.output_tokens.toLocaleString('en-US')} out
              {usage.data.byok_cost_usd_micros > 0 ? `; ${formatUsdMicros(usage.data.byok_cost_usd_micros)} on your own key, billed by your provider` : ''}.
            </p>
          </>
        )}
      </section>

      <section className={styles.panel} aria-labelledby="billing-invoices">
        <h2 id="billing-invoices" className={styles.panelTitle}>
          Invoices
        </h2>
        {invoices.isPending ? (
          <p className={styles.muted}>Loading invoices…</p>
        ) : invoices.isError ? (
          <p role="alert" className={styles.error}>
            Invoices could not be read: {queryErrorMessage(invoices.error)}
          </p>
        ) : invoices.data.length === 0 ? (
          <p className={styles.muted}>No invoices yet.</p>
        ) : (
          <table className={styles.table}>
            <thead>
              <tr>
                <th scope="col">Date</th>
                <th scope="col">Number</th>
                <th scope="col">Status</th>
                <th scope="col" className={styles.num}>
                  Amount
                </th>
              </tr>
            </thead>
            <tbody>
              {invoices.data.map((inv) => (
                <tr key={inv.provider_invoice_id}>
                  <td>{formatBillingDate(inv.invoice_created_at)}</td>
                  <td>
                    {inv.hosted_invoice_url ? (
                      <a href={inv.hosted_invoice_url} target="_blank" rel="noreferrer">
                        {inv.number ?? inv.provider_invoice_id}
                      </a>
                    ) : (
                      (inv.number ?? inv.provider_invoice_id)
                    )}
                  </td>
                  <td>{inv.status === 'open' ? 'Unpaid' : inv.status[0].toUpperCase() + inv.status.slice(1)}</td>
                  <td className={styles.num}>{formatUsdCents(inv.status === 'paid' ? inv.amount_paid_cents : inv.amount_due_cents)}</td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
      </section>
    </div>
  );
}
