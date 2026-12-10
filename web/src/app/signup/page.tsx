import type { Metadata } from 'next';
import { notFound } from 'next/navigation';
import { signupEnabled } from '@/lib/signup';
import styles from '../login/Login.module.css';
import { SignupForm } from './SignupForm';

export const metadata: Metadata = {
  title: 'Create your account · bb2dash',
};

export const dynamic = 'force-dynamic';

/**
 * Sign-up by invite (Phase 29 on Phase 28's gate, 240). The database is the gate: a new auth user needs an
 * @syr.edu email and an unused invite code, and no second account can exist while the single-tenant bridge
 * is on. This page exists only where NEXT_PUBLIC_SIGNUP_ENABLED is "1", so prod shows nothing until the
 * tenancy cut-over turns it on.
 */
export default function SignupPage() {
  if (!signupEnabled()) notFound();
  return (
    <main className={styles.screen}>
      <div className={styles.panel}>
        <div>
          <div className={styles.brand}>
            <span className={styles.mark} aria-hidden="true" />
            bb2dash
          </div>
          <p className={styles.lede}>Create your account with your Syracuse email and your invite code.</p>
        </div>
        <SignupForm />
        <p className={styles.foot}>
          Already have an account? <a href="/login">Sign in</a>.
        </p>
      </div>
    </main>
  );
}
