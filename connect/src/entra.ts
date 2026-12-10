/**
 * Reading Microsoft's sign-in page (Entra ID, `login.microsoftonline.com`) one step at a time.
 *
 * The worker never guesses: it takes a snapshot of which known elements are visible on the page, and
 * `classify` maps that snapshot to exactly one step. A page it does not recognise is `unknown`, and the
 * driver stops there (`needs_window`) instead of clicking around a page it cannot read.
 *
 * Selectors adapted from aws-azure-login (MIT licence, github.com/aws-azure-login/aws-azure-login,
 * `src/login.ts`: its `states` table, the number-match read and the `#idSIButton9` click), which drives the
 * same Entra pages for AWS sign-in. Three are NOT from that source and are unverified guesses at the classic
 * page's error banners: `usernameError`, `passwordError`, `codeError`. None is checked against SU's live page
 * yet: the first real sign-in (Stack's own, never a student's) records which ones appear. Microsoft can
 * change this markup at any time; when it does, the page reads as `unknown` and nothing is typed.
 */

/** The elements the classifier looks for, by name. `snapshot` reports visibility and text for each. */
export const SELECTORS = Object.freeze({
  email: 'input[name="loginfmt"]:not(.moveOffScreen)',
  usernameError: '#usernameError', // unverified
  /** "Pick an account" tile: never clicked, it would choose among accounts the profile remembers. */
  accountTile: '#aadTile',
  password: 'input[name="Password"]:not(.moveOffScreen), input[name="passwd"]:not(.moveOffScreen)',
  passwordError: '#passwordError', // unverified
  /** The two-digit number the student types into Authenticator (number matching). */
  numberMatch: '#idRichContext_DisplaySign',
  /** "Approve sign in request" without a number. */
  pushApprove: '#idDiv_SAOTCAS_Description',
  /** The six-digit code box. */
  code: 'input[name="otc"]:not(.moveOffScreen)',
  codeError: '#idSpan_SAOTCC_Error_OTC', // unverified
  /** "Request denied" / "We didn't hear from you". */
  mfaDenied: '#idDiv_SAASDS_Description',
  mfaTimedOut: '#idDiv_SAASTO_Description',
  /** "Stay signed in?" */
  kmsi: '#KmsiDescription',
  serviceException: '#service_exception_message',
  /** Next / Sign in / Verify / Yes: one id on every step of the classic page. */
  submit: '#idSIButton9',
} as const);

export type SelectorName = keyof typeof SELECTORS;

export interface Snapshot {
  url: string;
  visible: Partial<Record<SelectorName, boolean>>;
  text: Partial<Record<SelectorName, string | null>>;
}

export type Step =
  | { kind: 'signed_in' }
  | { kind: 'email' }
  | { kind: 'bad_username' }
  | { kind: 'password' }
  | { kind: 'bad_password' }
  | { kind: 'number_match'; number: string }
  | { kind: 'push_approve' }
  | { kind: 'code_entry'; error: boolean }
  | { kind: 'mfa_denied' }
  | { kind: 'mfa_timed_out' }
  | { kind: 'kmsi' }
  | { kind: 'unknown'; host: string | null };

export interface Hosts {
  /** Blackboard's origin, e.g. https://blackboard.syracuse.edu */
  blackboardOrigin: string;
  /** Hosts that are the sign-in service, e.g. login.microsoftonline.com */
  loginHosts: readonly string[];
}

export function hostOf(url: string | null | undefined): string | null {
  if (!url) return null;
  try {
    return new URL(url).host.toLowerCase();
  } catch {
    return null;
  }
}

/** A two-digit (or, should Microsoft lengthen it, up to three-digit) number and nothing else. */
const NUMBER_MATCH = /^\s*(\d{2,3})\s*$/;

export function classify(snap: Snapshot, hosts: Hosts): Step {
  const host = hostOf(snap.url);
  const v = (name: SelectorName): boolean => snap.visible[name] === true;

  if (host !== null && host === hostOf(hosts.blackboardOrigin)) return { kind: 'signed_in' };
  if (host === null || !hosts.loginHosts.includes(host)) return { kind: 'unknown', host };

  // Most specific first: an error banner sits on the same page as its input.
  if (v('serviceException') || v('accountTile')) return { kind: 'unknown', host };
  if (v('mfaDenied')) return { kind: 'mfa_denied' };
  if (v('mfaTimedOut')) return { kind: 'mfa_timed_out' };
  if (v('numberMatch')) {
    const m = NUMBER_MATCH.exec(snap.text.numberMatch ?? '');
    return m?.[1] ? { kind: 'number_match', number: m[1] } : { kind: 'unknown', host };
  }
  if (v('code')) return { kind: 'code_entry', error: v('codeError') };
  if (v('pushApprove')) return { kind: 'push_approve' };
  if (v('kmsi')) return { kind: 'kmsi' };
  if (v('password')) return v('passwordError') ? { kind: 'bad_password' } : { kind: 'password' };
  if (v('email')) return v('usernameError') ? { kind: 'bad_username' } : { kind: 'email' };
  return { kind: 'unknown', host };
}
