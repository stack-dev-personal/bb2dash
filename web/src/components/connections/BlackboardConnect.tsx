'use client';

import { useCallback, useEffect, useRef, useState, type FormEvent } from 'react';
import {
  disconnect,
  isNotEnabled,
  putCredential,
  readActiveKey,
  readConnection,
  readLatestJob,
  requestSignIn,
  submitCode,
  type BbConnection,
  type LoginJob,
  type WorkerKey,
} from '@/lib/queries.connections';
import { hexToBytes, netidHint, normaliseNetid, sealPassword, toByteaHex } from '@/lib/seal-credential';
import { getSupabaseBrowserClient, type SupabaseBrowserClient } from '@/lib/supabase/client';
import styles from './Connections.module.css';

/**
 * Connect Blackboard (Phase 29, brief 129 §3-4).
 *
 * The student types their NetID and password; the page seals them to the sign-in worker's public key
 * before anything leaves the browser, clears its own copy, and stores only the sealed box. Then it follows
 * the sign-in job: when Microsoft asks for the number to match, the number appears here in large type;
 * when it asks for a six-digit code, a box appears; the student does the second factor on their phone.
 *
 * The job is polled every two seconds while it is open (a Realtime subscription would also work; polling
 * keeps this testable and needs no extra policy).
 */

const POLL_MS = 2_000;

const STATE_TEXT: Record<string, string> = {
  queued: 'Waiting for the sign-in worker to pick this up.',
  starting: 'Checking whether Blackboard is already signed in.',
  signing_in: 'Signing in to Microsoft with your NetID.',
  mfa_push: 'Approve the sign-in on your phone (Microsoft Authenticator or the Outlook app).',
  mfa_code_needed: 'Microsoft wants the six-digit code from your authenticator app.',
  mfa_code_wrong: 'That code was not accepted. Type the current one.',
  finishing: 'Signed in. Checking Blackboard.',
  connected: 'Connected. Your first full sync can start.',
  already_signed_in: 'Blackboard was already signed in. Nothing else to do.',
  bad_username: 'Microsoft did not recognise that NetID. Check it and save again.',
  bad_password: 'Microsoft refused that password. It was not retried; save it again to try once more.',
  mfa_denied: 'The sign-in was denied on your phone.',
  mfa_timeout: 'No answer from your phone in time.',
  needs_window: 'Microsoft showed a page this sign-in does not recognise, so it stopped without typing anything there.',
  error: 'The sign-in stopped with an error.',
  cancelled: 'Cancelled.',
};

const CONNECTION_TEXT: Record<BbConnection['status'], string> = {
  none: 'Not connected',
  connecting: 'Connecting',
  connected: 'Connected',
  needs_signin: 'Needs sign-in',
  bad_password: 'Password refused',
  disconnected: 'Disconnected',
};

export interface BlackboardConnectProps {
  /** For tests: a client stand-in. */
  client?: SupabaseBrowserClient;
}

export function BlackboardConnect({ client }: BlackboardConnectProps) {
  const sb = client ?? getSupabaseBrowserClient();
  const [connection, setConnection] = useState<BbConnection | null>(null);
  const [job, setJob] = useState<LoginJob | null>(null);
  const [key, setKey] = useState<WorkerKey | null>(null);
  const [netid, setNetid] = useState('');
  const [password, setPassword] = useState('');
  const [code, setCode] = useState('');
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [notEnabled, setNotEnabled] = useState(false);
  const [confirmDisconnect, setConfirmDisconnect] = useState(false);
  const mounted = useRef(true);

  const refresh = useCallback(async () => {
    const [c, j] = await Promise.all([readConnection(sb), readLatestJob(sb)]);
    if (!mounted.current) return;
    setConnection(c);
    setJob(j);
  }, [sb]);

  useEffect(() => {
    mounted.current = true;
    void refresh().catch(() => setError('Could not read the connection.'));
    void readActiveKey(sb).then((k) => mounted.current && setKey(k)).catch(() => undefined);
    return () => {
      mounted.current = false;
    };
  }, [sb, refresh]);

  const open = job !== null && job.kind === 'sign_in' && job.finished_at === null;
  useEffect(() => {
    if (!open) return undefined;
    const t = setInterval(() => void refresh().catch(() => undefined), POLL_MS);
    return () => clearInterval(t);
  }, [open, refresh]);

  async function onSave(e: FormEvent) {
    e.preventDefault();
    setError(null);
    const id = normaliseNetid(netid);
    if (!id) return setError('A NetID is letters and digits, without @syr.edu.');
    if (!password) return setError('Type your NetID password.');
    if (!key) return setError('The sign-in worker has no key yet, so nothing can be stored.');
    setBusy(true);
    const typed = password;
    setPassword(''); // the page's own copy goes first
    try {
      const { data } = await sb.auth.getUser();
      const owner = data.user?.id;
      if (!owner) throw new Error('Not signed in.');
      const sealed = await sealPassword(hexToBytes(key.public_key), { owner, netid: id, password: typed });
      await putCredential(sb, toByteaHex(sealed), key.key_id, netidHint(id));
      setNetid('');
      await refresh();
    } catch (err) {
      if (isNotEnabled(err)) setNotEnabled(true);
      else setError('Could not save. Nothing was stored.');
    } finally {
      setBusy(false);
    }
  }

  async function onCode(e: FormEvent) {
    e.preventDefault();
    if (!job || !/^\d{6}$/.test(code)) return setError('The code is six digits.');
    setError(null);
    setBusy(true);
    try {
      await submitCode(sb, job.id, code);
      setCode('');
      await refresh();
    } catch {
      setError('Could not send the code.');
    } finally {
      setBusy(false);
    }
  }

  async function onRetry() {
    setBusy(true);
    setError(null);
    try {
      await requestSignIn(sb);
      await refresh();
    } catch {
      setError('No stored password to sign in with. Save it again.');
    } finally {
      setBusy(false);
    }
  }

  async function onDisconnect() {
    setBusy(true);
    try {
      await disconnect(sb);
      setConfirmDisconnect(false);
      await refresh();
    } catch {
      setError('Could not disconnect.');
    } finally {
      setBusy(false);
    }
  }

  const status = connection?.status ?? 'none';
  const showForm = !open && status !== 'connected';
  const canRetry = !open && (status === 'needs_signin' || status === 'connecting');

  return (
    <section className={styles.panel} aria-labelledby="bb-connect-heading">
      <h2 id="bb-connect-heading" className={styles.heading}>
        Blackboard
      </h2>
      <p className={styles.status}>
        <span>{CONNECTION_TEXT[status]}</span>
        {connection?.netid_hint ? <span className={styles.mono}>{connection.netid_hint}</span> : null}
      </p>

      {open && job ? (
        <div role="status" aria-live="polite" className={styles.form}>
          <p className={styles.lede}>{STATE_TEXT[job.state] ?? job.state}</p>
          {job.state === 'mfa_number' && job.mfa_number ? (
            <>
              <p className={styles.lede}>Open Microsoft Authenticator (or the Outlook app) on your phone and enter:</p>
              <p className={styles.number} data-testid="mfa-number">
                {job.mfa_number}
              </p>
            </>
          ) : null}
          {job.state === 'mfa_code_needed' || job.state === 'mfa_code_wrong' ? (
            <form className={styles.row} onSubmit={onCode}>
              <label className={styles.label}>
                Six-digit code
                <input
                  className={styles.input}
                  inputMode="numeric"
                  autoComplete="one-time-code"
                  maxLength={6}
                  value={code}
                  onChange={(e) => setCode(e.target.value.replace(/\D/g, ''))}
                />
              </label>
              <button className={styles.button} type="submit" disabled={busy || code.length !== 6}>
                Send code
              </button>
            </form>
          ) : null}
        </div>
      ) : job ? (
        <p className={styles.lede}>{STATE_TEXT[job.state] ?? job.state}</p>
      ) : null}

      {notEnabled ? (
        <p className={styles.error} role="alert">
          Storing a Blackboard password is not turned on for this account yet. You will be able to sign in to Blackboard
          yourself in a window instead.
        </p>
      ) : null}

      {showForm && !notEnabled ? (
        <form className={styles.form} onSubmit={onSave}>
          <p className={styles.lede}>
            Your password is encrypted in this browser to the sign-in worker&rsquo;s key before it is sent, so this site and
            its database can never read it. The worker uses it only to start a Microsoft sign-in; you finish each one on
            your phone. It is deleted automatically at the end of the term plus 14 days, or after 120 days unused, and at
            once when you disconnect.
          </p>
          <label className={styles.label}>
            NetID
            <input className={styles.input} autoComplete="username" value={netid} onChange={(e) => setNetid(e.target.value)} />
          </label>
          <label className={styles.label}>
            NetID password
            <input
              className={styles.input}
              type="password"
              autoComplete="current-password"
              value={password}
              onChange={(e) => setPassword(e.target.value)}
            />
          </label>
          <div className={styles.row}>
            <button className={styles.button} type="submit" disabled={busy || !key}>
              Save and sign in
            </button>
            {key ? <span className={styles.mono}>Worker key {key.fingerprint}</span> : null}
          </div>
        </form>
      ) : null}

      <div className={styles.row}>
        {canRetry ? (
          <button className={styles.quiet} type="button" onClick={() => void onRetry()} disabled={busy}>
            Sign in again
          </button>
        ) : null}
        {status !== 'none' && status !== 'disconnected' ? (
          confirmDisconnect ? (
            <>
              <span className={styles.lede}>Delete the stored password and the Blackboard session?</span>
              <button className={styles.button} type="button" onClick={() => void onDisconnect()} disabled={busy}>
                Disconnect
              </button>
              <button className={styles.quiet} type="button" onClick={() => setConfirmDisconnect(false)}>
                Keep
              </button>
            </>
          ) : (
            <button className={styles.quiet} type="button" onClick={() => setConfirmDisconnect(true)}>
              Disconnect…
            </button>
          )
        ) : null}
      </div>

      {error ? (
        <p className={styles.error} role="alert">
          {error}
        </p>
      ) : null}
    </section>
  );
}
