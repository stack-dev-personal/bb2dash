/**
 * The job loop: claim one job, do it, report, repeat. One tenant per job, one job at a time.
 *
 *   sign_in       open that tenant's own browser profile, run the driver; the credential is fetched and
 *                 opened only if Blackboard's session is dead (the driver asks for it then)
 *   profile_wipe  delete that tenant's browser profile (the cookies), then report it
 *
 * Written against ports so it runs on the laptop now and a hosted worker later with no change here: the
 * browser, the database and the key file are all injected.
 */

import type { ConnectRpc } from './db.js';
import { signIn, type Clock, type DriverConfig, type Outcome, type SignInPage } from './driver.js';
import { openPassword, SealedError, type KeyPair } from './sealed.js';

export interface BrowserPort {
  /** Opens the tenant's persistent profile; `close` must be called. */
  open(ownerId: string): Promise<{ page: SignInPage; close(): Promise<void> }>;
  wipe(ownerId: string): Promise<void>;
}

export interface WorkerDeps {
  rpc: ConnectRpc;
  browser: BrowserPort;
  keys: Map<string, KeyPair>;
  clock: Clock;
  log: (line: string) => void;
  config?: Partial<DriverConfig>;
}

/**
 * Refuses to run when the key file and the database disagree about any key both hold, or when the
 * database's active key (the one browsers seal to now) is not in this worker's key file.
 */
export async function checkKeys(rpc: ConnectRpc, keys: Map<string, KeyPair>): Promise<void> {
  const db = await rpc.activeFingerprints();
  for (const [keyId, { fingerprint, active }] of db) {
    const mine = keys.get(keyId);
    if (mine && mine.fingerprint !== fingerprint) {
      throw new SealedError(`key ${keyId}: this worker's fingerprint does not match the database's`);
    }
    if (active && !mine) throw new SealedError(`the active key ${keyId} is not in this worker's key file`);
  }
}

/** Runs one job if one is queued. Returns what it did, for the log and tests. */
export async function runOnce(deps: WorkerDeps): Promise<{ jobId: string; kind: string; outcome: string } | null> {
  const { rpc, log } = deps;
  const job = await deps.rpc.claim();
  if (!job) return null;
  log(`connect: claimed ${job.kind} ${job.jobId}`);

  if (job.kind === 'profile_wipe') {
    await deps.browser.wipe(job.ownerId);
    await rpc.profileWiped(job.jobId);
    return { jobId: job.jobId, kind: job.kind, outcome: 'done' };
  }

  const session = await deps.browser.open(job.ownerId);
  let outcome: Outcome;
  try {
    outcome = await signIn({
      page: session.page,
      clock: deps.clock,
      log,
      config: deps.config,
      relay: {
        publish: (state, detail) => rpc.publish(job.jobId, state, detail?.number),
        takeCode: () => rpc.takeCode(job.jobId),
      },
      credentials: {
        async open() {
          const sealed = await rpc.credential(job.jobId);
          if (sealed.ownerId !== job.ownerId) throw new SealedError('the credential is for another user');
          const pair = deps.keys.get(sealed.keyId);
          if (!pair) throw new SealedError(`this worker holds no private key for ${sealed.keyId}`);
          try {
            return await openPassword(sealed.ciphertext, pair, { owner: job.ownerId });
          } finally {
            sealed.ciphertext.fill(0);
          }
        },
      },
    });
  } finally {
    await session.close();
  }
  return { jobId: job.jobId, kind: job.kind, outcome };
}
