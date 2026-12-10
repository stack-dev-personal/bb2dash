// Phase 31 (brief 127): scripts/stripe-test-setup.mjs against a fake Stripe. No network.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { PRODUCTS, WEBHOOK_EVENTS, setup } from './stripe-test-setup.mjs';
import { HANDLED_EVENT_TYPES } from '../supabase/functions/_shared/billing/normalize.ts';

function fakeStripe(existing = {}) {
  const calls = [];
  const fetchImpl = async (url, init) => {
    const u = new URL(url);
    calls.push(`${init.method} ${u.pathname}`);
    const ok = (b) => new Response(JSON.stringify(b), { status: 200 });
    if (init.method === 'GET' && u.pathname.startsWith('/v1/products/')) {
      return existing.products ? ok({ id: 'x' }) : new Response('{}', { status: 404 });
    }
    if (init.method === 'GET' && u.pathname === '/v1/prices') return ok({ data: existing.prices ? [{ id: 'price_1' }] : [] });
    if (init.method === 'GET' && u.pathname === '/v1/billing_portal/configurations') return ok({ data: existing.portal ? [{ id: 'bpc_1' }] : [] });
    if (init.method === 'GET' && u.pathname === '/v1/webhook_endpoints') {
      return ok({ data: existing.webhook ? [{ url: 'https://ref.supabase.co/functions/v1/billing-webhook' }] : [] });
    }
    if (u.pathname === '/v1/webhook_endpoints') return ok({ id: 'we_1', secret: 'whsec_new' });
    return ok({ id: 'obj_1' });
  };
  return { calls, fetchImpl };
}

const base = { key: 'sk_test_abc', webhookUrl: 'https://ref.supabase.co/functions/v1/billing-webhook', returnUrl: 'http://localhost:3000/billing', log: () => {} };

test('refuses live keys and a non-https webhook', async () => {
  await assert.rejects(setup({ ...base, key: 'sk_live_abc' }), /test-mode/);
  await assert.rejects(setup({ ...base, webhookUrl: 'http://x' }), /https/);
});

test('a fresh account gets two products, two prices, a portal and an endpoint; the secret is logged once', async () => {
  const { calls, fetchImpl } = fakeStripe();
  const lines = [];
  await setup({ ...base, fetchImpl, log: (l) => lines.push(l) });
  assert.equal(calls.filter((c) => c === 'POST /v1/products').length, 2);
  assert.equal(calls.filter((c) => c === 'POST /v1/prices').length, 2);
  assert.equal(calls.filter((c) => c === 'POST /v1/billing_portal/configurations').length, 1);
  assert.equal(calls.filter((c) => c === 'POST /v1/webhook_endpoints').length, 1);
  assert.equal(lines.filter((l) => l.includes('whsec_new')).length, 1);
});

test('re-running against a set-up account writes nothing', async () => {
  const { calls, fetchImpl } = fakeStripe({ products: true, prices: true, portal: true, webhook: true });
  await setup({ ...base, fetchImpl });
  assert.deepEqual(calls.filter((c) => c.startsWith('POST')), []);
});

test('the endpoint subscribes to exactly what the normalizer handles, and prices match migration 270', () => {
  assert.deepEqual([...WEBHOOK_EVENTS].sort(), [...HANDLED_EVENT_TYPES].sort());
  assert.deepEqual(PRODUCTS.map((p) => [p.lookupKey, p.cents]), [['bb2dash_student_monthly', 600], ['bb2dash_plus_monthly', 1200]]);
});
