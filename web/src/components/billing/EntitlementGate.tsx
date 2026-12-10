'use client';

/**
 * The client-side gate (Phase 31, brief 127). Wrap a feature in it and it renders only when the
 * signed-in user's plan allows it; otherwise a short line with a link to the plans. The decision is
 * `allows()` over billing_entitlements(), so the page and the server read the same row; the page gate
 * is a convenience, the server's check (Phase 30's runner, a course-limit trigger) is the boundary.
 *
 * While entitlements load the gate renders nothing, so a locked feature never flashes open.
 */

import Link from 'next/link';
import type { ReactNode } from 'react';
import { allows, type Feature } from '@/lib/billing';
import { useEntitlements } from '@/lib/queries.billing';
import styles from './Billing.module.css';

export interface EntitlementGateProps {
  feature: Feature;
  children: ReactNode;
  /** What to say when the plan does not include it. */
  lockedText?: string;
  /** Render this instead of the default locked line. */
  fallback?: ReactNode;
}

export function EntitlementGate({ feature, children, lockedText, fallback }: EntitlementGateProps) {
  const ent = useEntitlements();
  if (ent.isPending) return null;
  if (allows(ent.data, feature)) return <>{children}</>;
  if (fallback !== undefined) return <>{fallback}</>;
  return (
    <div className={styles.locked} role="note">
      <p>{lockedText ?? 'Your plan does not include this.'}</p>
      <Link href="/billing/plans" className={styles.btnGhost}>
        See plans
      </Link>
    </div>
  );
}
