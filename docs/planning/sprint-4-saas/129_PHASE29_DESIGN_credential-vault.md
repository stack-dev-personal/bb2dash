# 129. Phase 29 design: connections, the Blackboard credential vault, and the 2FA handoff

Date 2026-12-10 · Author: Phase 29 thread (Opus 5.5, cloud) · Product manager: Stack · Status: **DESIGN FOR
REVIEW. Nothing in §3 (credential storage) is built until Stack answers §7.** Migrations: **250 to 259**
(coordinator's split so the five sprint 4 threads do not collide). Depends on Phase 28's `owner_id` column and
policy contract. Number 129 is a placeholder; the PM renumbers it if a sibling brief took it.

## 0. What Stack asked for, and the one correction

Stack, 2026-12-10: "the onboarding should safely ingest their credentials, which should then be encrypted, with
the hashes being saved in such a manner that the scraper can begin the login process. 2fa still relies on user."

A **hash** is one-way: nothing can turn it back into the password, so a scraper cannot type it into Microsoft's
sign-in form. What this needs is **reversible encryption** (the password is locked with a key, and only the
holder of that key can unlock it). The rest of this design is about who holds that key. Hashing is still the
right tool in one place here: the calendar feed's secret link token (§5), which is only ever compared, never
replayed.

## 1. The terms, bottom up

* **NetID**: the Syracuse account name; signing in is `netid@syr.edu` at Microsoft's page.
* **Entra ID** (formerly Azure AD): Microsoft's sign-in service. Syracuse's Blackboard sends the browser there.
* **MFA** (multi-factor authentication): the second proof after the password. SU's ITS page names one method,
  the **Microsoft Authenticator** app ([its.syr.edu/indepthmfa](https://its.syr.edu/indepthmfa/)). Two shapes
  can appear: a **push with number matching** (the sign-in page shows a two-digit number; the student types it
  into the app) and a **code** (the app shows six digits; the student types them into the sign-in page). The
  repo calls it "Duo" in places; Task 0 owes the record of which prompt Blackboard actually gets.
* **KMSI** ("Keep me signed in?"): Microsoft's prompt after MFA. "Yes" leaves a persistent cookie, so later
  Blackboard visits sign in without MFA until Entra's session policy ends it.
* **Session cookie**: what Blackboard and Entra set after a good sign-in. It is what lets the scraper work
  unattended. The password only gets you to the MFA prompt.
* **Sealed box**: libsodium's `crypto_box_seal`: encrypt to a **public key** so that only the holder of the
  matching **private key** can decrypt. The sender needs no secret. (X25519 key exchange plus XSalsa20-Poly1305;
  each message gets a fresh one-time key pair, so this is envelope encryption by construction.)
* **Supabase Vault**: Postgres secrets encrypted with a key Supabase keeps outside the database; "anyone that has
  access to the view has access to decrypted secrets" ([docs](https://supabase.com/docs/guides/database/vault)),
  so the service key or the `postgres` role can read every one.

The consequence that shapes everything below: **a stored password does not make the sync unattended.** Every
fresh sign-in still sends an Authenticator prompt to the student's phone. What the password buys is that the
student only taps or types a number, instead of typing a NetID and password into a window. What makes syncs run
by themselves is the session cookie and how long Entra lets it live.

## 2. Acceptable-use risk (stated once)

SU's IT Resources Acceptable Use Policy lists as unacceptable "Sharing University passwords and credentials
with unauthorized persons" and "Allowing or enabling use by any unauthorized person" (read through a search
summary in sprint 3 research `109_RESEARCH_sprint3_access-routes.md`; the full page was blocked). A student who
types their NetID password into a third-party app run by another student is very plausibly doing exactly that,
and the operator collecting many students' passwords is the part a university security office, or an
interviewer, will look at first. It also concentrates risk: one stolen private key is every user's university
account, including email, financial aid and MySlice, not just Blackboard.

**Recommendation:** build the vault as designed (it is good resume material when done properly), but ship it
behind a server-side flag `stored_bb_credentials_enabled`, on only for Stack's own account and the seeded fake
student. Real second users get the same onboarding with the password step replaced by "sign in in a window"
(they type their own password into Microsoft's page in a browser the worker drives; only the session cookie is
kept), until SU ITS says in writing that the stored-password mode is acceptable. The decision is Stack's (§7 Q1).

## 3. The credential vault

### 3a. Where the plaintext exists (and where it never does)

| Place | Holds the password? |
|---|---|
| The student's browser, while they type it | yes, then sealed in the page before sending |
| Vercel, Supabase, the database, backups, logs | **never**: ciphertext only |
| Stack with the service key or `postgres` | **cannot decrypt**: no private key in Supabase |
| The login worker, during one sign-in | yes, in memory for the seconds it takes to fill the form |
| The worker's private key | on the laptop in `SECRETS_DIR` (`bb_cred_private_key`), never in the repo, never in an image; hosted later in a KMS whose decrypt call the worker makes |

**Recommended scheme: a sealed box in the browser** (§7 Q2). The page fetches the active public key from
`bb_credential_keys`, seals `{"v":1,"owner":"<auth uid>","netid":"...","password":"..."}` with
`crypto_box_seal`, and calls `bb_credential_put(ciphertext, key_version)`. The worker decrypts with the private
key and **refuses** a payload whose `owner` is not the tenant of the job it claimed (so a ciphertext copied into
another tenant's row is useless). Library: `libsodium-wrappers` (ISC licence, the maintained JS build of
libsodium), the same package in the browser and in Node.

Why not Vault or an edge-function key: both put the decryption key inside Supabase's trust boundary, so the
service key (which already lives in three containers and Stack's MCP config) would read every student's
password. With the sealed box a database leak, a leaked service key or a malicious SQL session gets ciphertext
only. The cost: if the app's page itself were compromised it could serve a different public key. Mitigation:
the public key's fingerprint is shown on the Connections page and pinned in the worker, which refuses any
`key_version` it does not hold.

### 3b. Tables and functions (migrations 250 to 253, owner column per Phase 28's contract)

* **250 `bb_credential_keys`**: `version int pk`, `public_key bytea`, `fingerprint text`, `active bool`,
  `created_at`. Readable by `authenticated` (it is public); written only by a migration or the rotation function.
* **Shared with Phase 30:** the ciphertext row lives in Phase 30's `user_secrets` table (migration 260, kind
  `blackboard_password`, scheme `x25519-sealed`), agreed between the threads on 2026-12-10, so the product has one
  secret store. The `bb_credentials` shape below is what this phase needs from that row.
* **250 `bb_credentials`**: `owner_id uuid pk` (one per tenant), `ciphertext bytea`, `key_version`,
  `netid_hint text` (`em*****`), `status` (`active`, `invalid`, `revoked`), `created_at`, `last_used_at`,
  `expires_at`. RLS: no select on `ciphertext` for anyone in the browser; the owner reads a view
  `v_my_bb_connection` (hint, status, dates, fingerprint). Insert and delete only through the functions below.
* **251 `bb_credential_events`**: `owner_id`, `event` (`stored`, `used`, `login_ok`, `bad_password`,
  `mfa_timeout`, `deleted`, `expired`), `at`, `actor` (`user`, `worker`, `sweep`). No secret, no NetID. Owner
  can read their own; this is the "every use is logged" trail.
* **252 functions** (SECURITY DEFINER, owner from `auth.uid()` or from the claimed job, never from input):
  `bb_credential_put(ciphertext, key_version)`, `bb_credential_delete()`, and for the worker's login role
  `connect_runner` (no table grants, functions only, the pattern of `sync_runner` and `workspace_runner`):
  `connect_claim_login(runner)`, `connect_credential_for_job(job_id)` (returns ciphertext only for the job's
  tenant, logs `used`), `connect_login_state(job_id, state, detail)`, `connect_mark_bad_password(job_id)`.
* **253 sweep** (pg_cron, daily): delete credentials past `expires_at` (default: term end plus 14 days, or 120
  days unused, §7 Q5), and `invalid` ones after 7 days.

### 3c. Delete path

"Disconnect Blackboard" on the Connections page calls `bb_credential_delete()`: hard-deletes the row, logs
`deleted`, and queues a `profile_wipe` job; the worker deletes that tenant's browser profile directory (the
cookies). Account deletion (Phase 28) cascades the same way. Key rotation: a new key version goes active, the
worker re-seals every row under the new key in one job, the old private key is destroyed after.

## 4. The sign-in and the 2FA handoff

### 4a. The flow (one tenant per job; the laptop runs it now, a hosted worker later with no code change)

1. The worker claims a `bb_login` job for tenant T and opens **T's own browser profile** (a directory per
   tenant; Stack's `bb-profile` volume is never touched by this worker).
2. Probe `users/me` (the sync's existing check, `sync/src/login.ts`). Alive: done, no credential read.
3. Dead: fetch and decrypt the credential, go to Blackboard, follow the redirect to `login.microsoftonline.com`,
   fill the NetID and password. Tracing, video and screenshots are **off** for these steps.
4. Read the next page and publish its state to `bb_login_sessions` (Realtime, owner-only RLS). The onboarding page
   and the Connections page show it live:
   * **number match** → "Open Microsoft Authenticator and enter **42**" (the worker reads the number from the
     page; the number is useless to anyone but the person holding the phone);
   * **code entry** → a six-digit box in bb2dash; `bb_login_submit_code(job, code)` stores it for at most 120
     seconds, the worker types it and the row is cleared;
   * **wrong password** → `bad_password`, credential marked `invalid`, **no retry** (Entra smart lockout, and
     the student must re-enter it);
   * **anything unrecognised** → `needs_window`, and the job stops.
5. KMSI → "Yes", wait for Blackboard, probe `users/me`. Alive → `connected`, and the first full ingest is queued
   (§6). No answer within 3 minutes → `mfa_timeout`.

**Re-login policy:** at most one automatic sign-in attempt per dead session, and only when the student has the
app open or has opted in to a notification. A worker that retries sends repeated Authenticator prompts to a
student's phone, which is exactly what an MFA-fatigue attack looks like and what SU's security team would see.

### 4b. Hygiene rules the worker's tests enforce

* No secret in any log line, error message, Realtime row or Playwright artifact. A canary test signs in to the
  mock page with the password `CANARY-pw-7f3a` and fails if that string appears in stdout, stderr, the database
  rows the job wrote, or any file the run left behind.
* `DEBUG=pw:api` is refused at start (Playwright prints `fill` values under it).
* The decrypted payload is a `Uint8Array` zeroed after use. Limit, stated honestly: the value passed to
  `page.fill` is a JS string, which cannot be zeroed; it lives until garbage collection.
* Never tested with a real student's credentials. Every test runs against a **mock sign-in site** (local pages that
  copy Entra's step order: email, password, number match or code, KMSI, then a fake `users/me`), plus the seeded
  fake student.

## 5. Calendar: a subscribable .ics feed (Q7 default)

`calendar_feeds` (migration 254): `owner_id`, `token_hash` (SHA-256 of a random 32-byte token: here a hash is
right, because the token is only compared), `created_at`, `revoked_at`. The link
`/api/calendar/<token>.ics` is shown once; "Reset link" revokes and issues a new one. The feed serves that
owner's due dates and planned work for active terms. No Google token to expire. Stack's own Google push
(Phase 11) is unchanged.

## 6. Onboarding wizard and the first ingest

Route `/onboarding`, resumable (state in `profiles.onboarding_state`, Phase 28): **Account** (Phase 28's
invite and `@syr.edu` sign-up) → **Term and courses** (Phase 27's screen) → **Blackboard** (this phase) →
**Calendar** (copy the feed link) → **AI provider** (Phase 30's panel) → **Plan** (Phase 31's) → **Building your
dashboard**: per-course progress of the first full ingest (crawl, transform, file pull, text, embed), read from an
`ingest_runs` table keyed by tenant (migration 255), filled by the same pipeline Phase 27 runs for a newly bound
course. A **Connections** page under the account menu shows Blackboard (status, last sync, Disconnect), calendar
(Reset link) and the AI provider.

## 7. Questions for Stack (one batch; "defaults" takes every default)

| # | Question | Options | Default |
|---|---|---|---|
| Q1 | Who may use stored passwords (§2) | (a) built fully, on only for your account and the fake student until SU ITS OKs it in writing; real users sign in in a window, session kept; (b) on for every user; (c) not built: window sign-in only | **(a)** |
| Q2 | Where the key lives (§3a) | (a) sealed box in the browser, private key only on the worker; (b) Supabase Vault; (c) AES-GCM in an edge function, key in a function secret | **(a)** |
| Q3 | What is kept after sign-in | (a) password and session cookie; (b) session cookie only, the password used once and discarded | **(a)**, as you asked; (b) is the safer fallback if you change your mind |
| Q4 | The 2FA handoff (§4) | (a) relay in the app: show the number to match, or take the 6-digit code; `needs_window` otherwise; (b) a remote browser window only | **(a)** |
| Q5 | Automatic deletion | (a) at term end plus 14 days, or after 120 days unused, whichever is first; (b) only when the user disconnects | **(a)** |

## 8. What is built before the answers

Nothing that stores a credential. Safe to start now: the mock sign-in site and the login driver's state machine
against it (no storage), the `.ics` feed, and the wizard shell behind an unlinked route, all on branch and on a
Supabase branch, never production (and the Nov 30 to Dec 13 code freeze holds regardless).

## Sources

* Syracuse ITS, multifactor authentication: <https://its.syr.edu/indepthmfa/>
* Supabase Vault docs: <https://supabase.com/docs/guides/database/vault>
* libsodium sealed boxes: <https://doc.libsodium.org/public-key_cryptography/sealed_boxes>
* SU AUP quotes: `docs/planning/sprint-3-blackboard-mcp/research/109_RESEARCH_sprint3_access-routes.md` §Policy

## Addendum, 2026-12-10 evening: round 2 (built after Stack's "continue working")

* **On Phase 28's chain.** 250-253 now apply on the real local chain (Phase 28's `up.sh`, 230, 240-249, 260). 253
  reads courses as Phase 28 v3 built them (text ids keyed per account), labelling a course `subject number`.
* **A student's crawl, 254.** `bb_ingest_request()` (student) queues a sync; the `connect` worker claims only
  non-operator syncs, registers the run first, crawls with `ingest/bb_crawler.js` in the student's own profile and
  lets the scheduled transform fold it as that student. Register, context, outcome and close are owned by
  `tenant_job` and act for the request's owner (contract v3 §4b). The crawl never reads the password: a session
  that has lapsed fails the sync as `signin_needed`, and the student signs in again (their phone is needed anyway).
* **First run.** `/signup` by invite where `NEXT_PUBLIC_SIGNUP_ENABLED=1` (240's trigger is the gate); Today sends a
  new non-operator account to `/onboarding`; its last step runs the first sync.
* **Container and keys.** `connect` service (profile `connect`, own network and volume, no port, three file
  secrets). Keys: `scripts/ai-box-keygen.mjs --id bb-v1`, then `scripts/connect-key-sql.mjs` prints the
  `bb_credential_keys` row.
