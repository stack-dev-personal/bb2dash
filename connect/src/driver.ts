/**
 * The sign-in driver: one tenant, one attempt.
 *
 *   1. Probe Blackboard (`users/me`). Alive: done, and the credential is never opened.
 *   2. Dead: go to Blackboard, follow it to Microsoft, then read the page step by step (`entra.classify`).
 *      The NetID and password are typed once each; the credential is opened just before and wiped right
 *      after the password step.
 *   3. MFA: the student does it. A number to match is relayed to the app ("enter 42 in Authenticator");
 *      a code box asks the app for the six digits the student types there; a plain push says "approve on
 *      your phone". Nothing is retried that would send the student a second prompt.
 *   4. "Stay signed in?" is answered Yes, so the cookie outlives the browser; then Blackboard is probed.
 *
 * Every exit is one `Outcome`. Anything the driver does not recognise stops the run (`needs_window`)
 * rather than clicking at it. No secret is ever passed to `log`, `relay`, or an Error message: a port
 * failure while typing a secret is rethrown as a fixed message naming only the field.
 */

import { classify, type Hosts, type Snapshot, type Step } from './entra.js';

export type Outcome =
  | 'already_signed_in'
  | 'connected'
  | 'bad_username'
  | 'bad_password'
  | 'mfa_denied'
  | 'mfa_timeout'
  | 'needs_window'
  | 'error';

/** What the app shows the student while the run is open. Realtime row state, never a secret. */
export type RelayState =
  | 'starting'
  | 'signing_in'
  | 'mfa_number'
  | 'mfa_push'
  | 'mfa_code_needed'
  | 'mfa_code_wrong'
  | 'finishing'
  | Outcome;

export interface RelayDetail {
  /** The number to match: shown on Microsoft's page already, useless without the student's phone. */
  number?: string;
}

export interface SignInPage {
  goto(url: string): Promise<void>;
  snapshot(): Promise<Snapshot>;
  /** Types into one field. Must not log the value. */
  fill(field: 'email' | 'password' | 'code', value: string): Promise<void>;
  submit(): Promise<void>;
  probe(): Promise<'alive' | 'dead' | 'error'>;
}

export interface Relay {
  publish(state: RelayState, detail?: RelayDetail): Promise<void>;
  /** The six-digit code the student typed into the app, once; null while none is waiting. */
  takeCode(): Promise<string | null>;
}

export interface Credential {
  /** The part before @syr.edu. */
  netid: string;
  password: string;
  /** Drops the decrypted bytes. Called once, right after the password is typed (or on any exit). */
  wipe(): void;
}

export interface CredentialSource {
  /** Decrypts the tenant's credential for this one run. Throws a fixed message on any failure. */
  open(): Promise<Credential>;
}

export interface Clock {
  now(): number;
  sleep(ms: number): Promise<void>;
}

export interface DriverConfig extends Hosts {
  /** Domain appended to the NetID. */
  emailDomain: string;
  /** Poll interval while reading the page. */
  pollMs: number;
  /** From the first MFA step until Blackboard answers. */
  mfaTimeoutMs: number;
  /** Before MFA: the whole email and password part. */
  stepTimeoutMs: number;
  /** Wrong codes the student may type before the run stops. */
  maxCodeTries: number;
  /** How long a step's page may stay after its submit before it counts as refused (a wrong code, or an
   *  email or password page that came back): Microsoft's page changes step in place, not by navigation. */
  settleMs: number;
}

export const DEFAULT_CONFIG: DriverConfig = Object.freeze({
  blackboardOrigin: 'https://blackboard.syracuse.edu',
  loginHosts: ['login.microsoftonline.com'],
  emailDomain: 'syr.edu',
  pollMs: 1_000,
  mfaTimeoutMs: 180_000,
  stepTimeoutMs: 60_000,
  maxCodeTries: 3,
  settleMs: 5_000,
});

export interface DriverDeps {
  page: SignInPage;
  relay: Relay;
  credentials: CredentialSource;
  clock: Clock;
  log: (line: string) => void;
  config?: Partial<DriverConfig>;
}

const SIX_DIGITS = /^\d{6}$/;
/** Error names whose messages are fixed text with no secret in them. */
const SAFE_ERRORS = new Set(['FillError', 'SealedError']);

/** A secret-free error for a port failure while typing `field`. */
export class FillError extends Error {
  constructor(field: string) {
    super(`typing into the ${field} field failed`);
    this.name = 'FillError';
  }
}

export async function signIn(deps: DriverDeps): Promise<Outcome> {
  const cfg: DriverConfig = { ...DEFAULT_CONFIG, ...deps.config };
  const { page, relay, clock, log } = deps;
  let credential: Credential | null = null;
  const wipe = (): void => {
    credential?.wipe();
    credential = null;
  };

  const finish = async (outcome: Outcome): Promise<Outcome> => {
    wipe();
    await relay.publish(outcome);
    log(`connect: sign-in ended: ${outcome}`);
    return outcome;
  };

  try {
    await relay.publish('starting');
    const first = await page.probe();
    if (first === 'alive') return await finish('already_signed_in');

    await relay.publish('signing_in');
    await page.goto(`${cfg.blackboardOrigin}/ultra/`);

    let typedEmailAt: number | null = null;
    let typedPasswordAt: number | null = null;
    let codeTries = 0;
    let codeSubmittedAt: number | null = null;
    let lastNumber: string | null = null;
    let lastKind: Step['kind'] | null = null;
    let mfaStartedAt: number | null = null;
    let unknownSince: number | null = null;
    const startedAt = clock.now();

    for (;;) {
      const now = clock.now();
      if (mfaStartedAt === null && now - startedAt > cfg.stepTimeoutMs) {
        log('connect: no MFA step within the sign-in timeout');
        return await finish('needs_window');
      }
      if (mfaStartedAt !== null && now - mfaStartedAt > cfg.mfaTimeoutMs) return await finish('mfa_timeout');

      const step = classify(await page.snapshot(), cfg);
      if (step.kind !== lastKind) log(`connect: page: ${step.kind}`);
      if (step.kind !== 'unknown') unknownSince = null;
      lastKind = step.kind;

      switch (step.kind) {
        case 'signed_in': {
          await relay.publish('finishing');
          const verdict = await page.probe();
          return await finish(verdict === 'alive' ? 'connected' : 'error');
        }
        case 'email': {
          // The email page coming back after we typed it means Microsoft refused it silently.
          if (typedEmailAt !== null) {
            if (now - typedEmailAt < cfg.settleMs) break; // still changing step
            return await finish('needs_window');
          }
          credential ??= await deps.credentials.open();
          await fillOrThrow(page, 'email', `${credential.netid}@${cfg.emailDomain}`);
          await page.submit();
          typedEmailAt = now;
          break;
        }
        case 'password': {
          if (typedPasswordAt !== null) {
            if (now - typedPasswordAt < cfg.settleMs) break;
            return await finish('needs_window');
          }
          credential ??= await deps.credentials.open();
          await fillOrThrow(page, 'password', credential.password);
          wipe();
          await page.submit();
          typedPasswordAt = now;
          break;
        }
        case 'bad_username':
          return await finish('bad_username');
        case 'bad_password':
          return await finish('bad_password');
        case 'number_match': {
          mfaStartedAt ??= now;
          if (step.number !== lastNumber) {
            lastNumber = step.number;
            await relay.publish('mfa_number', { number: step.number });
          }
          break;
        }
        case 'push_approve': {
          if (mfaStartedAt === null) await relay.publish('mfa_push');
          mfaStartedAt ??= now;
          break;
        }
        case 'code_entry': {
          if (mfaStartedAt === null) await relay.publish('mfa_code_needed');
          mfaStartedAt ??= now;
          if (codeSubmittedAt !== null) {
            // Microsoft's page changes step in place, so the box can still show for a moment after a
            // submit. It counts as a wrong code only with the error banner, or once it has stayed.
            if (!step.error && now - codeSubmittedAt < cfg.settleMs) break;
            codeSubmittedAt = null;
            if (codeTries >= cfg.maxCodeTries) return await finish('mfa_denied');
            await relay.publish('mfa_code_wrong');
          }
          const code = await relay.takeCode();
          if (code !== null) {
            if (!SIX_DIGITS.test(code)) {
              await relay.publish('mfa_code_wrong');
              break;
            }
            await fillOrThrow(page, 'code', code);
            await page.submit();
            codeTries += 1;
            codeSubmittedAt = now;
          }
          break;
        }
        case 'kmsi': {
          await page.submit(); // "Yes": keep the session past this browser.
          break;
        }
        case 'mfa_denied':
          return await finish('mfa_denied');
        case 'mfa_timed_out':
          return await finish('mfa_timeout');
        case 'unknown': {
          // A page between steps reads as nothing for a moment; only a page that stays unknown stops the run.
          unknownSince ??= now;
          if (now - unknownSince < cfg.settleMs) break;
          log(`connect: unrecognised page on ${step.host ?? 'no host'}`);
          return await finish('needs_window');
        }
      }
      await clock.sleep(cfg.pollMs);
    }
  } catch (error) {
    wipe();
    // The message is ours (FillError, a credential source's fixed text) or a port's; never a secret,
    // because no secret is ever part of a port call other than fill, and fill errors are replaced.
    // Only errors written to be shown (no secret by construction) carry their message into the log.
    const safe = error instanceof Error && SAFE_ERRORS.has(error.name);
    log(`connect: sign-in failed: ${error instanceof Error ? error.name : 'unknown error'}${safe ? `: ${(error as Error).message}` : ''}`);
    await relay.publish('error').catch(() => undefined);
    return 'error';
  }
}

async function fillOrThrow(page: SignInPage, field: 'email' | 'password' | 'code', value: string): Promise<void> {
  try {
    await page.fill(field, value);
  } catch {
    throw new FillError(field);
  }
}

/**
 * Refuses a process whose environment would print secrets: Playwright's `pw:api` debug channel logs
 * every `fill` with its value. Called once at start.
 */
export function assertQuietEnvironment(env: Record<string, string | undefined>): void {
  const debug = env.DEBUG ?? '';
  const channels = debug.split(/[,\s]+/).filter(Boolean);
  if (channels.some((c) => c === '*' || c === 'pw:*' || c === 'pw:api' || c.startsWith('pw:api'))) {
    throw new Error('DEBUG enables Playwright API logging, which prints typed values; refusing to start');
  }
  if ((env.PWDEBUG ?? '') !== '') throw new Error('PWDEBUG is set; refusing to start');
}
