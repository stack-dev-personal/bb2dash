'use client';

/**
 * bb2dash — the AI provider settings (Phase 30), the database half.
 *
 *   read    ai_settings_view()              (264)  the caller's own facts, never the key
 *   pick    ai_settings_set_mode(p_mode)    (261)  refuses a mode the plan or the key does not allow
 *   save    POST /functions/v1/ai-key              the edge function checks, seals and stores the key;
 *                                                  the key goes there and nowhere else (not PostgREST,
 *                                                  not this app's cache, not a log)
 *   remove  user_secret_revoke('anthropic_api_key') (260)  drops the ciphertext
 */

import { queryOptions, useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import { getSupabaseBrowserClient } from './supabase/client';
import { supabaseAnonKey, supabaseUrl } from './supabase/env';
import { untypedClient } from './queries.sync';
import { aiKeyErrorLine, normalizeAiSettings, setModeErrorLine, type AiMode, type AiSettings } from './ai-settings';

export const aiSettingsKeys = {
  all: () => ['ai-settings'] as const,
} as const;

export async function fetchAiSettings(): Promise<AiSettings> {
  const { data, error } = await untypedClient().rpc('ai_settings_view');
  if (error) throw new Error(error.message || 'Could not read your AI settings.');
  const settings = normalizeAiSettings(data);
  if (!settings) throw new Error('The AI settings came back in a shape this page does not know.');
  return settings;
}

export function aiSettingsOptions() {
  return queryOptions({ queryKey: aiSettingsKeys.all(), queryFn: fetchAiSettings, staleTime: 30_000 });
}

export function useAiSettings() {
  return useQuery(aiSettingsOptions());
}

export async function setAiMode(mode: AiMode): Promise<void> {
  const { error } = await untypedClient().rpc('ai_settings_set_mode', { p_mode: mode });
  if (error) throw new Error(setModeErrorLine(error.message ?? ''));
}

export interface SavedKey {
  status: 'valid' | 'unverified';
  hint: string | null;
}

/** Sends the key to the `ai-key` function under the user's own JWT. The key is never stored here. */
export async function saveAiKey(key: string, fetchImpl: typeof fetch = fetch): Promise<SavedKey> {
  const {
    data: { session },
  } = await getSupabaseBrowserClient().auth.getSession();
  const token = session?.access_token;
  if (!token) throw new Error(aiKeyErrorLine('not_signed_in', 401));
  const res = await fetchImpl(`${supabaseUrl()}/functions/v1/ai-key`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}`, apikey: supabaseAnonKey() },
    body: JSON.stringify({ key: key.trim() }),
  });
  let body: Record<string, unknown> = {};
  try {
    body = (await res.json()) as Record<string, unknown>;
  } catch {
    /* a gateway error page: keep the status */
  }
  if (!res.ok) throw new Error(aiKeyErrorLine(typeof body.code === 'string' ? body.code : null, res.status));
  return {
    status: body.status === 'valid' ? 'valid' : 'unverified',
    hint: typeof body.hint === 'string' ? body.hint : null,
  };
}

export async function revokeAiKey(): Promise<void> {
  const { error } = await untypedClient().rpc('user_secret_revoke', { p_kind: 'anthropic_api_key' });
  if (error) throw new Error('The key could not be removed. Try again.');
}

/** The three writes, each re-reading the view when it settles. */
export function useAiSettingsActions() {
  const queryClient = useQueryClient();
  const onSettled = () => queryClient.invalidateQueries({ queryKey: aiSettingsKeys.all() });
  return {
    setMode: useMutation({ mutationFn: setAiMode, onSettled }),
    saveKey: useMutation({ mutationFn: (key: string) => saveAiKey(key), onSettled }),
    revokeKey: useMutation({ mutationFn: revokeAiKey, onSettled }),
  };
}
