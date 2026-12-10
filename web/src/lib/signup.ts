/**
 * Sign-up by invite (Phase 29 on Phase 28's gate, migration 240). The database decides: a new auth user
 * needs an @syr.edu email and an unused invite code (raw_user_meta_data.invite_code). These checks only
 * spare the student a round trip and turn the gate's refusal into words.
 */

export const SIGNUP_DOMAIN = 'syr.edu';

/** The page and its link exist only where the deployment turns sign-up on (off on prod until the cut-over). */
export function signupEnabled(): boolean {
  return process.env.NEXT_PUBLIC_SIGNUP_ENABLED === '1';
}

export function normaliseInvite(code: string): string {
  return code.trim().toUpperCase();
}

export type SignupProblem = 'email' | 'password' | 'invite' | null;

export function checkSignup(email: string, password: string, invite: string): SignupProblem {
  const e = email.trim().toLowerCase();
  if (!/^[^@\s]+@[^@\s]+$/.test(e) || e.split('@')[1] !== SIGNUP_DOMAIN) return 'email';
  if (password.length < 10) return 'password';
  if (!/^[A-Z0-9]{8,32}$/.test(normaliseInvite(invite))) return 'invite';
  return null;
}

/**
 * GoTrue reports a refusal from the auth.users trigger as a generic database error; say what the gate
 * checks instead. Anything else (rate limit, weak password) is passed through.
 */
export function signupErrorText(message: string): string {
  if (/database error/i.test(message)) {
    return 'That did not work. Use your @syr.edu address and an invite code that has not been used.';
  }
  return message;
}
