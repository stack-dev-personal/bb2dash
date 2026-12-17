import type { Metadata } from 'next';
import { ArchiveScreen } from '@/components/archive/ArchiveScreen';
import styles from '../Shell.module.css';

export const metadata: Metadata = {
  title: 'Archive · bb2dash',
};

/**
 * /archive: the terms that are over, each with its courses' grade records and the GPA from the
 * official grades entered (Phase 32, migration 280). Reached from the account menu and from Grades.
 */
export default function ArchivePage() {
  return (
    <>
      <header className={styles.header}>
        <div className={styles.headerText}>
          <span className={styles.kicker}>Past terms</span>
          <h1 className={styles.title}>Archive</h1>
        </div>
      </header>

      <ArchiveScreen />
    </>
  );
}
