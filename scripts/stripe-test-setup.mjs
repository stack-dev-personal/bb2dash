// bb2dash :: scripts/stripe-test-setup.mjs — Phase 31 (brief 127). Sets up a Stripe account's TEST MODE
// for bb2dash, idempotently: the two products and their monthly prices (found later by lookup key, so no
// price id is ever stored), a customer-portal configuration, and the webhook endpoint.
//
//   STRIPE_SECRET_KEY=sk_test_... node scripts/stripe-test-setup.mjs \
//       --webhook-url https://<project-ref>.supabase.co/functions/v1/billing-webhook \
//       [--return-url http://localhost:3000/billing] [--dry-run]
//
// It refuses any key that is not a test key. Run it on your own machine (the cloud sessions cannot reach
// api.stripe.com). The webhook's signing secret is printed ONCE, when the endpoint is created: put it in
// the function secrets straight away (`supabase secrets set STRIPE_WEBHOOK_SECRET=whsec_...`); it is never
// written to a file. Re-running changes nothing that already exists.
//
// The prices here must equal billing_plans.price_cents in migration 270 (600 and 1200 cents a month).

import { pathToFileURL } from 'node:url';

export const STRIPE_API_VERSION = '2025-03-31.basil';

export const PRODUCTS = [
  { id: 'bb2dash_student', name: 'bb2dash Student', lookupKey: 'bb2dash_student_monthly', cents: 600 },
  { id: 'bb2dash_plus', name: 'bb2dash Plus', lookupKey: 'bb2dash_plus_monthly', cents: 1200 },
];

// Mirrors supabase/functions/_shared/billing/normalize.ts HANDLED_EVENT_TYPES.
export const WEBHOOK_EVENTS = [
  'checkout.session.completed',
  'customer.subscription.created',
  'customer.subscription.updated',
  'customer.subscription.deleted',
  'customer.subscription.paused',
  'customer.subscription.resumed',
  'invoice.created',
  'invoice.finalized',
  'invoice.paid',
  'invoice.payment_failed',
  'invoice.payment_succeeded',
  'invoice.updated',
  'invoice.voided',
  'invoice.marked_uncollectible',
];

export function assertTestKey(key) {
  if (!key || !/^(sk|rk)_test_[A-Za-z0-9]+$/.test(key)) {
    throw new Error('STRIPE_SECRET_KEY must be a test-mode key (sk_test_... or rk_test_...). bb2dash never uses live keys.');
  }
}

function formEncode(params, prefix = '', out = []) {
  for (const [k, v] of Object.entries(params)) {
    if (v === undefined || v === null) continue;
    const key = prefix ? `${prefix}[${k}]` : k;
    if (Array.isArray(v)) v.forEach((item, i) => (typeof item === 'object' ? formEncode(item, `${key}[${i}]`, out) : out.push(`${encodeURIComponent(`${key}[${i}]`)}=${encodeURIComponent(item)}`)));
    else if (typeof v === 'object') formEncode(v, key, out);
    else out.push(`${encodeURIComponent(key)}=${encodeURIComponent(String(v))}`);
  }
  return out;
}

export async function setup({ key, webhookUrl, returnUrl, fetchImpl = fetch, dryRun = false, log = console.log }) {
  assertTestKey(key);
  if (!webhookUrl || !/^https:\/\//.test(webhookUrl)) throw new Error('--webhook-url must be an https URL (the billing-webhook function).');

  async function call(method, path, params = {}) {
    const body = formEncode(params).join('&');
    const url = method === 'GET' && body ? `https://api.stripe.com/v1${path}?${body}` : `https://api.stripe.com/v1${path}`;
    if (dryRun && method !== 'GET') {
      log(`[dry run] ${method} ${path} ${decodeURIComponent(body)}`);
      return { id: `dry_${path.replace(/\W/g, '_')}`, secret: 'whsec_dry_run' };
    }
    const res = await fetchImpl(url, {
      method,
      headers: {
        Authorization: `Bearer ${key}`,
        'Stripe-Version': STRIPE_API_VERSION,
        ...(method === 'POST' ? { 'Content-Type': 'application/x-www-form-urlencoded' } : {}),
      },
      body: method === 'POST' ? body : undefined,
    });
    const json = await res.json().catch(() => ({}));
    if (res.status === 404) return null;
    if (!res.ok) throw new Error(`Stripe ${method} ${path}: ${res.status} ${json.error?.message ?? ''}`);
    return json;
  }

  const priceIds = {};
  for (const p of PRODUCTS) {
    if (!(await call('GET', `/products/${p.id}`))) {
      await call('POST', '/products', { id: p.id, name: p.name, metadata: { app: 'bb2dash' } });
      log(`created product ${p.id}`);
    } else log(`product ${p.id} exists`);

    const found = await call('GET', '/prices', { 'lookup_keys[]': p.lookupKey, active: true, limit: 1 });
    if (found?.data?.[0]) {
      priceIds[p.id] = found.data[0].id;
      log(`price ${p.lookupKey} exists`);
    } else {
      const price = await call('POST', '/prices', {
        product: p.id,
        currency: 'usd',
        unit_amount: p.cents,
        recurring: { interval: 'month' },
        lookup_key: p.lookupKey,
      });
      priceIds[p.id] = price.id;
      log(`created price ${p.lookupKey}`);
    }
  }

  const configs = await call('GET', '/billing_portal/configurations', { is_default: true, limit: 1 });
  if (configs?.data?.[0]) log('portal configuration exists (default); edit it in the dashboard if needed');
  else {
    await call('POST', '/billing_portal/configurations', {
      business_profile: { headline: 'bb2dash (test mode)' },
      default_return_url: returnUrl,
      features: {
        invoice_history: { enabled: true },
        payment_method_update: { enabled: true },
        subscription_cancel: { enabled: true, mode: 'at_period_end' },
        subscription_update: {
          enabled: true,
          default_allowed_updates: ['price'],
          proration_behavior: 'none',
          products: PRODUCTS.map((p) => ({ product: p.id, prices: [priceIds[p.id]] })),
        },
      },
    });
    log('created portal configuration');
  }

  const endpoints = await call('GET', '/webhook_endpoints', { limit: 100 });
  if (endpoints?.data?.some((e) => e.url === webhookUrl)) {
    log('webhook endpoint exists. Its secret cannot be read again; roll it in the dashboard if you lost it.');
  } else {
    const ep = await call('POST', '/webhook_endpoints', { url: webhookUrl, enabled_events: WEBHOOK_EVENTS, api_version: STRIPE_API_VERSION });
    log('created webhook endpoint. Set this secret now, it is shown only once:');
    log(`  supabase secrets set STRIPE_WEBHOOK_SECRET=${ep.secret}`);
  }
  return { priceIds };
}

if (import.meta.url === pathToFileURL(process.argv[1]).href) {
  const arg = (name) => {
    const i = process.argv.indexOf(name);
    return i > 0 ? process.argv[i + 1] : undefined;
  };
  setup({
    key: process.env.STRIPE_SECRET_KEY,
    webhookUrl: arg('--webhook-url'),
    returnUrl: arg('--return-url') ?? 'http://localhost:3000/billing',
    dryRun: process.argv.includes('--dry-run'),
  }).catch((e) => {
    console.error(`stripe-test-setup: ${e.message}`);
    process.exit(1);
  });
}
