# 130 · Phase 30: AI provider setup per user

Sprint 4 (multi-user SaaS), block 260-269. Branch `claude/project-thread-lhc2n1`. Built 2026-12-10.
Status: built and tested on a branch. **Nothing is applied to prod, nothing is deployed, nothing is merged.**

## What it does

Each account picks how its Workspace assistant is paid for:

| Mode | Who pays | Who may pick it | Path |
|---|---|---|---|
| `byok` | The user's own Anthropic API key | Anyone whose plan allows it (the default plan allows only this) | Claude Messages API with their key |
| `app_key` | The app, as an expense, up to the plan's monthly cap | Plans that include it (Phase 31) | Claude Messages API with the app's key |
| `subscription_cli` | Stack's Claude subscription | Stack only (an allow-list in the database) | `claude -p`, as today |

Stack's instance keeps working exactly as it does now: with no row chosen, the operator defaults to
`subscription_cli`, and the API router is off unless `WORKSPACE_AI_ROUTER=on`.

## Pieces

| Piece | File(s) |
|---|---|
| Secret storage, shared with Phase 29 | `db/migrations/260_user_secrets.sql`, `supabase/functions/_shared/sealed.ts` (copy in `workspace/src/secrets/sealed.ts`, kept identical by a test) |
| Mode, plan, operator allow-list | `261_ai_provider_settings.sql` |
| Prices and the usage meter | `262_ai_usage.sql` (`ai_model_prices`, `ai_usage_events`, `ai_usage_month`, the shape agreed with Phase 31) |
| Runner functions | `263_workspace_ai_runner.sql` (`workspace_ai_route`, `workspace_ai_usage_put`, `workspace_ai_key_rejected`, all for `workspace_runner` only) |
| The settings page's one read | `264_ai_settings_view.sql` |
| Key entry | edge function `supabase/functions/ai-key/` (check with one free call, seal, store) |
| Runner | `workspace/src/providers/anthropic-api.ts` (Messages API, streaming, manual tool loop), `providers/mcp-tools.ts` (the same MCP servers the CLI uses, as an MCP client), `ai-route.ts` (per-owner routing and metering), changes in `turn.ts`, `prepare.ts`, `jobs.ts`, `runner.ts`, `config.ts` |
| Keys and wiring | `scripts/ai-box-keygen.mjs`, `docker/workspace/compose.ai-router.yaml` (opt-in second compose file) |
| Settings page | `/settings/ai` (`web/src/components/settings/AiSettings.tsx`, `web/src/lib/ai-settings.ts`, `web/src/lib/queries.ai-settings.ts`), "AI provider" in the account menu |

## Design decisions (flagged; each is also a DECISIONS row)

* **D-1. Sealed boxes, not Supabase Vault.** A key is sealed with libsodium `crypto_box_seal` (X25519 +
  XSalsa20-Poly1305) to the public key of the one worker that uses it (`ai-v<n>`: the Workspace runner;
  `bb-v<n>`: Phase 29's `connect` worker). The private key exists only as a container file secret. Vault was
  rejected because `vault.decrypted_secrets` gives plaintext to any SQL session with the grant, so a SQL
  injection or a leaked service key would read every key. Here the database, the edge function, Vercel and
  the browser can never open a key. The sealed payload names its owner and kind, and the opener refuses a
  mismatch, so a ciphertext copied onto another row does not open.
* **D-2. The key is checked before it is stored.** The edge function calls Anthropic's `GET /v1/models` once
  (no tokens spent). A 401/403 stores nothing; another failure stores the key as `unverified`; the runner
  marks it `invalid` on its first 401. The reply carries the last four characters at most; the key is never
  logged and never returned.
* **D-3. `subscription_cli` is enforced in the database, not the UI.** Anthropic's terms let Stack's
  subscription serve Stack's own use only. `ai_operator_cli_owners` (no API role can read or write it, seeded
  with `app_owner()`) gates the mode in `ai_settings_set_mode`, in `ai_effective_mode` and in
  `workspace_ai_usage_put`.
* **D-4. The provider id `frontier-api` is reused** for the Messages API path, so the frozen checks of 140-143
  on `workspace_messages.provider` need no change.
* **D-5. The app-key cap is enforced twice.** The route refuses with `usage_limit` once the month's app-key
  spend reaches the cap; inside a turn, each call's `max_tokens` is cut to what the remaining budget can pay
  for at the output price, and a call that cannot fit 256 tokens ends the turn as `budget_exceeded`. A turn
  can still overshoot by its input tokens; the overshoot is at most one call's prompt.
* **D-6. Prices are data.** `ai_model_prices` is keyed by (model, effective_from); each usage row keeps the
  price row it was costed at, so history never re-prices. The seed is Anthropic's list price recorded
  2026-12-10 (Opus 5.5 $4/$20, Sonnet 5.5 $2/$10, Haiku 5.5 $0.10/$0.50 per MTok, Haiku's long-context rate
  above 100K prompt tokens). **Verify against anthropic.com/pricing before cut-over.**
* **D-7. CLI turns are recorded at the cost the CLI reports**, API turns at list price from token counts. Both
  land in the same table, so Stack's own usage shows on the same page.
* **D-8. The router is off by default** (`WORKSPACE_AI_ROUTER`), and its secrets come in a second compose file,
  so merging this changes nothing about the running Workspace until the cut-over turns it on.
* **D-9. Model tiers follow the plan.** The router's chosen tier (Haiku, Sonnet, Opus) is clamped to the
  highest tier the plan allows at or below it.
* **D-10. One owner per call, read from the claimed row, and row security on top.** No runner function takes
  an owner argument (tenancy contract v1, section 4). The three runner functions are owned by Phase 28's
  `tenant_job` (no BYPASSRLS) and act for the request's or conversation's owner first (contract v3, 4b), so
  row security scopes every read and write as well as the functions' own filters; they refuse when the
  claim's owner is not the acting owner. The tables give `tenant_job` only what the functions need (a key's
  status and use stamps, never an insert or delete of a key), narrower than the contract's example grant.
  User-called functions stay postgres-owned and use `auth.uid()`.

## Verified

* Migrations 260-264 apply cleanly on Phase 28's full local chain with its second half and the bridge off
  (001-249 plus Phase 27's 230, `scripts/tenancy-localdb/up.sh` from PR #150 at 21b188f).
* `db/tests/phase30_ai_providers.sql` passes there: secrets (no ciphertext readable by any API role, one live
  key per kind, revoke drops the ciphertext), modes (plan and allow-list gates), route (owner from the claimed
  request, byok hands over the sealed key and logs the use, refusals), usage (list-price costing, the cap,
  another user's month refused), and the settings view. A planted grant of the ciphertext column to
  `authenticated` makes it fail, and so does dropping the `tenant_job` policy on `user_secrets` (the byok
  route then finds no key), which shows the runner functions really run under row security.
* Workspace runner: typecheck clean, vitest 1,128 of 1,128 (22 new), a clean `npm ci` from the lockfile and
  `tsc` build load the new modules.
* Edge function logic: `node --test supabase/functions/ai-key/handler_test.ts`, 5 of 5, with the real
  libsodium (round trip, the owner taken from the JWT and never the body, a rejected key not stored).
* Keygen: 4 of 4, including libsodium sealing to the generated public key and opening with the private one.
* Web: typecheck clean; vitest 4,080 of 4,081, the one failure being `PlannerWeek.series` "All events", which
  fails on `main` too; the token audit passes with the new files in screens-b.
* Phase 28's `db/tests/phase28_tenancy_isolation.sql` (their head 21b188f) passes with 260-264 applied on
  top: its generic checks (no other account's rows readable, writable or referenceable in any owned table,
  `tenant_job` acting for one account sees only that account's rows, account deletion cascades) cover this
  phase's tables too.
* `db/tests/phase15_101_search_path_pin.sql` guard (c): its expected list now names this phase's four
  user-callable definer functions on top of Phase 28's version; the list matches the local chain's catalog
  exactly. The whole unit was not run (it needs prod's `bb_files` rows).
* Settings screen screenshots, dark and light, four states: `/mnt/project-files/sprint-4/phase-30/preview/`.

## Not verified

* No live call to Anthropic with a real key (no key in this session, and none should be).
* The edge function has not run under Deno or been deployed (Deno could not be installed here).
* The Docker image was not built: the sandbox blocks apt and npm inside `docker build`. The runner stage's
  steps (`npm ci`, `tsc`) were run on the host instead.
* Against Phase 31's real `billing_entitlements()`; tested with a stub only.
* Coverage was not measured against the 80 % bar.

## Cut-over (Stack's word, after Phase 28's 240-249)

1. Anthropic Console: make a workspace for the app with a monthly spend limit, and an API key in it. Save the
   key as `SECRETS_DIR/anthropic_app_api_key`.
2. `node scripts/ai-box-keygen.mjs --id ai-v1 --out C:/Users/stack/.bb2dash-secrets/workspace_ai_box_keys`;
   set its two printed lines as the `ai-key` function's secrets (`AI_BOX_KEY_ID`, `AI_BOX_PUBLIC_KEY`).
3. Re-check `ai_model_prices` against the pricing page; a change is a new 26x migration.
4. Apply 260-264 with `apply_migration`, byte-identical.
5. Deploy `ai-key` (verify_jwt on).
6. Rebuild `workspace`, then `workspace-2`, each alone with
   `-f compose.yaml -f docker/workspace/compose.ai-router.yaml`, never during a turn.
7. Check: Stack's own question still answers through the CLI (mode `subscription_cli`); a test account with
   its own key answers through the API and shows one usage row per call.

Rollback: rebuild without the second compose file (router off); the tables can stay.
