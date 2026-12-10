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
* **D-9. Model tiers follow the plan for the app's key only.** On `app_key` the router's chosen tier (Haiku,
  Sonnet, Opus) is clamped to the highest tier the plan allows at or below it, and a plan that lists no tier
  is refused. On `byok` the owner pays, so every tier is open whatever the plan lists (Phase 31's Free plan
  lists none and Student lists two; before this, a Student with their own key was held to two tiers while a
  Free user was not held at all). The settings page names the plan's tiers only beside included AI.
* **D-11. The API's address is pinned in code.** `sdkStreamer` and the `ai-key` function name
  `https://api.anthropic.com`, so no environment value or function secret can send a user's key elsewhere
  (`ANTHROPIC_BASE_URL` was already refused at the runner's start). Only a test passes another base URL.
* **D-10. One owner per call, read from the claimed row, and row security on top.** No runner function takes
  an owner argument (tenancy contract v1, section 4). The three runner functions are owned by Phase 28's
  `tenant_job` (no BYPASSRLS) and act for the request's or conversation's owner first (contract v3, 4b), so
  row security scopes every read and write as well as the functions' own filters; they refuse when the
  claim's owner is not the acting owner. The tables give `tenant_job` only what the functions need (a key's
  status and use stamps, never an insert or delete of a key), narrower than the contract's example grant.
  User-called functions stay postgres-owned and use `auth.uid()`.

## Verified

All on Phase 28's local chain (`scripts/tenancy-localdb/up.sh` from PR #150, head 3426ba5: 001-249 with the
bridge off, plus Phase 27's 230), with 260-264 as `EXTRA`.

* **Database.** `db/tests/phase30_ai_providers.sql` passes: secrets (no ciphertext readable by any API role,
  one live key per kind, revoke drops the ciphertext), modes (plan and allow-list gates), route (owner from
  the claimed request, byok hands over the sealed key with every tier and logs the use, refusals), usage
  (list price, the cap, another user's month refused), and the settings view. Mutations caught: a grant of
  the ciphertext column to `authenticated` (1g); dropping the `tenant_job` policy on `user_secrets` (3a, so
  the runner functions really run under row security).
* **Against Phase 31's real billing.** `db/tests/phase30_31_billing.sql` passes with Phase 31's 270-273 (PR
  #149, head 72e36bc) on top: Free is byok only and every tier with an own key; Student defaults to app_key
  with its US$ 3.00 cap and Haiku and Sonnet, refuses with `usage_limit` once US$ 3.00 is spent at list price,
  and drops to Free (refused) when the subscription is canceled; the comped Owner gets `subscription_cli`.
  It fails on the previous 263 (the tier bug in D-9).
* **Every other unit.** The full `db/tests` run (Phase 28's `test.sh`) with 260-264 matches the run
  without them unit for unit (units that need prod data fail in both), plus Phase 30's PASS. Three runner
  units (202, 204, 206's proof) and pack 25's `runner-grants` proof pinned the runner at fourteen definer
  functions; they now read seventeen once 263 is applied, and the PGlite test of the proof covers both.
  `phase28_tenancy_isolation.sql` passes with 260-264 (its generic checks cover this phase's tables).
* **The runner's database calls.** `workspace/test/phase30-localdb.test.ts` (skipped unless
  `BB2DASH_LOCALDB_URL` is set) runs `createAiRpc` and `createAiRouter` as `workspace_runner` with the real
  function signatures: byok opens a real sealed box and records 7,000 micro-dollars for 1,000 + 500 Sonnet
  tokens; the operator's CLI cost is recorded; app_key clamps tiers and refuses once spent; a 401 marks the
  key invalid and the next request is refused; a request another runner holds gets no route; the key is in
  no log line. One transaction, rolled back.
* **The API path through the real SDK.** `workspace/test/phase30-mock-api.test.ts`: `@anthropic-ai/sdk`
  1.19.0 over HTTP to a local server speaking the Messages event stream: text deltas, usage summed by the
  SDK, the tool loop with tool results sent back, 401 and 403 (key refused), 429 (`usage_limit`), an error
  event mid-stream, Haiku planning turns with thinking off. The tool host runs over a real MCP stdio child
  (allow-list, text results, an error result, an image part left out). Found: SDK 1.x sends an API key as
  `Authorization: Bearer`, not `x-api-key`.
* **Workspace runner overall.** Typecheck clean (src and tests); vitest 1,144 of 1,144; coverage 93 % of
  lines (bar 80 %): `ai-route.ts` 94 %, `anthropic-api.ts` 90 %, `mcp-tools.ts` 93 %, `sealed.ts` 93 %.
* **The `ai-key` function under Deno** (2.9.9, installed from npm): `deno check` clean; the 5 handler tests
  pass under `deno test` (with `npm:libsodium-wrappers@0.8.4`, as `index.ts` imports it) and under `node
  --test`. `index.ts` booted under `deno run` against a stand-in for Supabase's auth and PostgREST: OPTIONS,
  405, bad JSON 400, no JWT and an unknown JWT 401, and a fake key refused by Anthropic 422 with nothing
  stored.
* **Keygen** 4 of 4. **Web**: typecheck clean; vitest passes except `PlannerWeek.series` "All events",
  which fails on `main` too; the token audit passes.
* `db/tests/phase15_101_search_path_pin.sql` guard (c) names this phase's four user-callable definer
  functions; the list matches the local catalog. The whole unit needs prod's `bb_files` rows.
* Settings screen, dark and light, four states (student, own key on Free, rejected key, operator):
  `/mnt/project-files/sprint-4/phase-30/preview/`, refreshed after the D-9 label change.

## Not verified

* No call with a real key, to Anthropic or through the deployed function (no key in this session, and none
  should be). A fake key did reach Anthropic once from the local boot and was refused, as expected.
* The `ai-key` function was not deployed, and the store path (valid or unverified key) ran only in the
  handler tests, not through the booted function (that needs a working key).
* The Docker image was not built: apt and npm are blocked inside `docker build` here, and on the retry Docker
  Hub refused the base image (429). The runner stage's steps (`npm ci`, `tsc`) were run on the host.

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
