'use client';

import type { SupabaseBrowserClient } from './supabase/client';

/**
 * The Connections page's reads and writes (Phase 29, migrations 250-253). Every write is one of the
 * SECURITY DEFINER functions that take the owner from the session; nothing here names a user id except
 * the seal's payload, which must say who it belongs to.
 *
 * Untyped at this boundary until `database.types.ts` is regenerated from a database that has 250-253;
 * the row types below are the migrations' columns.
 */

export type ConnectionStatus = 'none' | 'connecting' | 'connected' | 'needs_signin' | 'bad_password' | 'disconnected';

export interface BbConnection {
  status: ConnectionStatus;
  netid_hint: string | null;
  password_expires_at: string | null;
  last_ok_at: string | null;
}

export interface LoginJob {
  id: string;
  kind: 'sign_in' | 'profile_wipe';
  state: string;
  mfa_number: string | null;
  finished_at: string | null;
}

export interface WorkerKey {
  key_id: string;
  public_key: string;
  fingerprint: string;
}

interface Untyped {
  rpc(fn: string, args?: object): PromiseLike<{ data: unknown; error: { message: string; code?: string } | null }>;
  from(table: string): {
    select(cols: string): {
      eq(col: string, v: unknown): { maybeSingle(): PromiseLike<{ data: unknown; error: { message: string } | null }> };
      order(col: string, o: { ascending: boolean }): {
        limit(n: number): PromiseLike<{ data: unknown; error: { message: string } | null }>;
      };
    };
  };
}

const raw = (sb: SupabaseBrowserClient): Untyped => sb as unknown as Untyped;

function must<T>(res: { data: unknown; error: { message: string; code?: string } | null }): T {
  if (res.error) throw Object.assign(new Error(res.error.message), { code: (res.error as { code?: string }).code });
  return res.data as T;
}

export async function readConnection(sb: SupabaseBrowserClient): Promise<BbConnection | null> {
  const res = await raw(sb).from('bb_connections').select('status, netid_hint, password_expires_at, last_ok_at').order('updated_at', { ascending: false }).limit(1);
  return (must<BbConnection[]>(res) ?? [])[0] ?? null;
}

export async function readLatestJob(sb: SupabaseBrowserClient): Promise<LoginJob | null> {
  const res = await raw(sb).from('bb_login_jobs').select('id, kind, state, mfa_number, finished_at').order('created_at', { ascending: false }).limit(1);
  return (must<LoginJob[]>(res) ?? [])[0] ?? null;
}

export async function readActiveKey(sb: SupabaseBrowserClient): Promise<WorkerKey | null> {
  const res = await raw(sb).from('bb_credential_keys').select('key_id, public_key, fingerprint').eq('active', true).maybeSingle();
  return must<WorkerKey | null>(res);
}

export async function putCredential(sb: SupabaseBrowserClient, ciphertextHex: string, keyId: string, hint: string): Promise<string> {
  return must<string>(await raw(sb).rpc('bb_credential_put', { p_ciphertext: ciphertextHex, p_key_id: keyId, p_netid_hint: hint }));
}

export async function requestSignIn(sb: SupabaseBrowserClient): Promise<string> {
  return must<string>(await raw(sb).rpc('bb_signin_request'));
}

export async function submitCode(sb: SupabaseBrowserClient, jobId: string, code: string): Promise<boolean> {
  return must<boolean>(await raw(sb).rpc('bb_login_submit_code', { p_job: jobId, p_code: code }));
}

export async function disconnect(sb: SupabaseBrowserClient): Promise<void> {
  must<string>(await raw(sb).rpc('bb_disconnect'));
}

export async function resetCalendarFeed(sb: SupabaseBrowserClient): Promise<string> {
  return must<string>(await raw(sb).rpc('calendar_feed_reset'));
}

export async function revokeCalendarFeed(sb: SupabaseBrowserClient): Promise<boolean> {
  return must<boolean>(await raw(sb).rpc('calendar_feed_revoke'));
}

/** True for the refusal bb_credential_put gives an account that is not on the allow-list (Q1 (a)). */
export function isNotEnabled(error: unknown): boolean {
  return error instanceof Error && /not enabled for this account/.test(error.message);
}

// ---------------------------------------------------------------------------------------------------
// First run (Phase 29): onboarding state (240's profiles) and the first sync (254).

export interface SyncRequest {
  id: string;
  state: 'queued' | 'claimed' | 'done' | 'failed' | 'cancelled';
  error: string | null;
}

export async function setOnboardingState(sb: SupabaseBrowserClient, state: 'in_progress' | 'complete'): Promise<void> {
  const { data } = await sb.auth.getUser();
  const uid = data.user?.id;
  if (!uid) return;
  const table = (sb as unknown as {
    from(t: 'profiles'): { update(v: object): { eq(c: string, v: string): PromiseLike<{ error: { message: string } | null }> } };
  }).from('profiles');
  const res = await table.update({ onboarding_state: state }).eq('id', uid);
  if (res.error) throw new Error(res.error.message);
}

export async function requestFirstSync(sb: SupabaseBrowserClient): Promise<string> {
  return String(must<number | string>(await raw(sb).rpc('bb_ingest_request')));
}

export async function readLatestSync(sb: SupabaseBrowserClient): Promise<SyncRequest | null> {
  const q = (sb as unknown as {
    from(t: 'agent_requests'): {
      select(c: string): {
        eq(c: string, v: string): {
          order(c: string, o: { ascending: boolean }): { limit(n: number): PromiseLike<{ data: unknown; error: { message: string } | null }> };
        };
      };
    };
  }).from('agent_requests');
  const res = await q.select('id, state, result').eq('kind', 'sync').order('created_at', { ascending: false }).limit(1);
  const row = (must<{ id: number | string; state: SyncRequest['state']; result: { error?: string } | null }[]>(res) ?? [])[0];
  return row ? { id: String(row.id), state: row.state, error: row.result?.error ?? null } : null;
}

/** The 55000 refusals of bb_ingest_request, as the step's own words. */
export function firstSyncRefusal(error: unknown): 'connect_first' | 'term_first' | null {
  if (!(error instanceof Error)) return null;
  if (/connect Blackboard first/.test(error.message)) return 'connect_first';
  if (/pick your term first/.test(error.message)) return 'term_first';
  return null;
}
