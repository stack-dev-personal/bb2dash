/**
 * bb2dash — billing reads and the one billing write path (Phase 31, brief 127).
 *
 *   billing_plans              270: the public plans (and the comped one, to whoever holds it)
 *   billing_entitlements()     272: what the signed-in user may do; the ONE place entitlements are read
 *   billing_subscriptions      270: the user's own, through row security
 *   billing_invoices           270: the user's own, newest first
 *   ai_usage_month()           Phase 30 (migrations 260-269): this month's AI spend. Optional: until it
 *                              exists the usage line says so instead of showing a number.
 *   edge function `billing`    every change: checkout, portal, and the fake provider's pages
 *
 * Conventions are `queries.workspace-proposals.ts`'s: keys in `billingKeys`, `xOptions()` returning
 * queryOptions, `useX()` hooks, throw on error. Users never write a billing table; every change goes
 * through the edge function and arrives back as a provider event, so after any action every billing
 * read is invalidated whole.
 */

import { queryOptions, useMutation, useQuery, useQueryClient } from '@tanstack/react-query';
import type { Entitlements } from './billing';
import { untypedClient } from './queries.sync';
import { getSupabaseBrowserClient } from './supabase/client';
import { supabaseAnonKey, supabaseUrl } from './supabase/env';

export interface PlanRow {
  id: string;
  name: string;
  tagline: string;
  price_cents: number;
  billing_interval: string;
  is_public: boolean;
  sort_order: number;
  ai_modes: string[];
  ai_monthly_cap_usd_micros: number | null;
  allowed_model_tiers: string[];
  max_courses: number | null;
  features: string[];
}

export interface SubscriptionRow {
  provider: string;
  provider_subscription_id: string;
  plan_id: string;
  status: string;
  current_period_start: string | null;
  current_period_end: string | null;
  cancel_at_period_end: boolean;
  canceled_at: string | null;
}

export interface InvoiceRow {
  provider_invoice_id: string;
  number: string | null;
  status: string;
  amount_due_cents: number;
  amount_paid_cents: number;
  period_start: string | null;
  period_end: string | null;
  hosted_invoice_url: string | null;
  invoice_created_at: string;
}

/** Phase 30's ai_usage_month() row, as agreed with that thread (2026-12-10). */
export interface AiUsageMonth {
  cost_usd_micros: number;
  app_key_cost_usd_micros: number;
  byok_cost_usd_micros: number;
  input_tokens: number;
  output_tokens: number;
  calls: number;
}

const PLAN_COLUMNS =
  'id, name, tagline, price_cents, billing_interval, is_public, sort_order, ai_modes, ai_monthly_cap_usd_micros, ' +
  'allowed_model_tiers, max_courses, features';
const SUBSCRIPTION_COLUMNS =
  'provider, provider_subscription_id, plan_id, status, current_period_start, current_period_end, cancel_at_period_end, canceled_at';
const INVOICE_COLUMNS =
  'provider_invoice_id, number, status, amount_due_cents, amount_paid_cents, period_start, period_end, hosted_invoice_url, invoice_created_at';

/** Relation or function not on this database yet (see queries.workspace-proposals.ts). */
const NOT_YET_THERE: ReadonlySet<string> = new Set(['PGRST205', 'PGRST202', '42P01', '42883']);

/**
 * Read whenever looked at. Billing changes off this page (Stripe's checkout and portal, a webhook
 * minutes later), and a full page load restores the persisted cache, which the app's default 60 s
 * would otherwise treat as fresh: a user back from Stripe's portal would see the old plan.
 */
const ALWAYS_STALE_MS = 0;

export const billingKeys = {
  all: () => ['billing'] as const,
  plans: () => ['billing', 'plans'] as const,
  entitlements: () => ['billing', 'entitlements'] as const,
  subscriptions: () => ['billing', 'subscriptions'] as const,
  invoices: () => ['billing', 'invoices'] as const,
  usage: () => ['billing', 'usage'] as const,
  fakeSession: (id: string) => ['billing', 'fake-session', id] as const,
} as const;

/**
 * The billing tables are typed by hand in database.types.ts until it is regenerated, and Phase 30's
 * ai_usage_month() is not in it at all: read through the un-narrowed client and pin every row to an
 * interface above (the queries.sync.ts pattern).
 */
const db = untypedClient;

export const plansOptions = () =>
  queryOptions({
    queryKey: billingKeys.plans(),
    staleTime: ALWAYS_STALE_MS,
    queryFn: async (): Promise<PlanRow[]> => {
      const { data, error } = await db().from('billing_plans').select(PLAN_COLUMNS).order('sort_order');
      if (error) throw new Error(error.message);
      return (data ?? []) as unknown as PlanRow[];
    },
  });

export const entitlementsOptions = () =>
  queryOptions({
    queryKey: billingKeys.entitlements(),
    staleTime: ALWAYS_STALE_MS,
    queryFn: async (): Promise<Entitlements> => {
      const { data, error } = await db().rpc('billing_entitlements');
      if (error) throw new Error(error.message);
      const row = (Array.isArray(data) ? data[0] : data) as Entitlements | undefined;
      if (!row) throw new Error('No entitlements returned.');
      // bigint: a number from PostgREST, but keep the cap numeric whatever the transport did.
      const cap = row.ai_monthly_cap_usd_micros;
      return { ...row, ai_monthly_cap_usd_micros: cap === null ? null : Number(cap) };
    },
  });

export const subscriptionsOptions = () =>
  queryOptions({
    queryKey: billingKeys.subscriptions(),
    staleTime: ALWAYS_STALE_MS,
    queryFn: async (): Promise<SubscriptionRow[]> => {
      const { data, error } = await db()
        .from('billing_subscriptions')
        .select(SUBSCRIPTION_COLUMNS)
        .order('updated_at', { ascending: false })
        .limit(10);
      if (error) throw new Error(error.message);
      return (data ?? []) as unknown as SubscriptionRow[];
    },
  });

export const invoicesOptions = () =>
  queryOptions({
    queryKey: billingKeys.invoices(),
    staleTime: ALWAYS_STALE_MS,
    queryFn: async (): Promise<InvoiceRow[]> => {
      const { data, error } = await db()
        .from('billing_invoices')
        .select(INVOICE_COLUMNS)
        .order('invoice_created_at', { ascending: false })
        .limit(24);
      if (error) throw new Error(error.message);
      return (data ?? []) as unknown as InvoiceRow[];
    },
  });

/** null while Phase 30's function is not on this database. */
export const usageOptions = () =>
  queryOptions({
    queryKey: billingKeys.usage(),
    staleTime: ALWAYS_STALE_MS,
    queryFn: async (): Promise<AiUsageMonth | null> => {
      const { data, error } = await db().rpc('ai_usage_month');
      if (error) {
        if (error.code && NOT_YET_THERE.has(error.code)) return null;
        throw new Error(error.message);
      }
      const row = Array.isArray(data) ? data[0] : data;
      if (!row) return null;
      // bigint columns arrive as numbers or strings depending on size; normalise to numbers.
      return {
        cost_usd_micros: Number(row.cost_usd_micros ?? 0),
        app_key_cost_usd_micros: Number(row.app_key_cost_usd_micros ?? 0),
        byok_cost_usd_micros: Number(row.byok_cost_usd_micros ?? 0),
        input_tokens: Number(row.input_tokens ?? 0),
        output_tokens: Number(row.output_tokens ?? 0),
        calls: Number(row.calls ?? 0),
      };
    },
  });

export const usePlans = () => useQuery(plansOptions());
export const useEntitlements = () => useQuery(entitlementsOptions());
export const useSubscriptions = () => useQuery(subscriptionsOptions());
export const useInvoices = () => useQuery(invoicesOptions());
export const useAiUsage = () => useQuery(usageOptions());

/* ---------------------------------------------------------------------------
 * The edge function
 * ------------------------------------------------------------------------ */

export type BillingAction =
  | { action: 'checkout'; plan_id: string }
  | { action: 'portal' }
  | { action: 'fake_session'; session_id: string }
  | { action: 'fake_complete'; session_id: string; card_number: string }
  | { action: 'fake_portal'; op: string; plan_id?: string };

export class BillingRequestError extends Error {
  readonly status: number;
  constructor(status: number, message: string) {
    super(message);
    this.name = 'BillingRequestError';
    this.status = status;
  }
}

export async function callBilling<T = Record<string, unknown>>(body: BillingAction): Promise<T> {
  const {
    data: { session },
  } = await getSupabaseBrowserClient().auth.getSession();
  const token = session?.access_token;
  if (!token) throw new BillingRequestError(401, 'Your session has expired. Sign in again.');

  const res = await fetch(`${supabaseUrl()}/functions/v1/billing`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}`, apikey: supabaseAnonKey() },
    body: JSON.stringify(body),
  });
  let json: Record<string, unknown> = {};
  try {
    json = (await res.json()) as Record<string, unknown>;
  } catch {
    /* non-JSON body: keep the status */
  }
  if (!res.ok) throw new BillingRequestError(res.status, typeof json.error === 'string' ? json.error : `Billing failed (${res.status}).`);
  return json as T;
}

export const fakeSessionOptions = (sessionId: string) =>
  queryOptions({
    queryKey: billingKeys.fakeSession(sessionId),
    staleTime: ALWAYS_STALE_MS,
    queryFn: async () =>
      (
        await callBilling<{
          session: { id: string; status: string; plan_id: string; plan_name: string; amount_cents: number; currency: string };
        }>({ action: 'fake_session', session_id: sessionId })
      ).session,
    retry: false,
  });

export const useFakeSession = (sessionId: string) => useQuery(fakeSessionOptions(sessionId));

/**
 * A billing action. Checkout and portal answer with a URL the browser goes to (Stripe's page, or the
 * fake one); the fake actions change state at once. Either way every billing read is invalidated.
 */
export function useBillingAction() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: (body: BillingAction) => callBilling<{ url?: string; outcome?: string }>(body),
    onSettled: () => qc.invalidateQueries({ queryKey: billingKeys.all() }),
  });
}
