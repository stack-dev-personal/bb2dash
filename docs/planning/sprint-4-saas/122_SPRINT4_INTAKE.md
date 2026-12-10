# 122 — Sprint 4 intake: new-semester onboarding, and bb2dash as a multi-user product

Date 2026-12-10 · Author: PM session (Opus 5.5, cloud) · Product manager: Stack · Status: **ANSWERED 2026-12-10** (§8). Phases run in
parallel threads; this file is the shared starting point. Method: the sprint 2 and sprint 3 one
(Stack's goal, then what the repo already fixes, then one question batch with a default each, then
briefs, then workers). Numbering continues the repo-wide sequence (`../README.md`): this file is 122.
Migrations: sprint 2 ended at 223, so sprint 4 takes **230 and up**, one block of ten per phase, recorded
in DECISIONS when each brief freezes.

## 0. Stack's goal (his words, 2026-12-10)

> "Right now it was built to work with one semester specifically, however this semester is coming to an
> end. I have enrolled for classes next sem, these classes are not yet provisioned in blackboard, so I would
> like to begin building the onboarding pipeline for new semesters (as well as onboarding as if we were going
> to give this to other users to use, so that they would setup the scraper and a full ingest pipeline is ran
> to get their unique instance up and running).
>
> We are transitioning this app from being my personal school planner/dashboard to turning it into a SAAS.
> This is still just a project that will be on my resume, so we will not actually handle payments with
> stripe, but we will tab them out as if we were going to. I want to make it so that this app could be
> subscribed to by another syracuse student, and they would be able to connect and link their model provider
> for the ai use cases (or route through a specific api key, as if the ai credit usage is an expense of the
> app) and then setup their credentials for blackboard (and calendar/other connections) so that the scraper
> could automate the ingestion and setup."

Four asks, in the order they can be built:

1. **New-semester onboarding** (Spring 2027), buildable now, before Blackboard has the shells.
2. **Multi-user (tenancy)**: another Syracuse student gets their own instance.
3. **AI provider setup**: bring your own key, or the app's key as an app expense.
4. **Subscription and payment surfaces**, stubbed as if Stripe were there.

Plus the one that touches all four: **connecting Blackboard, calendar and other accounts**, and running a full
first ingest.

## 1. What is single-user or single-term today (from `main` at `2418eaf`)

### 1a. Hard-coded to Fall 2026

| Where | What | Fix in this sprint |
|---|---|---|
| `sync/src/crawl.ts:18` | `TERM_NAME = 'Fall 2026'`: the container sync crawls only memberships whose term name matches | Read the active term(s) from `terms` |
| `ingest/bb_crawler.js:834` | `runAll` window `since = 2026-08-01`, `until = 2027-01-15` | Derived from the term's start and end dates |
| `terms` (001) | One row, `FALL26`; no "active" flag; the out-of-term check in `stage_assignments` (034) reads it | `terms.status` (`planned`, `active`, `archived`) and a Blackboard term name/code per row |
| `courses.bb_course_id not null unique` (001) | A course cannot exist before Blackboard has its shell | Nullable until bound; a pre-provisioned course is bound when the shell appears |
| `courses.id` text PK, `'ECN.304'` | No term in the key: an IST course taken again, or the same code next term, collides | Term-qualified key (see §3 Q4) |
| Web queries (`queries.ts:58`) | "Every course in the active term": already term-aware in places, not everywhere | Audit in the phase brief |

### 1b. Hard-coded to Stack

| Where | What |
|---|---|
| `public.app_owner()` (020) | Every RLS policy is `auth.uid() = app_owner()`, and `app_owner()` is the uid of `emstacho@syr.edu`. No table has a `user_id` / `owner_id` column; ownership is "the one owner". Used again by 138, 171, 191, 203. |
| `bb_raw` anon insert policy (020 keeps it) | Anyone with the publishable key can insert a raw crawl row. With one user that was an accepted risk (DECISIONS 2026-09-03); with several it is a cross-tenant write hole. |
| Blackboard user id `_21025199_1` | In `sync/src/crawl.ts`, `ingest/bb_crawler.js` and fixtures. |
| Workspace runner | `claude -p` on **Stack's Claude subscription OAuth token** (`claude_oauth_token` secret), by design: no API key, never `--bare`, never the Agent SDK (AGENTS.md, Workspace bullet). |
| Calendar push | One Google OAuth client and one refresh token in Vault; the consent screen is in Testing (7-day refresh-token expiry, the "token deaths" in Known issues). |
| Runtime | `sync`, `apply`, `workspace`, `workspace-2`, `workspace-ingest`, `egress` run in Docker on Stack's laptop, each with Stack's secrets from `C:/Users/stack/.bb2dash-secrets/`. |
| Sanctioned write paths | `/inbox-apply`, the announcement reader and the proposals all write "as Stack, under his row security". Every one of those role grants and SECURITY DEFINER functions assumes one owner. |

Count: 34 `create table`s across 177 migrations, almost all owner-scoped through `app_owner()`. Tenancy is the
largest single change in the sprint and every later phase depends on it.

## 2. Risks the PM is raising before anything is designed

These are the things a security reviewer (or a hiring manager reading the repo) would ask first.

**R-1. You cannot store another student's NetID password and log in for them.** Syracuse sign-in is Microsoft
Entra plus a second factor (sprint 3 research, `109_RESEARCH_sprint3_access-routes.md`; the repo says Duo, SU
pages say Microsoft Authenticator). A stored password does not get past the second factor without the student
tapping it, and holding a third party's university password is the classic thing an acceptable-use policy
forbids (SU's policy page could not be fetched from this session; the research's Q10 still owes a quote). So
"set up their credentials for Blackboard so the scraper can automate" cannot mean a stored password. It has to
mean one of: (a) the student's **own logged-in browser** does the crawl (an extension or the bookmarklet the
crawler started as), so bb2dash never holds a Blackboard credential at all; (b) a **hosted login window** (the
Phase 14 noVNC pattern) where the student signs in with their second factor and bb2dash keeps the resulting
**session cookie**, encrypted, until it dies; (c) an SU-registered REST integration with OAuth (route A in
sprint 3), which needs SU's Online Learning Services and is not something a student project gets. The PM
recommends (a) for other users, with Stack's own instance keeping the container as it is (§6 Q2).

**R-2. Other users cannot run on Stack's Claude subscription.** Anthropic's Claude Code terms
(`code.claude.com/docs/en/legal-and-compliance`, read 2026-12-10): subscription OAuth is "designed to support
ordinary use"; developers "may not ... route requests through Free, Pro, Max, or Ultra plan credentials on
behalf of their users"; and a product that runs Claude Code "may not pay for, resell, or intermediate Claude
usage on their end users' behalf. Each end user must authenticate with their own" API key or subscription.
Consequences: (i) the "app-owned key" mode must call the **Claude API (Messages API) with an Anthropic Console
API key**, not the `claude` CLI; (ii) a "bring your own" mode is an **API key** (Anthropic, or another provider),
never a user's claude.ai login collected by bb2dash; (iii) Stack's own instance can keep `claude -p` on his
subscription, because that is his own ordinary use. This means the Workspace runner needs a provider layer, and
the AGENTS.md rule "no API key, never the Agent SDK" becomes "for Stack's tenant only" (a DECISIONS row).

**R-3. Storing other people's API keys and Blackboard sessions.** Encrypt at rest with a key the database
cannot read on its own (Supabase Vault, or envelope encryption in an edge function with the key in a function
secret), decrypt only inside the worker that uses it, never return it to the browser (show the last four
characters), log every use, let the user revoke and delete. A reviewer will look for exactly this.

**R-4. Tenant isolation is a database property, not a UI one.** Every table gets an owner column and an RLS
policy on it; every SECURITY DEFINER function takes and checks the tenant; every container role works one
tenant per job. A cross-tenant test suite (user A cannot read, write or search user B's rows, embeddings or
files) is part of the definition of done, not a follow-up.

**R-5. Course materials are the professors' copyright.** Each student only ever sees files from their own
Blackboard enrolments, never another student's copy of the same course, even where the files are identical.
No sharing of a course corpus across tenants (it would be cheaper; it is also redistribution).

**R-6. The runtime is Stack's laptop.** A real second user needs workers somewhere that is not his machine.
For a resume project the honest options are: run every tenant's jobs on the laptop stack (fine for a demo with
a seeded second account), or move the workers to a hosted runner. The PM's default is the first, designed so the
second is a deployment change, not a rewrite (§6 Q8).

**R-7. Production is Stack's live planner, mid-finals.** Tenancy rewrites every RLS policy. It is built and
proven on a **Supabase branch** (or a second project) seeded from a copy of the schema, and the cut-over waits
until after the Fall 2026 term closes and his grades are in, unless he says otherwise.

## 3. The shape the PM proposes (defaults, each open in §6)

### Phase 27, new-semester onboarding (Stack's instance only; buildable now)

* `terms` gains `status` (`planned` / `active` / `archived`), `bb_term_name` (what Blackboard calls it, e.g.
  "Spring 2027") and the crawl window; one `active` term at a time, or two during the overlap week.
* **Pre-provisioned courses**: Stack enters his Spring 2027 schedule (subject, number, section, title, meeting
  days and times, credits, location) on an onboarding screen, or pastes it from MySlice; rows are created with
  `bb_course_id` null and a `provisioning` state.
* **Binding**: the crawl reads every membership (not one term name); a membership whose term is a `planned` or
  `active` term and whose course code matches a pre-provisioned row binds to it; an unmatched new membership
  raises an Inbox item ("Blackboard now shows IST 445 M002; is that your course?"). Binding is idempotent.
* **Rollover**: Fall 2026 becomes `archived` (read-only views, its grades kept, the Workspace still searches its
  materials when asked), Spring 2027 becomes `active` on the date Stack picks, and the planner, Today, the
  calendar push and the sync follow the active term.
* **The first full ingest** of a newly bound course runs the existing pipeline (crawl, transform, file pull,
  text, embed) and the onboarding screen shows its progress per course.
* `TERM_NAME`, the crawl window and the Blackboard user id leave the code and come from the database.

### Phase 28, tenancy foundation

* `profiles` (one per auth user: NetID-free display name, school, timezone, onboarding state) and an `owner_id`
  column on every owned table, back-filled to Stack's uid; RLS becomes `owner_id = (select auth.uid())`;
  `app_owner()` stays only as the back-fill source and is retired after.
* Course keys term- and owner-qualified (Q4).
* `bb_raw` insert goes behind a function that stamps the owner from the caller's token or job, closing the
  anon-insert hole.
* Every runner role and SECURITY DEFINER function takes the tenant from the job it claimed, never from input.
* The cross-tenant test suite in `db/tests/`.
* Sign-up: invite codes (a waitlist look, no open sign-up), `@syr.edu` email only, email confirmation on.

### Phase 29, connections and the first-run pipeline for a new user

* Onboarding wizard: account, school and term, courses (the Phase 27 screen), Blackboard, calendar, AI
  provider, plan, then "building your dashboard" with live progress of the first ingest.
* Blackboard connection per R-1's choice; status (connected, session expiring, needs sign-in) on a
  Connections page.
* Google Calendar per user through the app's OAuth client (the consent screen leaves Testing or stays at its
  100 test users; Q7).
* An ingest job queue keyed by tenant, with the existing transforms run per tenant.

### Phase 30, AI providers

* A provider layer in the Workspace runner: `subscription-cli` (Stack only, today's path), `anthropic-api`
  (Messages API, the app's key or the user's key), optionally `openai-api` (Q5).
* Keys encrypted per R-3; a "test key" button; per-tenant usage metering (input and output tokens, cost at list
  price) into a `usage_events` table; monthly caps per plan for the app-key mode; a usage page.
* The router (Haiku / Sonnet / Opus) maps to each provider's tiers.

### Phase 31, plans and billing (stubbed)

* `plans`, `subscriptions`, `invoices` tables shaped like Stripe's objects (ids, statuses, periods).
* A pricing page, a checkout page, a billing portal and a webhook handler shaped like Stripe's
  (`checkout.session.completed`, `customer.subscription.updated`, `invoice.paid`), driven by a fake provider
  behind one interface so a real Stripe adapter is a swap (Q6).
* Entitlements read in one place: the plan decides the AI mode allowed, the monthly AI cap and the course count.

## 4. Order and what waits on what

27 first (it is the only one with a date on it: Spring 2027 shells appear around early January). 28 next, on a
Supabase branch. 29, 30 and 31 depend on 28; 30 and 31 can run in parallel with 29. Each phase is one PR, a
preview Stack looks at before anything merges, STATUS and DECISIONS updated in the same PR.

## 5. What the PM can start before the answers

Nothing that commits a design. Safe to start on Stack's go: Phase 27's term and pre-provisioned course schema
(it is the same under every answer below except Q4), and the Phase 27 onboarding screen behind a route nobody
links to.

## 6. The question batch (answer in one message; "defaults" takes every default)

| # | Question | Options | Default |
|---|---|---|---|
| Q1 | Scope of this sprint | (a) all five phases as one sprint; (b) Phase 27 now, the SaaS phases planned but built after the Fall term closes; (c) Phase 27 only | **(b)** |
| Q2 | How another user connects Blackboard (R-1) | (a) a browser extension in their own logged-in tab, no credential held; (b) hosted login window, encrypted session cookie kept; (c) both, (a) first | **(a)** for others, Stack keeps the container |
| Q3 | Where tenancy is built and proven | (a) a Supabase branch of the project; (b) a second Supabase project; (c) prod with additive migrations behind a flag | **(a)** |
| Q4 | Course key | (a) surrogate `uuid` PK, `(owner, term, code)` unique, the old text id kept as a display key; (b) text key with the term in it (`SP27:IST.445`) plus `owner_id` | **(a)** |
| Q5 | AI providers in the first cut | (a) Anthropic API only (app key and BYOK); (b) Anthropic and OpenAI; (c) Anthropic, OpenAI and an OpenRouter-style gateway | **(a)** |
| Q6 | Billing stub depth | (a) fake provider behind a Stripe-shaped interface, no Stripe account; (b) Stripe **test mode** (real Checkout pages, test cards, no money ever moves); (c) UI only | **(b)**: it is free, no real payment can happen in test mode, and it reads better on a resume; (a) if you want zero third-party accounts |
| Q7 | Calendar for other users | (a) Google OAuth per user through the app's client, consent screen stays in Testing (100 users, 7-day tokens); (b) submit the consent screen for verification; (c) export an .ics feed instead of pushing | **(c)** for others first (no token to die), (a) later |
| Q8 | Where other tenants' jobs run | (a) the laptop stack, one tenant per job; (b) a hosted worker (Fly.io, Railway, or a VM); (c) design for (b), run (a) | **(c)** |
| Q9 | Who the second user is for the demo | (a) a seeded fake student with fixture data; (b) a real friend's account; (c) both, (a) first | **(a)** first: no one else's real data until R-3 and R-4 are proven |
| Q10 | Spring 2027 schedule entry | (a) a form; (b) paste from MySlice's "My Class Schedule" and parse; (c) both | **(c)**, paste first |
| Q11 | Fall 2026 after rollover | (a) archived, read-only, still searchable; (b) archived and hidden from search unless asked; (c) deleted | **(a)** |
| Q12 | Rollover date | (a) the day the first Spring shell binds; (b) a date you set (e.g. 2027-01-12); (c) after Fall grades post | **(b)** |
| Q13 | Branding for the SaaS face | (a) keep "bb2dash"; (b) a product name you pick (avoid Blackboard's and Syracuse's marks in it) | **(b)**, name later |

## 7. Stack's steps

1. Answer §6 (or "defaults").
2. Send the Spring 2027 schedule when convenient (a paste of MySlice's schedule table is enough; it stays in the
   database and out of the repo).
3. Nothing else until the Phase 27 brief is on the branch.

## 8. Stack's answers (2026-12-10)

"go with recommended defaults", with these changes:

* **Q2 (Blackboard for other users): stored credentials.** "the onboarding should safely ingest their credentials,
  which should then be encrypted ... so that the scraper can begin the login process. 2fa still relies on user." The PM's
  note on the record: a hash is one-way and cannot be typed into a login form, so this is reversible encryption
  (envelope encryption, the data key wrapped by a key the database cannot read alone), decrypted only inside the login
  worker. R-1's acceptable-use risk stands and is Stack's to accept. Phase 29 designs it.
* **R-2: app-paid AI goes through an API key** ("noted, route thru api key"). Phase 30.
* **R-7: tenancy on a Supabase branch, cut over after the Fall term** ("this is fine if no problems"). Phase 28.
* **Execution**: the phases run as parallel threads ("spawn multiple threads in parallel"). Phase numbers as the
  threads use them: 27 new-semester onboarding (this file's "Phase 27"), 28 tenancy, 29 new-user onboarding and the
  credential vault, 30 AI providers, 31 billing in Stripe test mode. Migration blocks 230, 240, 250, 260, 270.
