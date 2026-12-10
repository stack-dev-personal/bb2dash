/**
 * The worker's database port: the five `connect_*` functions of migration 251, called as the login role
 * `connect_runner`, which holds no table grant. The owner of each job comes back from `connect_claim` and
 * is never sent: every call names the job and this runner, and the database checks the claim.
 * No query text carries a secret; the ciphertext only ever comes *out* of the database.
 */

import pg from 'pg';

export type JobKind = 'sign_in' | 'profile_wipe';

export interface ClaimedJob {
  jobId: string;
  ownerId: string;
  kind: JobKind;
}

export interface ConnectRpc {
  claim(): Promise<ClaimedJob | null>;
  credential(jobId: string): Promise<{ keyId: string; ciphertext: Uint8Array; ownerId: string }>;
  publish(jobId: string, state: string, number?: string): Promise<void>;
  takeCode(jobId: string): Promise<string | null>;
  profileWiped(jobId: string): Promise<void>;
  activeFingerprints(): Promise<Map<string, { fingerprint: string; active: boolean }>>;
}

export function pgConnectRpc(pool: pg.Pool, runner: string): ConnectRpc {
  const q = async <R extends pg.QueryResultRow>(text: string, values: unknown[]): Promise<R[]> =>
    (await pool.query<R>(text, values)).rows;
  return {
    async claim() {
      const rows = await q<{ job_id: string; owner_id: string; kind: JobKind }>(
        'select job_id, owner_id, kind from public.connect_claim($1)',
        [runner],
      );
      const r = rows[0];
      return r ? { jobId: r.job_id, ownerId: r.owner_id, kind: r.kind } : null;
    },
    async credential(jobId) {
      const rows = await q<{ key_id: string; ciphertext: Buffer; owner_id: string }>(
        'select key_id, ciphertext, owner_id from public.connect_credential($1, $2)',
        [jobId, runner],
      );
      const r = rows[0];
      if (!r) throw new Error('connect_credential returned no row');
      return { keyId: r.key_id, ciphertext: new Uint8Array(r.ciphertext), ownerId: r.owner_id };
    },
    async publish(jobId, state, number) {
      await q('select public.connect_publish($1, $2, $3, $4)', [jobId, runner, state, number ?? null]);
    },
    async takeCode(jobId) {
      const rows = await q<{ code: string | null }>('select public.connect_take_code($1, $2) as code', [jobId, runner]);
      return rows[0]?.code ?? null;
    },
    async profileWiped(jobId) {
      await q('select public.connect_profile_wiped($1, $2)', [jobId, runner]);
    },
    async activeFingerprints() {
      // The runner holds no table grant; it reads the keys through 251's connect_key_fingerprints().
      const rows = await q<{ key_id: string; fingerprint: string; active: boolean }>(
        'select key_id, fingerprint, active from public.connect_key_fingerprints()',
        [],
      );
      return new Map(rows.map((r) => [r.key_id, { fingerprint: r.fingerprint, active: r.active }]));
    },
  };
}
