'use client';

import { useState } from 'react';
import { resetCalendarFeed, revokeCalendarFeed } from '@/lib/queries.connections';
import { getSupabaseBrowserClient, type SupabaseBrowserClient } from '@/lib/supabase/client';
import styles from './Connections.module.css';

/**
 * The calendar feed link (Phase 29, migration 253). The link is shown once, when it is made: only its
 * hash is stored, so a lost link is replaced, never recovered.
 */
export interface CalendarFeedProps {
  client?: SupabaseBrowserClient;
  /** The site's origin, for the link. Defaults to the page's own. */
  origin?: string;
}

export function CalendarFeed({ client, origin }: CalendarFeedProps) {
  const sb = client ?? getSupabaseBrowserClient();
  const [link, setLink] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);

  async function make() {
    setBusy(true);
    setError(null);
    setNote(null);
    try {
      const token = await resetCalendarFeed(sb);
      const base = origin ?? window.location.origin;
      setLink(`${base}/api/calendar/${token}.ics`);
    } catch {
      setError('Could not make a link.');
    } finally {
      setBusy(false);
    }
  }

  async function turnOff() {
    setBusy(true);
    try {
      await revokeCalendarFeed(sb);
      setLink(null);
      setNote('The link is off. Calendars that used it stop updating.');
    } catch {
      setError('Could not turn the link off.');
    } finally {
      setBusy(false);
    }
  }

  async function copy() {
    if (!link) return;
    try {
      await navigator.clipboard.writeText(link);
      setNote('Copied.');
    } catch {
      setNote('Select the link and copy it.');
    }
  }

  return (
    <section className={styles.panel} aria-labelledby="calendar-feed-heading">
      <h2 id="calendar-feed-heading" className={styles.heading}>
        Calendar
      </h2>
      <p className={styles.lede}>
        Subscribe to your due dates and exams from Google Calendar, Outlook or Apple Calendar with one private link. Anyone
        with the link can see those dates, so keep it to yourself; making a new link turns the old one off.
      </p>
      {link ? (
        <>
          <p className={styles.mono} data-testid="feed-link">
            {link}
          </p>
          <p className={styles.lede}>This is the only time the link is shown.</p>
        </>
      ) : null}
      <div className={styles.row}>
        {link ? (
          <button className={styles.button} type="button" onClick={() => void copy()}>
            Copy link
          </button>
        ) : null}
        <button className={link ? styles.quiet : styles.button} type="button" onClick={() => void make()} disabled={busy}>
          {link ? 'Make a new link' : 'Make my calendar link'}
        </button>
        <button className={styles.quiet} type="button" onClick={() => void turnOff()} disabled={busy}>
          Turn off
        </button>
      </div>
      {note ? <p className={styles.lede}>{note}</p> : null}
      {error ? (
        <p className={styles.error} role="alert">
          {error}
        </p>
      ) : null}
    </section>
  );
}
