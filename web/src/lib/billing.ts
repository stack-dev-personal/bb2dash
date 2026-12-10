/**
 * bb2dash — billing display rules (Phase 31, brief 127). Pure: no React, no Supabase.
 *
 * Every figure shown on the billing pages comes from a database row (plans, the user's subscription,
 * invoices, and Phase 30's usage function); these helpers only format them. Nothing here invents a
 * number: a value the database did not give is shown as missing, never as a guess.
 */

/** The row billing_entitlements() returns (migration 272). */
export interface Entitlements {
  plan_id: string;
  plan_name: string;
  source: 'grant' | 'subscription' | 'default' | string;
  status: string;
  ai_modes: string[];
  ai_monthly_cap_usd_micros: number | null;
  allowed_model_tiers: string[];
  max_courses: number | null;
  current_period_end: string | null;
  cancel_at_period_end: boolean;
  provider_subscription_id: string | null;
}

/** A gateable capability. Each maps to one field of Entitlements, read in `allows` and nowhere else. */
export type Feature =
  | { kind: 'ai_mode'; mode: 'byok' | 'app_key' | 'subscription_cli' }
  | { kind: 'model_tier'; tier: 'haiku' | 'sonnet' | 'opus'; mode: 'byok' | 'app_key' | 'subscription_cli' }
  | { kind: 'courses'; count: number };

/** The one client-side gate. The database (and Phase 30's runner) enforce the same row server-side. */
export function allows(e: Entitlements | null | undefined, feature: Feature): boolean {
  if (!e) return false;
  switch (feature.kind) {
    case 'ai_mode':
      return e.ai_modes.includes(feature.mode);
    case 'model_tier':
      // Tiers limit only what the app pays for: with their own key (or Stack's own CLI) any tier goes.
      if (!e.ai_modes.includes(feature.mode)) return false;
      return feature.mode !== 'app_key' || e.allowed_model_tiers.includes(feature.tier);
    case 'courses':
      return e.max_courses === null || feature.count <= e.max_courses;
  }
}

/** $6, $12, $0: whole dollars without cents, otherwise two places. */
export function formatUsdCents(cents: number): string {
  const dollars = cents / 100;
  return Number.isInteger(dollars) ? `$${dollars}` : `$${dollars.toFixed(2)}`;
}

/** USD millionths to dollars, two places ($3.00, $0.42). */
export function formatUsdMicros(micros: number): string {
  return `$${(micros / 1_000_000).toFixed(2)}`;
}

/** How a plan's AI allowance reads on a card and on the billing page. */
export function describeAiAllowance(p: { ai_modes: string[]; ai_monthly_cap_usd_micros: number | null }): string {
  const appPays = p.ai_modes.includes('app_key');
  if (!appPays) return 'Bring your own API key';
  if (p.ai_monthly_cap_usd_micros === null) return 'AI included, uncapped';
  return `AI included up to ${formatUsdMicros(p.ai_monthly_cap_usd_micros)} a month`;
}

/** Stripe's subscription status, in words. */
export function describeStatus(e: Pick<Entitlements, 'source' | 'status' | 'cancel_at_period_end'>): string {
  if (e.source === 'grant') return 'Comped';
  if (e.source === 'default') return 'No subscription';
  if (e.cancel_at_period_end) return 'Cancels at period end';
  switch (e.status) {
    case 'active':
      return 'Active';
    case 'trialing':
      return 'Trial';
    case 'past_due':
      return 'Payment failed, retrying';
    default:
      return e.status;
  }
}

/** The share of the month's app-paid AI allowance used, 0 to 1, or null when there is no cap to compare. */
export function capShare(usedMicros: number | null | undefined, capMicros: number | null): number | null {
  if (usedMicros === null || usedMicros === undefined || capMicros === null || capMicros <= 0) return null;
  return Math.min(1, Math.max(0, usedMicros / capMicros));
}

/** "Dec 10, 2026" in New York time, the app's clock. */
export function formatBillingDate(iso: string | null): string {
  if (!iso) return '—';
  return new Intl.DateTimeFormat('en-US', { timeZone: 'America/New_York', month: 'short', day: 'numeric', year: 'numeric' }).format(
    new Date(iso),
  );
}

/** What the plan card's button does for this user, given the plan in force. */
export function planAction(
  plan: { id: string; price_cents: number },
  current: Pick<Entitlements, 'plan_id' | 'source'> | null | undefined,
): 'current' | 'checkout' | 'manage' | 'none' {
  if (!current) return 'none';
  if (plan.id === current.plan_id) return 'current';
  if (current.source === 'grant') return 'none';
  if (current.source === 'subscription') return 'manage';
  return plan.price_cents > 0 ? 'checkout' : 'none';
}
