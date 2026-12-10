'use client';

import { useCallback, useEffect, useRef, useState } from 'react';
import {
  firstSyncRefusal,
  readLatestSync,
  requestFirstSync,
  type SyncRequest,
} from '@/lib/queries.connections';
import { getSupabaseBrowserClient, type SupabaseBrowserClient } from '@/lib/supabase/client';
import styles from './Connections.module.css';

/**
 * The wizard's last step (Phase 29, migration 254): queue the first Blackboard sync for this account and
 * follow it. The connect worker crawls in the student's own signed-in browser profile, so nothing here
 * asks for a password. A session Blackboard has ended sends the student back to the Blackboard step.
 */
export interface FirstSyncProps {
  client?: SupabaseBrowserClient;
  pollMs?: number;
  /** Called once the sync has finished (done), and by "Finish" whatever its state. */
  onFinish: () => void;
  /** Sends the student back to a step that must come first. */
  onGoTo: (step: 'term' | 'blackboard') => void;
}

const FAILURE_TEXT: Record<string, string> = {
  signin_needed: 'Blackboard signed you out before the sync could start. Sign in again on the Blackboard step, then try again.',
  blackboard_unreachable: 'Blackboard did not answer. Try again in a few minutes.',
  no_term: 'Your term has no Blackboard name yet. Check the term step.',
};

export function FirstSync({ client, pollMs = 5000, onFinish, onGoTo }: FirstSyncProps) {
  const sb = client ?? getSupabaseBrowserClient();
  const [sync, setSync] = useState<SyncRequest | null>(null);
  const [busy, setBusy] = useState(false);
  const [refusal, setRefusal] = useState<'connect_first' | 'term_first' | null>(null);
  const [error, setError] = useState<string | null>(null);
  const finished = useRef(false);

  const refresh = useCallback(async () => {
    try {
      setSync(await readLatestSync(sb));
    } catch {
      /* the next poll tries again */
    }
  }, [sb]);

  useEffect(() => {
    let alive = true;
    readLatestSync(sb)
      .then((s) => {
        if (alive) setSync(s);
      })
      .catch(() => undefined);
    return () => {
      alive = false;
    };
  }, [sb]);

  const open = sync?.state === 'queued' || sync?.state === 'claimed';
  useEffect(() => {
    if (!open) return;
    const t = setInterval(() => void refresh(), pollMs);
    return () => clearInterval(t);
  }, [open, pollMs, refresh]);

  useEffect(() => {
    if (sync?.state === 'done' && !finished.current) {
      finished.current = true;
      onFinish();
    }
  }, [sync, onFinish]);

  async function start() {
    setBusy(true);
    setError(null);
    setRefusal(null);
    try {
      await requestFirstSync(sb);
      await refresh();
    } catch (caught) {
      const r = firstSyncRefusal(caught);
      if (r) setRefusal(r);
      else setError('Could not start the sync.');
    } finally {
      setBusy(false);
    }
  }

  return (
    <section className={styles.panel} aria-labelledby="first-sync-heading">
      <h2 id="first-sync-heading" className={styles.heading}>Building your dashboard</h2>
      <p className={styles.lede}>
        The first sync reads every course in your term from Blackboard: assignments, due dates, grades and
        announcements. It takes a few minutes and runs without you.
      </p>
      {refusal === 'connect_first' ? (
        <p className={styles.error} role="alert">
          Connect Blackboard first.{' '}
          <button className={styles.quiet} type="button" onClick={() => onGoTo('blackboard')}>Go to Blackboard</button>
        </p>
      ) : null}
      {refusal === 'term_first' ? (
        <p className={styles.error} role="alert">
          Pick your term first.{' '}
          <button className={styles.quiet} type="button" onClick={() => onGoTo('term')}>Go to term</button>
        </p>
      ) : null}
      {error ? <p className={styles.error} role="alert">{error}</p> : null}

      {sync?.state === 'queued' ? <p className={styles.status} role="status">Waiting for a sync worker…</p> : null}
      {sync?.state === 'claimed' ? <p className={styles.status} role="status">Reading Blackboard…</p> : null}
      {sync?.state === 'done' ? <p className={styles.status} role="status">Done. Your dashboard is ready.</p> : null}
      {sync?.state === 'failed' ? (
        <p className={styles.error} role="alert">
          {FAILURE_TEXT[sync.error ?? ''] ?? 'The sync did not finish. Try again.'}
        </p>
      ) : null}

      <div className={styles.row}>
        {!open ? (
          <button className={styles.button} type="button" disabled={busy} onClick={() => void start()}>
            {sync ? 'Sync again' : 'Start the first sync'}
          </button>
        ) : null}
        {sync?.state === 'failed' && sync.error === 'signin_needed' ? (
          <button className={styles.quiet} type="button" onClick={() => onGoTo('blackboard')}>Sign in again</button>
        ) : null}
      </div>
    </section>
  );
}
