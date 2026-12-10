import type { Metadata } from 'next';
import { BlackboardConnect } from '@/components/connections/BlackboardConnect';
import { CalendarFeed } from '@/components/connections/CalendarFeed';
import styles from '@/components/connections/Connections.module.css';

export const metadata: Metadata = {
  title: 'Connections · bb2dash',
};

/**
 * Connections (Phase 29): Blackboard (the stored, sealed sign-in and its status) and the calendar feed.
 * The AI provider panel joins this page from Phase 30.
 */
export default function ConnectionsPage() {
  return (
    <main className={styles.page}>
      <h1 className={styles.heading}>Connections</h1>
      <BlackboardConnect />
      <CalendarFeed />
    </main>
  );
}
