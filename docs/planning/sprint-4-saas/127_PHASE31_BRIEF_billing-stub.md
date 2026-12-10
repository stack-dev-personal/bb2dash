# 127 — Phase 31 brief, as built: subscription billing, stubbed (Stripe test mode)

Date 2026-12-10 · Sprint 4 (intake 122) · Thread "Stub subscription billing with Stripe test mode" · Migrations
**270-272** (block 270-279) · Branch `claude/project-thread-botkv2` · Status: **built and verified locally; not on any
Supabase project; not merged.**

## 1. What Stack asked for

> "we will not actually handle payments with stripe, but we will tab them out as if we were going to. I want to
> make it so that this app could be subscribed to by another syracuse student"

Intake 122 Q6, default (b), taken 2026-12-10: **Stripe test mode**. Real Checkout pages, test cards, no live key
anywhere, so no money can move. Until a Stripe test account exists, a **fake provider** stands in behind the same
interface.

## 2. Defaults taken (put to Stack on 2026-12-10; **Stack took all four the same day**, the plans "for now"; a change is a data edit)

| # | Question | Default built |
|---|---|---|
| B-1 | Stripe test keys | Stack creates a free Stripe account and sets the test keys as function secrets himself (no key in chat). Until then `BILLING_PROVIDER=fake`. |
| B-2 | Plans | **Free** $0 (bring your own key, 6 courses). **Student** $6/mo (the app pays for AI up to $3/mo, Haiku and Sonnet). **Plus** $12/mo (up to $8/mo, Opus too). |
| B-3 | Stack's own account | Comped **Owner** plan (`billing_grants`), never billed, uncapped, the only plan with `subscription_cli`. |
| B-4 | A lapsed subscription | Drops to Free. Nothing is deleted. Past Free's limits is read-only (enforced by the phases that own those features). |

## 3. The shape

```
browser ──JWT──▶ edge fn `billing` ──▶ provider (fake | Stripe test) ──▶ Checkout / Portal URL
                      │                                                         │
                      │ fake actions build Stripe-shaped events                 │ Stripe sends events
                      ▼                                                         ▼
               normalizeStripeEvent()  ◀──────── edge fn `billing-webhook` (signature checked)
                      │
                      ▼
          billing_apply_event()  (271, the ONE reducer, idempotent)
                      │
                      ▼
   billing_customers / _subscriptions / _invoices / _checkout_sessions / _events
                      │
                      ▼
          billing_entitlements()  (272, the ONE read)  ◀── web gate, Phase 30 cap, course limit
```

### Database (270-272)

* **`billing_plans`**: the catalogue, with the entitlements each plan grants (`ai_modes`, `ai_monthly_cap_usd_micros`,
  `allowed_model_tiers`, `max_courses`). The Stripe price is found by `price_lookup_key`, never a stored price id, so the
  same rows work against any test account and the fake.
* **`billing_customers`, `billing_subscriptions`, `billing_invoices`, `billing_checkout_sessions`**: Stripe-shaped, keyed
  on `owner_id` (Phase 28 contract v1). `status` is Stripe's own eight values, kept verbatim.
* **`billing_events`**: every event by `(provider, provider_event_id)`; a redelivery writes nothing. It stores the
  **normalized** event, not Stripe's raw payload (which carries name, email and address).
* **`billing_grants`**: comps. Seeded for `app_owner()` when it resolves (one-off seeding, contract §7).
* **Row security**: users read only their own rows; **no user role can write any billing table**. Every write is a
  SECURITY DEFINER function executable only by `service_role`.
* **`billing_apply_event(provider, event)`**: owner from the customer the app recorded (an owner named in the event must
  agree, and alone only binds a customer for a real user); an event older than the row is `stale`; an unknown plan,
  customer or an owner mismatch is `error` (recorded, not retried).
* **`billing_entitlements(p_user default auth.uid())`**: always one row. Grant wins, else the best `active` /
  `trialing` / `past_due` subscription (past_due keeps the plan during Stripe's retry window), else Free. SECURITY
  INVOKER; a user asking about someone else gets 42501. A job function owned by Phase 28's `tenant_job` (contract v3
  §4b) may call it too: 272 grants that role read access through its own `acting_owner()` policies, so it sees the
  account it acts for, and any other account reads as Free (fails closed). The check never resolves `auth.uid()` for
  such a caller (two nested IFs; test T15, which re-plans as `tenant_job` and was mutation-checked three ways).

### Edge functions

* **`billing`** (verify_jwt on): `checkout`, `portal`, and the fake provider's `fake_session`, `fake_complete`,
  `fake_portal`. The user comes from `auth.getUser(jwt)`, never the body. Return URLs come from an allow-list
  (`BILLING_ALLOWED_ORIGINS`), never from the `Origin` header.
* **`billing-webhook`** (verify_jwt **off**): Stripe-Signature verified over the raw body (HMAC-SHA256, 300 s tolerance,
  constant-time compare); a `livemode: true` event is refused with 400.
* Logic lives in `supabase/functions/_shared/billing/` with no Deno globals (the calendar-push convention), so Node runs
  the tests: `types`, `signature`, `normalize` (both pre-basil and basil shapes), `stripe` (fetch-based adapter),
  `fake`, `handler`, `webhook`, `store`.

### Web

`/billing` (plan, renewal, this month's AI use against the cap, invoices), `/billing/plans`, `/billing/fake-checkout`,
`/billing/fake-portal` (cancel at period end, resume, cancel now, switch plan, and two test-clock steps: renew, failed
renewal), a "Plan and billing" row in the account menu, a test-mode notice on every billing page, and
`<EntitlementGate>` over `allows()` in `web/src/lib/billing.ts`. Billing reads use `staleTime: 0`: billing changes off
the page, and the persisted cache would otherwise show the old plan for a minute after a return from Stripe.

## 4. Contracts with the other phases

* **Phase 28** (tenancy): billing tables follow contract v1 (`owner_id`, `(select auth.uid())` policies). No billing
  table has an owned parent, so no composite FK is needed. Billing needs only `auth.users`.
* **Phase 30** (AI providers), agreed in-thread 2026-12-10: mode names `byok`, `app_key`, `subscription_cli`; tiers
  `haiku`, `sonnet`, `opus`. Phase 30 owns `ai_usage_events` and `ai_usage_month(p_user, p_month)` returning
  `cost_usd_micros, app_key_cost_usd_micros, byok_cost_usd_micros, input_tokens, output_tokens, calls`. Its cap check
  calls `billing_entitlements(owner)` from its definer functions (owned by `postgres`, or by `tenant_job` acting for
  that owner) and compares the cap to `app_key_cost_usd_micros`.
  `/billing` reads `ai_usage_month()` and says "not on this database yet" until it exists.
* **Phase 27 / 29** (courses, onboarding): the course limit is `billing_entitlements(owner).max_courses`, enforced by
  migration **273** (apply after Phase 28's 249): a BEFORE INSERT/UPDATE trigger on `courses` refuses a new course past
  the limit with SQLSTATE 23514, message `billing: course limit`, the plan and count in DETAIL and a HINT naming
  `/billing/plans`. Phase 27's onboarding screen can catch that code and link to the plans. Appendix A has the rule.
  Phase 29's onboarding "plan" step can mount `<PlanCards>` as is.
* **Phase 30's meter**: `/billing` reads `ai_usage_month()` from 262 as built (checked 2026-12-10: 260-262 applied to
  a scratch database, the page's meter shows the app-paid part against the plan cap, `$1.25 of $3.00`, no page error).

## 5. Verification (2026-12-10)

| What | Result |
|---|---|
| SQL suite `db/tests/phase31_270_billing.sql` (T1-T14), on a local Postgres 16 with stub Supabase roles | **pass**; a deliberately widened grant makes T4 fail (the test bites) |
| `node --test supabase/functions/_shared/billing/billing_test.ts` | **18/18**; two deliberate mutations each caught |
| `deno check` of both functions and the shared folder (esm.sh mapped to npm, since esm.sh is blocked here) | **pass** |
| `scripts/billing-local-e2e.mjs`: real handler + real reducer + signed webhook, one rolled-back transaction | **13/13 steps** |
| `scripts/stripe-test-setup.test.mjs` | **4/4** |
| Web: `vitest` full suite | 4,077 tests, **1 failure that is not this phase's** (`PlannerWeek.series` "All events", fails identically on the base commit) |
| Web: `tsc`, `eslint`, `next build`, token audit | **pass** |
| Phase 28's local stack (`scripts/tenancy-localdb/up.sh`, supabase/postgres 17, migrations 001-245 plus 270-272), run by the Phase 28 thread | 270-272 **apply clean**; `phase28_tenancy_isolation` **still passes** with them in; this suite **passes** under the sign-up gate (bridge off, invite code, @syr.edu). Re-run at d6490be on **240-249 with the bridge off**: apply clean, this suite (with T15) and `phase28_tenancy_isolation` pass |
| Browser walk in Chromium against the local database (a scratch stand-in for the Supabase gateway) | plans, checkout, decline, pay, portal, failed renewal, cancel: **all passed, no page errors**; 3 layout defects found and fixed |

**Not verified**: anything against real Stripe (api.stripe.com is blocked from cloud sessions; needs Stack's test keys);
the functions deployed on Supabase (no branch exists; deploying to prod is not allowed).

## 6. Stack's steps to turn on Stripe test mode (B-1, his choice (a))

No Supabase branch exists, so the secrets go on the one project (`goultdzqcavefcgnifdy`). They do nothing until
`billing` and `billing-webhook` are deployed there, which Stack set for Phase 28's tenancy cut-over (2026-12-10).
Run in **PowerShell 7** (`-MaskInput`) from the repo on `claude/project-thread-botkv2`; no key is typed into a
command line, so none lands in the shell history.

1. Make a free Stripe account and keep the **Test mode** toggle on. Developers, API keys: reveal the `sk_test_...` key.
2. Products, prices, portal and webhook (idempotent; it refuses a live key):
   ```powershell
   $env:STRIPE_SECRET_KEY = Read-Host "Stripe sk_test key" -MaskInput
   node scripts/stripe-test-setup.mjs `
     --webhook-url https://goultdzqcavefcgnifdy.supabase.co/functions/v1/billing-webhook `
     --return-url https://web-git-claude-project-thread-botkv2-emstacho-sus-projects.vercel.app/billing
   ```
   It prints the webhook's `whsec_...` once.
3. Store both as function secrets, then clear them from the session:
   ```powershell
   $env:STRIPE_WEBHOOK_SECRET = Read-Host "whsec from step 2" -MaskInput
   supabase login   # only if the CLI is not signed in
   supabase secrets set --project-ref goultdzqcavefcgnifdy STRIPE_SECRET_KEY=$env:STRIPE_SECRET_KEY STRIPE_WEBHOOK_SECRET=$env:STRIPE_WEBHOOK_SECRET
   supabase secrets list --project-ref goultdzqcavefcgnifdy   # shows names and digests, never values
   Remove-Item Env:STRIPE_SECRET_KEY, Env:STRIPE_WEBHOOK_SECRET; Clear-Host
   ```
4. The session does the rest on his word: apply 270-272, deploy both functions, set `BILLING_PROVIDER=stripe` and
   `BILLING_ALLOWED_ORIGINS` (no key in either). Then pay on the preview with 4242 4242 4242 4242; `stripe trigger`
   and Stripe's test clocks exercise renewals and failures.

## 7. Known limits (by design, for a stub)

* No proration on a plan switch; the new price applies from the next renewal.
* Event order: an event older than the row is dropped as stale. Stripe's own advice for strict ordering is to re-fetch
  the object on each event; not done here (it needs the live API from the webhook).
* One customer per user per provider; switching a branch from fake to Stripe leaves fake customers, which `checkout`
  answers with a clear 409.
* Taxes, coupons, trials, receipts by email: none.

## Appendix A: migration 273, the course limit (built 2026-12-10, after Phase 28's 249)

`db/migrations/273_billing_course_limit.sql`, test `db/tests/phase31_273_course_limit.sql`.

* **Per account and per term.** Planning next term never needs this term's courses deleted; archived terms are history.
* **A course is a subject + number in that term, not a row.** GEO 103's lecture and recitation are two shells of one
  course; a second shell of a number already there never counts (case-insensitive).
* **The limit** is `billing_entitlements(owner).max_courses`; null (Student, Plus, Owner) is unlimited. A lapse to Free
  keeps every course already there (B-4) and refuses only the next new one.
* **Fires** on INSERT and on an UPDATE of `owner_id`, `term_id`, `subject` or `number`; a rename never counts.
* **Concurrency:** a transaction advisory lock on (owner, term) before counting, so two inserts cannot both pass.
* **Who:** `private.billing_enforce_course_limit()`, SECURITY DEFINER owned by postgres (counts every row of the account
  whatever the writer's row security shows), executable by no client role.

Verified on a local Postgres 16 stand-in (the 001 `courses` columns with Phase 28's `(owner_id, id)` key and an owner
policy; Phase 28's real stack could not be pulled here, Docker Hub rate-limited): T1-T9 pass, and five mutations each
fail it (rows instead of courses, no per-term filter, no owner filter, insert-only trigger, off by one). Then run by
the Phase 28 thread on its full stack (supabase/postgres 17, 001-239 + 230 + 240-249 at 140b783, bridge off): 270-273
apply clean; `phase31_270_billing`, `phase31_273_course_limit` and `phase28_tenancy_isolation` pass.

## Sources adapted

* Stripe webhook signature check: Stripe's "Verify webhook signatures manually" (docs.stripe.com/webhooks) and the
  shape of stripe-node's `constructEventAsync` with SubtleCrypto (github.com/stripe/stripe-node, MIT).
* Subscription / invoice field moves in API 2025-03-31.basil: docs.stripe.com/changelog/basil/2025-03-31/
  deprecate-subscription-current-period-start-and-end and .../adds-new-parent-field-to-invoicing-objects.
* Overall pattern (Checkout + portal + webhook into Postgres, entitlements from the subscription row): Vercel's
  `nextjs-subscription-payments` template and Supabase's Stripe webhook example. No code copied; the reducer, the
  fake provider and the entitlement rule are written for this repo.
