'use client';

import { useRouter } from 'next/navigation';
import { useState, type FormEvent } from 'react';
import { checkSignup, normaliseInvite, signupErrorText, type SignupProblem } from '@/lib/signup';
import { getSupabaseBrowserClient, type SupabaseBrowserClient } from '@/lib/supabase/client';
import tokens from '@/styles/tokens.module.css';
import styles from '../login/Login.module.css';

const PROBLEM_TEXT: Record<Exclude<SignupProblem, null>, string> = {
  email: 'Use your @syr.edu email address.',
  password: 'Use a password of at least 10 characters. It is for bb2dash only, not your NetID password.',
  invite: 'Enter the invite code you were given (letters and numbers).',
};

/**
 * Email, a bb2dash password, an invite code. On success: straight to setup when the project signs the new
 * user in at once, or "check your email" when it asks for confirmation first.
 */
export function SignupForm({ client }: { client?: SupabaseBrowserClient }) {
  const router = useRouter();
  const [email, setEmail] = useState('');
  const [password, setPassword] = useState('');
  const [invite, setInvite] = useState('');
  const [name, setName] = useState('');
  const [error, setError] = useState<string | null>(null);
  const [sent, setSent] = useState(false);
  const [pending, setPending] = useState(false);

  async function onSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (pending) return;
    const problem = checkSignup(email, password, invite);
    if (problem) {
      setError(PROBLEM_TEXT[problem]);
      return;
    }
    setError(null);
    setPending(true);
    try {
      const sb = client ?? getSupabaseBrowserClient();
      const { data, error: signUpError } = await sb.auth.signUp({
        email: email.trim().toLowerCase(),
        password,
        options: {
          data: { invite_code: normaliseInvite(invite), display_name: name.trim() || undefined },
          emailRedirectTo: `${window.location.origin}/onboarding`,
        },
      });
      setPassword('');
      if (signUpError) {
        setError(signupErrorText(signUpError.message));
        return;
      }
      if (data.session) {
        router.replace('/onboarding');
        router.refresh();
        return;
      }
      setSent(true);
    } catch {
      setError('Could not reach the server.');
    } finally {
      setPending(false);
    }
  }

  if (sent) {
    return (
      <p className={styles.lede} role="status">
        Check your Syracuse inbox for a confirmation link. It brings you back here to set up your dashboard.
      </p>
    );
  }

  return (
    <form className={styles.form} onSubmit={onSubmit} noValidate>
      {error ? <p className={styles.error} role="alert">{error}</p> : null}
      <div className={tokens.field}>
        <label htmlFor="signup-email">Syracuse email</label>
        <input id="signup-email" className={tokens.input} type="email" autoComplete="email" autoCapitalize="none"
          spellCheck={false} value={email} onChange={(e) => setEmail(e.target.value)} disabled={pending} required />
      </div>
      <div className={tokens.field}>
        <label htmlFor="signup-password">bb2dash password</label>
        <input id="signup-password" className={tokens.input} type="password" autoComplete="new-password"
          value={password} onChange={(e) => setPassword(e.target.value)} disabled={pending} required />
      </div>
      <div className={tokens.field}>
        <label htmlFor="signup-invite">Invite code</label>
        <input id="signup-invite" className={tokens.input} type="text" autoComplete="off" autoCapitalize="characters"
          spellCheck={false} value={invite} onChange={(e) => setInvite(e.target.value)} disabled={pending} required />
      </div>
      <div className={tokens.field}>
        <label htmlFor="signup-name">Name (optional)</label>
        <input id="signup-name" className={tokens.input} type="text" autoComplete="nickname" maxLength={80}
          value={name} onChange={(e) => setName(e.target.value)} disabled={pending} />
      </div>
      <button type="submit" className={`${tokens.btnPrimary} ${styles.submit}`} disabled={pending} aria-busy={pending}>
        {pending ? 'Creating…' : 'Create account'}
      </button>
    </form>
  );
}
