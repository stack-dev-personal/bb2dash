# 132: Phase 32, the term archive (research, design, build brief)

Date 2026-12-17 · Author: the "Archive past semester classes" thread (Fable 5.2, cloud) · Owner: Stack ·
Status: **design, with five questions for Stack in section 9. Built on a branch against the recommended
answers; nothing is applied to any database and nothing is merged.** Migration block 280 to 289.

## 1. The big picture

A semester ends three times, on three different clocks, and bb2dash today knows only one of them.

| Clock | Who sets it | Fall 2026 | What it means for bb2dash |
|---|---|---|---|
| The student moves on | The student ("Make active" on the next term) | any day from Dec 21 | The old term should leave Today, the Planner and Grades |
| Grades settle | Faculty; the registrar's deadline | due Dec 30 | Scores are still arriving on Blackboard until then, sometimes later |
| Blackboard closes the shell | Syracuse ITS | Jan 31, 2027 | After this a crawl is refused. bb2dash holds the student's only copy |

Phase 27 (migration 230) ties all three to one click: making the next term active marks the old one
`archived`, and an archived term leaves the crawl at once. Spring 2027 shells open on Dec 21 and Fall
grades are due on Dec 30, so a student who moves on when Spring opens stops receiving Fall grades nine
days before they are final. Nothing is lost that was already stored, but the last grades never arrive.

Phase 27 also narrowed only the course rail. After a rollover, Today, the Planner and Grades would still
list last term's work beside this term's, and there is no place that answers "what did I get last term".

This phase separates the three clocks and gives the finished term a home:

1. **Wrapping up.** The term is no longer the student's current term (it is `archived` in 230's sense), it
   leaves the current screens, and the sync keeps reading it until Blackboard closes the shell.
2. **Sealed.** The student (or the end of the wrap-up window) ends the syncing; the student freezes one
   record per course: the grade figure as bb2dash showed it, Blackboard's own total, and what the figure
   left out. The record never changes again unless the student reopens the term.
3. **The Archive screen.** Every past term, its courses, the frozen figures, the official letter grades the
   student enters from MySlice, and a GPA worked out from those letters only.

Nothing is deleted. Course pages, materials, search and the Workspace keep reading an archived term
(Stack's answer to intake 122 Q11).

## 2. Terms used below

- **Term**: a row of `terms`, the school calendar (`FALL26`, its dates, Blackboard's name for it).
- **Enrollment**: a row of `term_enrollments` (migration 248): one account's state for one term,
  `planned`, `active` or `archived`. Before 248 the state sits on `terms` itself.
- **Shell**: Blackboard's course site. **Display course**: what a card shows; a lecture shell and its
  recitation shell are one display course, keyed by the parent shell's id (`v_course_display`).
- **Graded so far**: the one grade figure bb2dash shows (`web/src/lib/graded-so-far.ts`), computed in the
  browser from mirrored Blackboard scores and the syllabus rules. No projection.
- **Official grade**: the letter on the transcript. It lives in MySlice, not in Blackboard, so bb2dash can
  only know it if the student types it in.
- **Wrap-up window**: the days between leaving a term and Blackboard closing its shells.
- **Seal**: freezing a term's records and ending its sync. **Reopen**: undoing a seal for a few days.

## 3. Research

### 3.1 What Syracuse does with a finished course (the facts the design hangs on)

- A Blackboard course has a duration. Fall runs from the last Monday of July to the **last day of
  January**; Spring from the third Monday of December to the last day of June; Summer from the second
  Monday of April to the last day of September. The end is "the last day of the month after the end of
  the term". Outside it a student sees the course card with a lock and "Closed", and cannot open it.
  Source: [Course Availability, SU Blackboard help](https://answers.atlassian.syr.edu/wiki/spaces/blackboard01/pages/154384969).
- A closed course can be reopened for one student for a fixed period when the instructor asks (an
  Incomplete, a grade review).
  Source: [Student Access for Dropped, Withdrawn, or Incomplete Courses](https://answers.atlassian.syr.edu/wiki/spaces/blackboard01/pages/530087961/Student+Access+for+Dropped+Withdrawn+or+Incomplete+Courses).
- 2026 to 2027 dates: Fall finals end Dec 15, Fall grades are due from faculty Dec 30, Spring classes
  start Jan 11. Source: [SU 2026-27 academic calendar](https://static.cdn.syr.edu/static/www/documents/2026-27_Academic_Calendar_02.05.26.pdf).
- Grade points per credit: A 4.000, A- 3.667, B+ 3.333, B 3.000, B- 2.667, C+ 2.333, C 2.000, C- 1.667,
  D 1.000, F 0. Not counted: AU, NA, NG, NR, P, RM, V, WD. An Incomplete counts as an F until it is
  resolved. "GPA is calculated to three decimal places. GPA is not rounded."
  Source: [SU Academic Rules](https://coursecatalog.syracuse.edu/undergraduate/academic-rules/).

Consequences. The hazard Phase 27's 231 guards against (a stored course that locks and then reads as
"every item gone") arrives for every Fall course on Feb 1. 231 already posts a locked course as one
`course_locked` row and folds nothing, so stored data is safe; what this phase adds is that the sync stops
asking once the window is over. And an Incomplete is a real case for reopening a sealed term.

### 3.2 How other products archive a class

| Product | What archive does | What we take |
|---|---|---|
| Google Classroom | Moves the class to "Archived classes", off the main page; materials and work stay; it can be restored; a class must be archived before it can be deleted. [Source](https://support.google.com/edu/classroom/answer/6149813) | A separate place, restore, and delete only after archive |
| Canvas | A concluded course is read-only: students see everything they could, grades included, and can add nothing; it leaves the dashboard and stays under All Courses; an admin can unconclude it. [Source](https://canvas.gse.harvard.edu/resource/canvas-course-conclusion-policy) | Read-only, grades stay visible, reversible |
| Blackboard at SU | The card stays in the list with a lock; the content is unreachable. (3.1) | What not to do: the student loses the record exactly when it becomes history |

### 3.3 How to store "archived" in a database

A status flag on every fact row means every query must remember to filter on it, and one forgotten filter
leaks archived rows into a current screen; a frozen copy in its own table keeps live tables clean
([Brandur Leach, "Soft Deletion Probably Isn't Worth It"](https://brandur.org/soft-deletion)). bb2dash
already has the right shape for the first half: the flag is on the term (one row), not on assignments,
and courses carry `term_id`. So this phase adds no flag to any fact table. It adds one small table of
frozen records, and the current screens narrow by term through one shared hook.

No open-source code fit well enough to adapt: the frozen figure must come from bb2dash's own grade
engine, and the GPA is ten lines against SU's table. The patterns above are what is adapted.

## 4. The design

### 4.1 States (no new status value)

`term_enrollments.status` keeps 230's three values, so nothing that reads it changes. Two columns are
added to the enrollment (per account, migration 280):

| Column | Meaning |
|---|---|
| `sealed_at timestamptz` | null while wrapping up; set when the student seals |
| `wrap_up_until date` | null means the school's rule; set only when the student reopens or extends |

The effective end of the window is `coalesce(wrap_up_until, term_close_date(end_date))`, where
`term_close_date` is SU's rule from 3.1: the last day of the month after the month the term ends in.

| Status | `sealed_at` | Today's date | Shown as | Synced |
|---|---|---|---|---|
| `archived` | null | on or before the window's end | Wrapping up | yes |
| `archived` | null | after the window's end | Ready to seal | no |
| `archived` | set | any | Sealed | no |

Why not a fourth status: 230 and 248 both check `status in (...)`, 248 rebuilds the functions, and the
deployed web app throws on a status it does not know. Two nullable columns are additive and invisible to
all of that.

### 4.2 The workflow

1. **Leave the term.** Either "Make active" on the next term (230's `activate_term`, unchanged) or, when
   there is no next term yet, "End this term" (new `archive_term`). The term reads Wrapping up, moves to
   the Archive screen, and leaves the rail, Today, the Planner and Grades.
2. **Wrap up.** Syncs keep reading it (`sync_crawl_scope()` now includes an archived, unsealed term until
   its window ends). The Archive screen shows each course's live figure, when it was last synced, and the
   date Blackboard closes it.
3. **Enter official grades** from MySlice, any time from step 1 on, sealed or not.
4. **Seal.** One button, asked twice. The browser computes each course's figure with the same engine the
   Grades screen uses and sends it to `seal_term`, which checks the shape and that there is exactly one
   record per course of that term, stores them, and stamps `sealed_at`. The sync stops reading the term.
5. **Reopen** (rare): a sealed term goes back to Wrapping up for 14 days, for an Incomplete or a late
   change. It never goes back to active (230's rule stands).

### 4.3 The frozen record: `term_course_records`

One row per account, term and display course. Key `(owner_id, term_id, course_id)`; references
`term_enrollments (owner_id, term_id)` and `courses (owner_id, id)` by the pair, per the tenancy contract.

| Column | Source | Notes |
|---|---|---|
| `code`, `title` | the course row, at seal | Frozen labels, so a later rename does not rewrite history |
| `credits` | `courses.credits`, or the student | Needed for GPA; Fall 2026's courses have none stored |
| `figure jsonb` | the browser, at seal | The `GradedSoFarResult` as shown: state, percent, letter, points, parts counted and left out, as-of |
| `bb_total jsonb` | `v_course_grade`, at seal | Blackboard's own total row, when the instructor shows one |
| `item_count`, `graded_item_count` | `v_course_grade` | How much of the gradebook was graded |
| `synced_at` | `v_course_grade.gradebook_seen_at` | The last time a sync saw this course's gradebook |
| `engine` | the web build | Which version of the figure's arithmetic froze it |
| `official_grade`, `official_grade_at` | the student | One of SU's symbols; null until entered |
| `sealed_at` | `seal_term` | null on a row that holds only an official grade so far |

Row security: the owner reads, inserts and updates their own rows (`owner_id = (select auth.uid())`),
and **nobody but `tenant_job` can delete one** (no delete grant or policy for `authenticated`). The
functions below are SECURITY INVOKER, like 230's and 248's, so they write as the caller under these
policies. A direct write around the functions is still held to the same rules, because the rules live on
the table: the check constraints (`term_figure_ok`, the grade symbols, credits 0 to 12, sealed means a
figure) and a row trigger that refuses a course that is not a parent course of that term. What a direct
write could do is change one's own figure; decision 1 below is why that is acceptable.

### 4.4 Functions (all SECURITY INVOKER, the caller's row security decides, as in 230 and 248)

| Function | Does | Refuses |
|---|---|---|
| `archive_term(term)` | active to archived, with no successor | a term that is not the caller's active one |
| `seal_term(term, records jsonb)` | stores the records, stamps `sealed_at` | not archived; already sealed; a record for a course outside the term; a course of the term with no record; a malformed figure |
| `reopen_term(term, days default 14)` | clears `sealed_at`, sets `wrap_up_until` to today plus days | not sealed; days outside 1 to 60 |
| `record_official_grade(term, course, grade, credits)` | upserts the letter and credits | a term not archived; a symbol not in SU's list; credits outside 0 to 12 |
| `term_close_date(date)` | SU's close rule | (pure) |
| `sync_crawl_scope()` | 248's body plus archived, unsealed terms inside their window | (the operator's terms, as in 248) |

`v_my_terms` gains `sealed_at`, `wrap_up_until` (the effective date) and `archive_state`
(`wrapping_up`, `ready_to_seal`, `sealed`, or null for a term that is not archived).

### 4.5 The web app

- **`/archive`** ("Archive" in the account menu, "Past terms" on Grades). It reads as a transcript
  (Stack's answer to question 2): one section per archived term, newest first, with its state and the
  Blackboard close date, then a table of course (code, title, a link to the course page), credits,
  official grade and grade points, closed by the term's totals row (credits toward the GPA, GPA, grade
  points) and, once two terms are archived, a "Cumulative through" row and a cumulative GPA above them
  all. To the right of the transcript columns sits what Blackboard showed: graded so far, Blackboard's
  total, last synced. The page's first line says it is unofficial: the grades are typed in from MySlice
  and only the terms archived here are in it.
- **GPA** (`web/src/lib/term-gpa.ts`, pure): grade points times credits over credits, from official grades
  only, SU's table, **truncated** to three decimals as SU does. Under it the screen names what it covers
  ("4 of 5 courses, 13 credits") and what it leaves out and why (no official grade yet, no credits, P or
  WD not counted). No GPA is ever derived from a Blackboard figure.
- **An archived term is hidden everywhere except the Archive** (Stack's answer to question 4). One seam,
  `web/src/lib/current-courses.ts` (`useArchivedShellIds`, `useCurrentCourseDisplay`,
  `useCurrentCourses`): Today, the Planner's week and its course picker, Grades, the materials browser,
  the search panel (its course filter and its results) and the Workspace's course menu, file picker and
  example prompts list current courses only. The Archive links to each old course's own page, which
  still opens and carries a line saying the course is archived, with the way back. While a read is in
  flight, failed, or 280 is not applied, nothing is hidden: a current course is never dropped by a slow
  read.
- **Terms and courses** (Phase 27's screen): an archived term's card reads Wrapping up or Sealed and
  links to the Archive; the active term gets "End this term".
- Before 280 is applied the Archive screen says it needs 280 and offers nothing to press, and the current
  screens narrow by nothing (Phase 27's `notMigrated` pattern).

## 5. Non-obvious decisions, flagged

1. **The frozen figure is computed in the browser and trusted by the database.** The grade engine exists
   only in TypeScript, and a second copy in SQL could disagree with the screen. The database checks shape,
   ownership and completeness, not arithmetic. The only reader of a record is the account that wrote it,
   so there is nobody to deceive but oneself. If records ever feed anything shared (an export a third
   party trusts), this needs revisiting.
2. **Archive does not block writes in the database.** An Inbox answer or an approved Workspace proposal
   about an old row must still apply. The Archive screen simply offers no edit controls beyond the official
   grade. A hard read-only trigger is possible later; it would need every job's write path reviewed first.
3. **The GPA is a new computed number in an app whose rule is "no fabricated numbers".** It is kept honest
   the way the grade figure is: one deterministic rule (SU's), only from letters the student entered,
   with what it leaves out named under it. It is the student's arithmetic on the student's own entries,
   not a prediction. Question 2 lets Stack turn it off.
4. **An Incomplete counts as F** in SU's rule. The screen says so on the row rather than hiding it.
5. **The close date is Syracuse's rule**, written as one function. Another school needs its own rule;
   `profiles.school` (Phase 28) is where that would branch.
6. **Hidden in the web app, not yet in the assistant's retrieval.** Every list and picker hides an
   archived term. The two server-side searches (the `search` edge function's SQL and the Workspace
   assistant's `workspace_search`) still rank an archived term's passages when the scope is "All
   courses": the web search drops those hits after they come back, and the assistant can still quote
   them. Excluding them inside the index means redefining the search functions of frozen blocks (121,
   190 to 199) that Phase 28's 248 wraps, and that needs the real chain with pgvector and the retrieval
   eval, which a cloud session cannot run. It is slotted as 281; see section 7.
7. **The transcript shows only what a sourced rule gives.** Credits, official grade, grade points (points
   per credit times credits, table F) and GPA. It does not show "attempted" or "earned" credits: those
   follow rules (repeats, Incompletes, flagged courses) this phase has not sourced, and the app's rule is
   no fabricated numbers.
8. **Nothing is deleted, and deleting a course row is the one thing that must never be offered.**
   `sessions`, `assignment_progress`, `reading_progress` and a dozen other tables reference `courses`
   with `on delete cascade` (001), so removing a course or a term row would take the class sessions and
   the planner notes with it. Stack's answer to question 3 is that files may go and notes and sessions
   must stay; any later "free the space" step therefore removes file bytes, file text and embeddings
   only, by file, and leaves every course, term, session, note, conversation and memory row alone.
9. **Stacked branch.** This phase's web work extends Phase 27's screen, so the branch is stacked on #148
   and the draft PR is opened against #148's branch. Its migration needs 248 (Phase 28) and guards for it.

## 6. Security and data handling

- Records are per account: `owner_id`, pair foreign keys, owner-only read, writes through INVOKER
  functions. A two-account test proves B cannot read, seal or grade A's term.
- An official grade is education-record data the student typed in themselves. It is stored in the
  student's own rows, deleted with the account (`on delete cascade` from `auth.users`), and never sent to
  a model: no runner function reads `term_course_records`. **Not** added to the Workspace feed.
- The frozen `figure` is bounded (16 KB) and its keys are checked, so the column cannot become a place to
  store arbitrary data.
- Nothing here touches Blackboard credentials, the crawler or a Claude process.

## 7. What this phase does not do (and what is slotted next)

- **No deletion or slimming yet.** A sealed term keeps its files, text and embeddings. Stack's answer to
  question 3 allows a sealed term's course files to be archived or deleted, and requires that notes and
  sessions are kept. A "free this term's space" step (file bytes in Storage, `bb_file_text`,
  `bb_text_embeddings`, raw crawl payloads; never a course, term, session, planner note, Workspace
  conversation or memory row) is slotted as its own migration (282), by an explicit, confirmed action on
  a sealed term, after real size numbers. It would also take the term out of both searches for good.
- **Server-side search (281).** See decision 6. Until then the assistant's "All courses" retrieval can
  still read an archived term's files.
- **The Workspace assistant's planner feed** still lists an archived term's assignments. Its functions are
  in frozen blocks (190 to 199, 202); narrowing the feed is a follow-up with its own migration.
- **Google Calendar**: events already pushed for an archived term stay in the calendar as history. The
  push deletes an event only when a crawl of that course no longer reports the item, and an unsynced
  course has no such crawl.
- **Other accounts' syncs** (Phase 29's connect service) need their own crawl scope; this phase changes
  only the operator's `sync_crawl_scope()`.
- **Auto-seal.** The sync stops by itself at the window's end; the freeze stays a click, because the
  figure is computed in the browser.

## 8. Order of landing, and the test plan

Runbook step **G**, after step C (249): apply 280, deploy the web app, rebuild `sync` (no code change in
the container; `sync_crawl_scope()` is read each pass, so a rebuild is not required). It does not depend
on steps D, E or F. Until then Fall 2026 simply stays active and syncing, which loses nothing.

**If the tenancy cut-over slips past the day Stack wants Spring active**, do not press "Make active"
before 280 is on: 230's version drops Fall from the crawl the same minute. Planned terms are crawled
anyway, so Spring's shells bind and fill while Fall stays active.

**280 guards 248's `sync_crawl_scope()` by its md5.** 280 replaces that function with 248's body plus
one arm, so it first checks that the body it is replacing is the one it copied (or its own, so that it
re-applies). If #150 changes that body before the cut-over, 280 stops with a clear message and its copy
and guard must be brought up to date.

Tests: `db/tests/phase32_280_term_archive.sql` (states, the crawl scope across the window, seal checks,
reopen, official grades, two accounts, grants, direct writes around the functions); web unit tests for
the GPA and grade point arithmetic (SU's table, the truncation, each left-out reason), the row pinning
and the frozen figure (its keys and the grade symbols read from migration 280 itself), the record
builder, the narrowing seam, each list that reads the seam, and the screen's states.

Proof so far: `scripts/archive-localdb/run.sh` applies 280 twice as a non-superuser on plain Postgres 16
over a stub of the schema as 249 leaves it (`db/tests/stubs/phase32_after_249.sql`), then runs the unit.
It has **not** run over the real 001 to 249 chain: a cloud session cannot pull the Supabase Postgres
image. That run is owed before the cut-over, on Phase 28's `scripts/tenancy-localdb`.

## 9. Questions for Stack (recommended default in bold; the build follows the defaults)

**Answered 2026-12-17** (in the project chat, where they were numbered 2 to 6): question 1 "1", read as
(a), two steps with a manual seal; question 2 "It should essentially be a transcript"; question 3
"archived files like class media/content can be archived or deleted. any notes and sessions from a class
should be retained however (for training data)"; question 4 (c); question 5 (a). What each changed is in
4.5 and in decisions 6 to 8.

1. **When does a finished term stop syncing?**
   (a) **Two steps: it leaves the current screens when you move on, keeps syncing until Blackboard closes
   the shell (Jan 31 for Fall), and you seal it when the grades are in.** (b) One step, as Phase 27 does
   now: it stops syncing the moment the next term is made active. (c) Two steps, but seal automatically
   on the grades-due date.
2. **What does the archive record hold?**
   (a) **The frozen "graded so far" figure, Blackboard's own total, the official letter you type in from
   MySlice, and a term and cumulative GPA from those letters.** (b) The same without any GPA. (c) Only
   the frozen Blackboard figures; no official grades at all.
3. **What happens to an archived term's files, text and search index?**
   (a) **Keep everything, readable and searchable (your Q11 answer); size it later.** (b) Keep it but
   leave it out of Workspace search unless you ask for that term. (c) Add a "slim this term" delete now.
4. **Which screens hide an archived term?**
   (a) **Today, the Planner and Grades show current terms only; the Archive, course pages, materials and
   search still reach the old term.** (b) Only the rail hides it, as today. (c) Hide it everywhere except
   the Archive.
5. **When does this land?**
   (a) **After the tenancy cut-over, as runbook step G, built per account from the start.** (b) Before
   tenancy, as a single-account version on 230's columns, reworked at the cut-over.
