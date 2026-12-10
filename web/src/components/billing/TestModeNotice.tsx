/**
 * The line on every billing page (Phase 31, brief 127): this is a test-mode stub and no real payment
 * can be taken. It is not dismissable on purpose.
 */
import styles from './Billing.module.css';

export function TestModeNotice() {
  return (
    <>
      <span className={styles.testMode}>Test mode</span>
      <p className={styles.testModeNote}>
        Billing runs in test mode: no real card is ever charged and no money moves. Pay with the test card 4242 4242 4242
        4242, any future expiry and any CVC; 4000 0000 0000 0002 shows a decline.
      </p>
    </>
  );
}
