/**
 * The worker's database port: the five `connect_*` functions of migration 251, called as the login role
 * `connect_runner`, which holds no table grant. The owner of each job comes back from `connect_claim` and
 * is never sent: every call names the job and this runner, and the database checks the claim.
 * No query text carries a secret; the ciphertext only ever comes *out* of the database.
 */

import pg from 'pg';

import type { IngestRpc } from './ingest.js';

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

/** The crawl entry points of migration 254, as the same login role. */
export function pgIngestRpc(pool: pg.Pool, runner: string): IngestRpc {
  const q = async <R extends pg.QueryResultRow>(text: string, values: unknown[]): Promise<R[]> =>
    (await pool.query<R>(text, values)).rows;
  const ymd = (d: Date | string | null): string | null =>
    d === null ? null : typeof d === 'string' ? d.slice(0, 10) : d.toISOString().slice(0, 10);
  return {
    async ingestClaim() {
      const rows = await q<{ request_id: string; owner_id: string }>(
        'select request_id, owner_id from public.connect_ingest_claim($1)',
        [runner],
      );
      const r = rows[0];
      return r ? { requestId: String(r.request_id), ownerId: r.owner_id } : null;
    },
    async ingestContext(requestId) {
      const rows = await q<{ owner_id: string; bb_term_name: string | null; start_date: Date | string | null; end_date: Date | string | null }>(
        'select owner_id, bb_term_name, start_date::text as start_date, end_date::text as end_date from public.connect_ingest_context($1, $2)',
        [requestId, runner],
      );
      const r = rows[0];
      return r ? { ownerId: r.owner_id, bbTermName: r.bb_term_name, startDate: ymd(r.start_date), endDate: ymd(r.end_date) } : null;
    },
    async ingestRegister(requestId, runId) {
      const rows = await q<{ ok: boolean }>('select public.connect_ingest_register($1, $2, $3) as ok', [requestId, runner, runId]);
      return rows[0]?.ok === true;
    },
    async ingestOutcome(requestId) {
      const rows = await q<{ status: string }>('select status from public.connect_ingest_outcome($1, $2)', [requestId, runner]);
      return rows[0] ? { status: rows[0].status } : null;
    },
    async ingestClose(requestId, state, report) {
      await q('select public.connect_ingest_close($1, $2, $3, $4)', [requestId, runner, state, JSON.stringify(report)]);
    },
    async ingestSigninLapsed(requestId) {
      await q('select public.connect_ingest_signin_lapsed($1, $2)', [requestId, runner]);
    },
  };
}
