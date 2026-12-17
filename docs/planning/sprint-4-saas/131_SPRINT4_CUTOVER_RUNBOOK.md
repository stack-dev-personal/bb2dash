# 131: Sprint 4 cut-over runbook (Phases 27 to 31)

Date 2026-12-10 · Author: Phase 28 thread (Opus 5.5, cloud) · Owner: Stack · Status: **a plan; nothing
in it has run on prod.** Rehearsed on a local `supabase/postgres:17.6.1.054` (section 6).

When: after Fall 2026 grades post, after the code freeze (ends Dec 13), and only on Stack's word, step
by step. Every migration goes through `apply_migration` with its file name, byte-identical to the repo.

## 0. The order at a glance

| Step | PR | What | Gate before the next step |
|---|---|---|---|
| A | #148 Phase 27 | Apply 232 (terms from memberships) and merge (230 and 231 are already on prod). Its own hold: tested against the real Spring 2027 shells first | Stack's OK on the Spring preview; 231 and 232 on prod (247 refuses to run without them) |
| B | #150 Phase 28 | Apply 240 to 248 (bridge still ON: one account, behaves as today); merge; deploy three edge functions; rebuild `sync`, `apply`, `workspace`, `workspace-2` | Section 3 checks green |
| C | #150 Phase 28 | Apply 249 (bridge OFF) | Section 4 checks green |
| D | #152 Phase 30 | Apply 260 to 264; deploy `ai-key`; rebuild the Workspace with the router file | Its brief's checks |
| E | #151 Phase 29 | Apply 250 to 254 (they need 260's `user_secrets`); the `connect` service | Its checks; stored passwords stay flag-gated |
| F | #149 Phase 31 | Apply 270 to 273; deploy `billing`, `billing-webhook`; Stripe test keys | A test checkout with 4242... |

A and B can be days apart. B and C belong in one sitting. D, E and F can each wait.

## 1. Before anything (Stack)

1. No sync, apply run or Workspace turn open (`just doctor`; the Inbox shows no run in progress).
2. A backup you could restore: Dashboard, Database, Backups shows one from today; also a logical dump
   (`pg_dump` with the database password) to a folder outside every repo. Write down the time.
3. Rebase order of the branches: #150 is rebased on `main` after #148 merges, and the three web reads
   Phase 27 added (`queries.terms.ts`, `fetchActiveTermIds` in `queries.ts`, the `TermOnboarding`
   types) switch from `terms` to `v_my_terms` in #150, with the `phase27_230` test (agreed with Phase 27:
   whichever lands second takes the switch; keep the 42703 fallback). `STATUS.md` and `DECISIONS.md`
   conflicts are resolved by keeping both sides' rows.

## 2. Step A: #148

Phase 27's own steps (its brief). Nothing here depends on Phase 28, but Phase 28 depends on it: 231 and
232 must be on prod before step B. 247 redefines `bind_expected_courses` from 232's body (231's binding
of `course_locked` rows and `courses.bb_access`, then 232's `onboard_from_memberships` first) and renames
231's `transform_tick` to `transform_tick_account`; its first block raises if 231 or 232 is missing. 248
makes `onboard_from_memberships` per account (a new term becomes the crawling account's planned
enrollment; the school calendar gains the row, season dates marked estimated, only when it lacks it) and
adds `dates_estimated` to `v_my_terms`. On the rebase, Phase 27's units that read `terms.status`
(`phase27_230`, `phase27_232`) read `v_my_terms` instead. When rebasing #150, `ingest/bb_crawler.js`
conflicts: keep #150's `post` (to `rpc/bb_raw_put`, 244) and #148's `course_locked` branch in `runAll`.

## 3. Step B: Phase 28, first part (240 to 248, bridge on)

1. Apply, in order: 240, 241, 242, 243, 244, 245, 246, 247, 248. Most end in guards that raise when
   something is off. If any file fails, stop there: do not apply the next one, and read the error first.
2. Merge #150. Vercel deploys the web app (its `onConflict` targets name `owner_id`, which 246 needs).
3. Deploy the edge functions from `main`: `search` (verify_jwt on), `workspace-search` (as today),
   `calendar-push` (verify_jwt off, as today).
4. Rebuild from `main`, each alone, by name, never while a sync or a turn is open:
   `docker compose up -d --build sync` (the crawler posts to `bb_raw_put`, 244; without it the next
   crawl is refused), then `apply`, then `workspace`, then `up -d workspace-2`.
5. Regenerate `web/src/lib/supabase/database.types.ts` (Supabase MCP `generate_typescript_types`) in a
   follow-up PR.
6. Checks:
   * `node scripts/db-test.mjs`: every unit that passed before step B still passes (units that assert
     the single-owner shape were updated in #150; `phase28_tenancy_isolation.sql` writes `auth.users`,
     so it runs locally, not on prod).
   * Security advisor: one new expected WARN (`bb_raw_put`, definer, callable by anon and
     authenticated; brief 128 D-5).
   * By hand: Today, Planner, Grades and a course page render; a sync from the Sync button runs to done
     and its rows land; a Workspace question answers with sources; the search overlay finds a passage;
     an upload in the Workspace reaches "ready".

## 4. Step C: 249 (bridge off)

1. Apply 249. From here a row written with no account named fails instead of becoming Stack's, and the
   sign-up trigger admits a second account (an `@syr.edu` address with an invite code).
2. Supabase Auth settings: turn email confirmation on (240's note) before any invite goes out.
3. Checks: `db-test.mjs` as in step B; the same hand checks; then one invited test account signs in
   and sees nothing of Stack's (Today empty, search finds nothing, the Workspace knows nothing).
4. Google push: re-run `node scripts/google-consent.mjs` when you reprovision it (it now writes only
   the operator's settings row). Until then a push that fires fails at Google, as it does today.

## 5. Rollback levers, smallest first

| Problem | Lever | Cost |
|---|---|---|
| After 249, a job fails on a row with no owner | `update public.tenancy_settings set single_tenant_bridge = true where id;` (rows with no owner become Stack's again; new sign-ups are refused again) | None; flip back after the fix |
| An edge function misbehaves | Redeploy the previous version (Dashboard, Edge Functions, the function's deployments) | Minutes |
| A container misbehaves | Rebuild it alone from the previous commit | Minutes |
| Phase 30's router | Rebuild `workspace` without the router compose file (router off) | None |
| Phase 31 | Leave `BILLING_PROVIDER` on `fake`, or do not deploy its functions | None |
| Phase 29 | Stored passwords are allow-listed (Stack and a fake student); empty the allow-list | None |
| A migration in 240 to 248 is wrong after it applied | Restore the backup from section 1. 246 changes primary keys and 248 drops 230's term columns, so there is no clean reverse script | Data since the backup |

## 6. Rehearsal (2026-12-10, local only)

2026-12-17: rebuilt with Phase 27's 231 and 232 (`c09ce44`) between 230 and 240; 240 to 249 apply clean,
the same 61 units pass, `phase27_231_course_access` and `phase27_232_term_from_memberships` (its term
reads pointed at `v_my_terms`) pass at 249 (bridge off). phase28 check 12i: a locked shell in one
account's crawl marks that account's course only; 12j: a new term in B's memberships enrolls B alone and
adds the calendar row with the season's dates and a name from the code.

`supabase/postgres:17.6.1.054`, 001 to 239 plus Phase 27's 230, then 240 to 249 at `fd06404` with the
bridge off, then Phase 30's 260 to 264 (`7c38bf6`), Phase 29's 250 to 254 (`a65690b`) and Phase 31's
270 to 273 (`72e36bc`): every file applies clean in that order. With each branch's tests added, the
full `db/tests` run gives 68 passing units: the 61 that pass at 249 alone, plus `phase29_calendar`,
`phase29_connect`, `phase29_ingest`, `phase30_ai_providers`, `phase30_31_billing`,
`phase31_270_billing` and `phase31_273_course_limit` (one of the 61, `phase25b_204_propose`, passes in its merged form only: #150 and #152 both edit it, in different places, and `git merge-file`
joins them without a conflict; so do 202, 206 and 207). The units that fail assert prod data.

Not rehearsed: anything on prod; Deno edge functions; the Docker images built; pg_net (iCal, Google
push); Stripe; the Microsoft sign-in.
