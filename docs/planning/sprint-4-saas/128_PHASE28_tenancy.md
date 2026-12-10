# 128: Phase 28, tenancy foundation (first half: 240-245)

Date 2026-12-10 · Author: Phase 28 thread (Opus 5.5, cloud) · Product manager: Stack · Status: **built
and proven on a local database; NOT applied to prod; cut-over after Fall 2026 grades post** (Stack,
2026-12-10, intake 122 §2 R-7 and §6 Q3). Migration block 240-249 (coordinator's split: 230s Phase 27,
250s Phase 29, 260s Phase 30, 270s Phase 31).

## 1. What this half does

The database decides who sees what, per account, instead of "the one owner".

| # | Migration | What |
|---|---|---|
| 240 | `240_tenancy_profiles.sql` | `profiles` (one per account, `is_operator` for Stack); `invite_codes` and an `auth.users` trigger that admits only `@syr.edu` with a valid invite; `tenancy_settings.single_tenant_bridge`; `private.acting_owner()` and `private.act_for(uuid)` |
| 241 | `241_owner_columns.sql` | `owner_id uuid not null default private.acting_owner() references auth.users on delete cascade` on 52 tables, back-filled to Stack without a table rewrite; an index each; a guard that fails if any public table is neither owned nor on the reviewed exception list |
| 242 | `242_owner_foreign_keys.sql` | All 71 foreign keys between owned tables become `(owner_id, key)`, on `unique (owner_id, key)` targets on 20 parents; `on delete set null (col)` keeps owner_id |
| 243 | `243_owner_policies.sql` | 84 policies rewritten from `auth.uid() = app_owner()` to `owner_id = (select auth.uid())`, every other condition kept; `inbox_apply_runner`'s `using (true)` policies scoped to `acting_owner()`; `terms` shared read, operator write; runner health readable by any account |
| 244 | `244_raw_put_and_storage.sql` | `bb_raw_put(run, kind, shell, payload)`: a crawl lands only under a run id open on a claimed sync request, owned by that request's owner; anon insert policies on `bb_raw` and `bb_files` dropped; Storage policies per owner for `bb-files` and `workspace-uploads` |
| 245 | `245_trigger_owners.sql` | The two trigger functions that write rows (`sync_request_open_run`, `inbox_apply_log_write`) take the owner from the firing row; an Inbox answer can only vouch for a write to its own account's row |

Code: `ingest/bb_crawler.js` posts to `/rest/v1/rpc/bb_raw_put` and accepts an optional `accessToken`.
Tests: `db/tests/phase28_tenancy_isolation.sql` (new) and 13 existing units updated where they asserted
the single-owner shape (each edit is marked `Phase 28`). Tooling: `scripts/tenancy-localdb/`.

## 2. Design decisions (flagged for review)

**D-1. The single-tenant bridge.** About 90 SECURITY DEFINER functions (transforms under pg_cron, the
sync, apply, workspace and ingest runners) insert rows with no user in the session. Rewriting every one to
name its tenant is the second half. Until then `owner_id`'s default is `private.acting_owner()`:
`auth.uid()`, else the job's `bb2dash.acting_owner` setting, else `app_owner()` **only while
`tenancy_settings.single_tenant_bridge` is true**. The same flag makes the `auth.users` trigger refuse
every new account. So "a row with no owner named belongs to Stack" is true by construction: there is no
one else. Turning the bridge off (249) is the gate for a second real account, and from then on an
ownerless write fails on `not null` instead of landing as anyone. The test suite turns it off inside its
transaction, and its first finding was exactly such a write (245).

**D-2. Policies never call a helper.** `owner_id = (select auth.uid())`, the initplan form. The bridge
setting can only ever affect column defaults, never what a signed-in user sees: a user's session always
has `auth.uid()`, and `with check` rejects any other owner.

**D-3. Composite foreign keys.** A foreign key check runs without row security, so a plain `course_id
references courses(id)` would let A attach rows to B's course and probe B's ids. `(owner_id, key)` makes
the database refuse it, with the same error as a missing id (test check 6b). Cost: every child carries
`owner_id` (it already must, for its own policy).

**D-4. Global keys are not changed in this half.** Primary keys and unique indexes (`courses.id` text,
`assignments.id` `'ECN.304/exam-1'`, `(course_id, bb_item_id)` and the like) are named in `ON CONFLICT`
targets inside the transforms. Changing them without changing those functions breaks every sync. They
change together in the second half with the course uuid key (Q4 default). With the bridge on there is
one account, so they cannot collide.

**D-5. bb_raw: the run id is the capability.** Today any holder of the publishable key may insert a raw
row. Now only `bb_raw_put` may, and only under a run id that is open on a claimed sync request (135
already registers the run before the crawl). The container crawler keeps the publishable key; a browser
crawler signed in as the student can write only into its own run.

**D-6. Storage naming.** New accounts' objects live under their uid (`<uid>/...` in `bb-files`,
`u/<uid>/<sha256>` in `workspace-uploads`). Stack's existing objects keep their names and are his through
the catalog row that names them (`bb_files.storage_path`, `workspace_documents.storage_key`), which is
under row security. The anonymous `bb-files` insert the container sync uses stays for Stack's legacy
names only and can never write into any account's uuid prefix.

**D-7. Terms are a shared catalog.** The school calendar (FALL26, SPRING27, dates, Blackboard term name)
is the same for every Syracuse student: readable by all, written by the operator. Per-account term state
(Phase 27's `status`, `activated_at`, `archived_at`) moves to an owned table in the second half; Phase 27
agreed (2026-12-10).

**D-8. Runner health is visible to every account**, not to a uid with no account (keeps 143's and 202's
"a stranger reads nothing"). It holds runner names and poll times only.

**D-9. `on delete cascade` from `auth.users`.** Deleting an account deletes everything it owns (test check
11). That is the "delete my data" path a reviewer will ask for. It also means deleting Stack's auth row
deletes his planner: never do that on prod.

## 3. What is deliberately left for the second half (246-249)

1. **Course uuid key** (Q4 default): `courses.id uuid`, `courses.code` keeps `'ECN.304'`, `unique (owner_id,
   term_id, code)`; every `course_id` column to uuid; every function that builds or compares course ids.
2. **Tenant-scoped natural keys**: `courses.bb_course_id`, `bb_files (bb_course_id, source_url)`,
   `calendar_events.event_id`, `agent_requests` one-open-per-kind, `attention_items` dedupe,
   `workspace_documents` upload sha256, `assignments.id`, `effort_base.type`, `workspace_routines.id`,
   the singletons `app_settings` and `workspace_profile`, with every `ON CONFLICT` that names them.
3. **Every job names its owner**: each runner entry point (`sync_*`, `workspace_claim_v3`, `inbox_apply_*`,
   `workspace_ingest_*`, `transform_tick`/`run_transform`, the announcement reader) reads `owner_id` from
   the job row it claimed and calls `private.act_for`; every read inside filters by it.
4. **The operator-only definer functions** (`calendar_push_now`, `inbox_accept_question`,
   `workspace_ask_with`, `workspace_document_delete`, `workspace_upload_register`, `workspace_upload_retry`)
   still refuse anyone but `app_owner()` (fail-closed; test check 8). They get per-owner bodies.
5. **Per-owner term state** and Phase 27's five term functions plus `sync_crawl_scope(owner)`.
6. **The container sync uploads as its tenant** (signed upload or owner-prefixed key), then the legacy
   anonymous Storage insert goes.
7. **249: bridge off**, `app_owner()` left only as a seeding helper.

## 4. Verification (what was run, and what was not)

Environment: `supabase/postgres:17.6.1.054` in Docker, every migration 001-245 replayed in order with the
repo's seed files (`scripts/tenancy-localdb/up.sh`; prod-data guards in DO blocks downgraded to notices,
function bodies untouched), plus Phase 27's `230_term_lifecycle.sql` from its branch in the first runs.

* `phase28_tenancy_isolation.sql` passes: 11 checks over two invited accounts and a third with no rows
  (sign-up gate; every owned table and every view read as another account; cross-owner insert, move,
  update, delete; cross-owner child rows; anon and `bb_raw_put`; operator-only functions; Storage;
  catalog guards; account deletion).
* It fails, with the right check named, when a leak is planted: an open `courses` policy (2), a plain
  foreign key (6), an anon insert policy on `bb_raw` (10), an open Storage select (9), an open
  `workspace_conversations` select (2).
* All 115 `db/tests` units, main (to 223) against this branch, same database, same harness: 58 pass on
  main, 66 here; no unit that passes on main fails here (with prod's `auth.uid()`, which reads the sub
  from `request.jwt.claims` as well; the image's older one is replaced by `up.sh`). The ~50 that fail on both assert prod's data
  (e.g. "bb_files is empty").
* `web/test/crawler.*` (121 tests) pass with the crawler change.
* Phase 31's 270-272 (branch `claude/project-thread-botkv2`) applied on top: `phase28_tenancy_isolation`
  still passes, and Phase 31's own unit runs to its end.

Not verified: anything on prod or a Supabase branch (the session's prod access was refused, and a branch
is billed); `bb_raw_put` through PostgREST itself (the RPC was exercised in SQL only); the container sync,
the apply worker and the Workspace runners running against these migrations; the web app's generated
types (`database.types.ts` gains `owner_id`, optional on insert).

## 5. Cut-over (when Stack says so, after Fall grades post)

1. No sync, apply run or Workspace turn open. Take a backup first and note its time.
2. Apply 240 to 245 in order through `apply_migration`, byte-identical to the repo.
3. Merge the PR in the same window: the crawler change must reach the `sync` image with 244 (rebuild
   `sync` alone, by name), or the next crawl's posts are refused.
4. Run `db/tests` as usual; `phase28_tenancy_isolation.sql` needs a role that may write `auth.users`, so it
   runs on a branch or locally, not as `db_test_runner` on prod.
5. Check the security advisor: one new expected WARN (`bb_raw_put` is SECURITY DEFINER and executable by
   anon and authenticated, D-5).
