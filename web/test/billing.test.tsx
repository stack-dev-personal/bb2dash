/**
 * Phase 31 (brief 127): the billing display rules, the plan cards, the overview, the fake checkout and
 * the entitlement gate. The browser client is stubbed: plans and invoices come from `tables`, every rpc
 * from `rpcs`, and the `billing` edge function from a stubbed fetch, so nothing touches the network.
 */

import { QueryClient, QueryClientProvider } from '@tanstack/react-query';
import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import type { ReactNode } from 'react';
import { beforeEach, describe, expect, it, vi } from 'vitest';

const tables: Record<string, unknown[]> = {};
const rpcs: Record<string, { data: unknown; error: unknown }> = {};
const push = vi.fn();

function chain(table: string) {
  const builder: Record<string, unknown> = {};
  for (const m of ['select', 'eq', 'in', 'order', 'limit']) builder[m] = () => builder;
  builder.then = (resolve: (v: unknown) => unknown) => resolve({ data: tables[table] ?? [], error: null });
  return builder;
}

vi.mock('@/lib/supabase/client', () => ({
  getSupabaseBrowserClient: () => ({
    from: (t: string) => chain(t),
    rpc: async (fn: string) => rpcs[fn] ?? { data: null, error: { code: 'PGRST202', message: 'missing' } },
    auth: { getSession: async () => ({ data: { session: { access_token: 'jwt' } } }) },
  }),
}));
vi.mock('@/lib/supabase/env', () => ({ supabaseUrl: () => 'https://example.test', supabaseAnonKey: () => 'anon' }));
vi.mock('next/navigation', () => ({ useRouter: () => ({ push }) }));
vi.mock('next/link', () => ({
  default: ({ href, children, className }: { href: string; children: ReactNode; className?: string }) => (
    <a href={href} className={className}>
      {children}
    </a>
  ),
}));

const billing = await import('@/lib/billing');
const { PlanCards } = await import('@/components/billing/PlanCards');
const { BillingOverview } = await import('@/components/billing/BillingOverview');
const { FakeCheckout } = await import('@/components/billing/FakeCheckout');
const { EntitlementGate } = await import('@/components/billing/EntitlementGate');

type Ent = import('@/lib/billing').Entitlements;

const FREE: Ent = {
  plan_id: 'free',
  plan_name: 'Free',
  source: 'default',
  status: 'none',
  ai_modes: ['byok'],
  ai_monthly_cap_usd_micros: 0,
  allowed_model_tiers: [],
  max_courses: 6,
  current_period_end: null,
  cancel_at_period_end: false,
  provider_subscription_id: null,
};
const STUDENT: Ent = {
  ...FREE,
  plan_id: 'student',
  plan_name: 'Student',
  source: 'subscription',
  status: 'active',
  ai_modes: ['byok', 'app_key'],
  ai_monthly_cap_usd_micros: 3_000_000,
  allowed_model_tiers: ['haiku', 'sonnet'],
  max_courses: null,
  current_period_end: '2027-01-10T17:00:00Z',
  provider_subscription_id: 'sub_fake_1',
};
const OWNER: Ent = { ...STUDENT, plan_id: 'owner', plan_name: 'Owner', source: 'grant', status: 'comped', ai_modes: ['subscription_cli', 'byok', 'app_key'], ai_monthly_cap_usd_micros: null };

const PLANS = [
  { id: 'free', name: 'Free', tagline: 'Bring your own AI key.', price_cents: 0, billing_interval: 'month', is_public: true, sort_order: 10, ai_modes: ['byok'], ai_monthly_cap_usd_micros: 0, allowed_model_tiers: [], max_courses: 6, features: ['Planner'] },
  { id: 'student', name: 'Student', tagline: 'AI included.', price_cents: 600, billing_interval: 'month', is_public: true, sort_order: 20, ai_modes: ['byok', 'app_key'], ai_monthly_cap_usd_micros: 3_000_000, allowed_model_tiers: ['haiku', 'sonnet'], max_courses: null, features: [] },
  { id: 'plus', name: 'Plus', tagline: 'More AI.', price_cents: 1200, billing_interval: 'month', is_public: true, sort_order: 30, ai_modes: ['byok', 'app_key'], ai_monthly_cap_usd_micros: 8_000_000, allowed_model_tiers: ['haiku', 'sonnet', 'opus'], max_courses: null, features: [] },
];

function wrap(ui: ReactNode) {
  const qc = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(<QueryClientProvider client={qc}>{ui}</QueryClientProvider>);
}

const fetchMock = vi.fn();
beforeEach(() => {
  for (const k of Object.keys(tables)) delete tables[k];
  for (const k of Object.keys(rpcs)) delete rpcs[k];
  fetchMock.mockReset();
  push.mockReset();
  vi.stubGlobal('fetch', fetchMock);
});

function respond(status: number, body: unknown) {
  fetchMock.mockResolvedValueOnce(new Response(JSON.stringify(body), { status }));
}

// ---------------------------------------------------------------- rules
describe('billing rules', () => {
  it('allows each feature from its one field', () => {
    expect(billing.allows(FREE, { kind: 'ai_mode', mode: 'app_key' })).toBe(false);
    expect(billing.allows(STUDENT, { kind: 'ai_mode', mode: 'app_key' })).toBe(true);
    expect(billing.allows(STUDENT, { kind: 'model_tier', tier: 'opus', mode: 'app_key' })).toBe(false);
    expect(billing.allows(STUDENT, { kind: 'model_tier', tier: 'opus', mode: 'byok' })).toBe(true);
    expect(billing.allows(FREE, { kind: 'model_tier', tier: 'haiku', mode: 'app_key' })).toBe(false);
    expect(billing.allows(FREE, { kind: 'courses', count: 6 })).toBe(true);
    expect(billing.allows(FREE, { kind: 'courses', count: 7 })).toBe(false);
    expect(billing.allows(STUDENT, { kind: 'courses', count: 40 })).toBe(true);
    expect(billing.allows(null, { kind: 'courses', count: 1 })).toBe(false);
  });

  it('formats money and allowances without inventing figures', () => {
    expect(billing.formatUsdCents(600)).toBe('$6');
    expect(billing.formatUsdCents(1250)).toBe('$12.50');
    expect(billing.formatUsdMicros(420_000)).toBe('$0.42');
    expect(billing.describeAiAllowance(FREE)).toBe('Bring your own API key');
    expect(billing.describeAiAllowance(STUDENT)).toBe('AI included up to $3.00 a month');
    expect(billing.describeAiAllowance(OWNER)).toBe('AI included, uncapped');
    expect(billing.capShare(1_500_000, 3_000_000)).toBe(0.5);
    expect(billing.capShare(9_000_000, 3_000_000)).toBe(1);
    expect(billing.capShare(null, 3_000_000)).toBeNull();
    expect(billing.capShare(5, null)).toBeNull();
  });

  it('names each status and each card action', () => {
    expect(billing.describeStatus(OWNER)).toBe('Comped');
    expect(billing.describeStatus(FREE)).toBe('No subscription');
    expect(billing.describeStatus({ ...STUDENT, status: 'past_due' })).toBe('Payment failed, retrying');
    expect(billing.describeStatus({ ...STUDENT, cancel_at_period_end: true })).toBe('Cancels at period end');
    expect(billing.planAction(PLANS[1], FREE)).toBe('checkout');
    expect(billing.planAction(PLANS[0], FREE)).toBe('current');
    expect(billing.planAction(PLANS[2], STUDENT)).toBe('manage');
    expect(billing.planAction(PLANS[2], OWNER)).toBe('none');
    expect(billing.planAction(PLANS[2], undefined)).toBe('none');
  });
});

// ---------------------------------------------------------------- plan cards
describe('PlanCards', () => {
  it('on Free: marks Free current and sends a checkout for a paid plan to its URL', async () => {
    const go = vi.fn();
    respond(200, { url: 'https://checkout.stripe.com/c/pay/cs_test_1' });
    wrap(<PlanCards plans={PLANS} current={FREE} go={go} />);
    expect(screen.getByText('Your plan')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: 'Choose Student' }));
    await waitFor(() => expect(go).toHaveBeenCalledWith('https://checkout.stripe.com/c/pay/cs_test_1'));
    const [url, init] = fetchMock.mock.calls[0];
    expect(url).toBe('https://example.test/functions/v1/billing');
    expect(JSON.parse(init.body)).toEqual({ action: 'checkout', plan_id: 'student' });
    expect(init.headers.Authorization).toBe('Bearer jwt');
  });

  it('shows the function’s refusal and does not navigate', async () => {
    const go = vi.fn();
    respond(409, { error: 'You already have a plan. Use Manage billing to change or cancel it.' });
    wrap(<PlanCards plans={PLANS} current={FREE} go={go} />);
    fireEvent.click(screen.getByRole('button', { name: 'Choose Plus' }));
    expect(await screen.findByRole('alert')).toHaveTextContent('You already have a plan');
    expect(go).not.toHaveBeenCalled();
  });

  it('a subscriber switches through the portal; a comped account has no buttons to buy', () => {
    const { unmount } = wrap(<PlanCards plans={PLANS} current={STUDENT} />);
    expect(screen.getAllByRole('button', { name: 'Switch in Manage billing' })).toHaveLength(2);
    unmount();
    wrap(<PlanCards plans={PLANS} current={OWNER} />);
    expect(screen.queryByRole('button')).toBeNull();
  });
});

// ---------------------------------------------------------------- overview
describe('BillingOverview', () => {
  it('shows the plan, the renewal date, usage against the cap, and the invoices', async () => {
    rpcs.billing_entitlements = { data: [STUDENT], error: null };
    rpcs.ai_usage_month = {
      data: [{ cost_usd_micros: 1_600_000, app_key_cost_usd_micros: 1_500_000, byok_cost_usd_micros: 100_000, input_tokens: 12000, output_tokens: 3400, calls: 9 }],
      error: null,
    };
    tables.billing_invoices = [
      { provider_invoice_id: 'in_fake_1', number: 'FAKE-0001', status: 'paid', amount_due_cents: 600, amount_paid_cents: 600, period_start: null, period_end: null, hosted_invoice_url: null, invoice_created_at: '2026-12-10T17:00:00Z' },
    ];
    wrap(<BillingOverview />);
    expect(await screen.findByRole('heading', { name: 'Student' })).toBeInTheDocument();
    expect(screen.getByText('Renews')).toBeInTheDocument();
    expect(screen.getByText('Jan 10, 2027')).toBeInTheDocument();
    const bar = await screen.findByRole('progressbar', { name: 'Included AI used this month' });
    expect(bar).toHaveAttribute('value', '1500000');
    expect(bar).toHaveAttribute('max', '3000000');
    expect(screen.getByText('$1.50 of $3.00 included.')).toBeInTheDocument();
    expect(await screen.findByText('FAKE-0001')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Manage billing' })).toBeInTheDocument();
  });

  it('says usage is not tracked yet when Phase 30’s function is missing, and offers a plan on Free', async () => {
    rpcs.billing_entitlements = { data: [FREE], error: null };
    wrap(<BillingOverview />);
    expect(await screen.findByText('Usage tracking is not on this database yet.')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'Choose a plan' })).toHaveAttribute('href', '/billing/plans');
    expect(screen.queryByRole('button', { name: 'Manage billing' })).toBeNull();
    expect(await screen.findByText('No invoices yet.')).toBeInTheDocument();
  });

  it('after checkout, waits for the confirmation on Free and names the plan once it lands', async () => {
    rpcs.billing_entitlements = { data: [FREE], error: null };
    const { unmount } = wrap(<BillingOverview justCheckedOut />);
    expect(await screen.findByText(/Waiting for the payment provider/)).toBeInTheDocument();
    unmount();
    rpcs.billing_entitlements = { data: [STUDENT], error: null };
    wrap(<BillingOverview justCheckedOut />);
    expect(await screen.findByText('You are on Student.')).toBeInTheDocument();
  });

  it('a comped account shows Comped and no buy or manage buttons', async () => {
    rpcs.billing_entitlements = { data: [OWNER], error: null };
    wrap(<BillingOverview />);
    expect(await screen.findByText('Comped')).toBeInTheDocument();
    expect(screen.queryByRole('link', { name: /plan/i })).toBeNull();
    expect(screen.queryByRole('button', { name: 'Manage billing' })).toBeNull();
  });
});

// ---------------------------------------------------------------- fake checkout
describe('FakeCheckout', () => {
  const SESSION = { session: { id: 'cs_fake_1', status: 'open', plan_id: 'student', plan_name: 'Student', amount_cents: 600, currency: 'usd' } };

  function fill(card: string) {
    fireEvent.change(screen.getByLabelText('Card number'), { target: { value: card } });
    fireEvent.change(screen.getByLabelText('Expiry'), { target: { value: '12 / 34' } });
    fireEvent.change(screen.getByLabelText('CVC'), { target: { value: '123' } });
    fireEvent.click(screen.getByRole('button', { name: 'Pay $6' }));
  }

  it('pays with 4242 and goes to /billing?checkout=success; sends only the card number', async () => {
    respond(200, SESSION);
    respond(200, { outcome: 'paid' });
    wrap(<FakeCheckout sessionId="cs_fake_1" />);
    expect(await screen.findByRole('heading', { name: 'bb2dash Student' })).toBeInTheDocument();
    fill('4242 4242 4242 4242');
    await waitFor(() => expect(push).toHaveBeenCalledWith('/billing?checkout=success'));
    expect(JSON.parse(fetchMock.mock.calls[1][1].body)).toEqual({
      action: 'fake_complete',
      session_id: 'cs_fake_1',
      card_number: '4242 4242 4242 4242',
    });
  });

  it('shows a decline and stays', async () => {
    respond(200, SESSION);
    respond(402, { error: 'Your card was declined. (Test card 4000 0000 0000 0002.)' });
    respond(200, SESSION); // every billing read is read again after an action
    wrap(<FakeCheckout sessionId="cs_fake_1" />);
    await screen.findByRole('heading', { name: 'bb2dash Student' });
    fill('4000 0000 0000 0002');
    expect(await screen.findByRole('alert')).toHaveTextContent('declined');
    expect(push).not.toHaveBeenCalled();
  });

  it('says a paid session is paid, and a Stripe-mode 404 plainly', async () => {
    respond(200, { session: { ...SESSION.session, status: 'complete' } });
    const { unmount } = wrap(<FakeCheckout sessionId="cs_fake_1" />);
    expect(await screen.findByText('This checkout is already paid.')).toBeInTheDocument();
    unmount();
    respond(404, { error: 'Not available with the Stripe provider.' });
    wrap(<FakeCheckout sessionId="cs_x_1" />);
    expect(await screen.findByRole('alert')).toHaveTextContent('Not available with the Stripe provider.');
  });
});

// ---------------------------------------------------------------- gate
describe('EntitlementGate', () => {
  it('renders the feature when the plan allows it, a locked line with a plans link when not, nothing while loading', async () => {
    rpcs.billing_entitlements = { data: [FREE], error: null };
    const { unmount, container } = wrap(
      <EntitlementGate feature={{ kind: 'ai_mode', mode: 'app_key' }} lockedText="Included AI is on Student and Plus.">
        <p>AI on the app</p>
      </EntitlementGate>,
    );
    expect(container).toBeEmptyDOMElement();
    expect(await screen.findByText('Included AI is on Student and Plus.')).toBeInTheDocument();
    expect(screen.getByRole('link', { name: 'See plans' })).toHaveAttribute('href', '/billing/plans');
    expect(screen.queryByText('AI on the app')).toBeNull();
    unmount();

    rpcs.billing_entitlements = { data: [STUDENT], error: null };
    wrap(
      <EntitlementGate feature={{ kind: 'ai_mode', mode: 'app_key' }}>
        <p>AI on the app</p>
      </EntitlementGate>,
    );
    expect(await screen.findByText('AI on the app')).toBeInTheDocument();
  });
});
