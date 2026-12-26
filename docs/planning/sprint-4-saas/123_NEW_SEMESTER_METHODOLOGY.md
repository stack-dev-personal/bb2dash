# 123: New-semester methodology

Sprint 4, Phase 27. How bb2dash takes on a new term, from registration to the rollover. Written 2026-12-17
from Stack's Spring 2027 onboarding, the first one run through this pipeline. Migrations 230 and 231.

## The big picture

A term goes through up to four states on the school's side. bb2dash follows them; it never assumes it
will see every one.

| # | School side | What Blackboard shows the student | Required? |
|---|---|---|---|
| 0 | Registered in MySlice | Nothing: no shell yet | Yes, but bb2dash may start later |
| 1 | Shell provisioned, **locked** | The course card in the course list; opening it is refused | **No.** Seen when a user sets up before the term opens |
| 2 | Shell **open** | The course with its content, gradebook, announcements | Yes |
| 3 | Term over | The course stays readable, later may lock again or close | Yes, eventually |

**Locked is a possible first state, not a required one** (Stack, 2026-12-17). A user who provisions a
semester after the courses have opened goes from state 0 straight to state 2, and the pipeline must give
the same result either way.

## Terms used below

- **Term**: a row of `terms` (code like `SPRING27`, Blackboard name like `Spring 2027`). Status `planned`,
  `active` (one at most) or `archived`.
- **Expected course**: a `courses` row entered before Blackboard has its shell (`provisioning = 'expected'`),
  keyed by the shell code it will carry: `SUBJ.NUM.SECTION.TERMCODE`, for example `IST.342.M001.SPRING27`.
- **Shell**: Blackboard's course, named `SUBJ.NUM.SECTION.TERMCODE.Title`, with an internal id `_NNNNNN_1`.
- **Bind**: the first time a crawl lists a shell whose code matches an expected course, the course takes
  the shell's id (`provisioning = 'bound'`). Done by `bind_expected_courses`, before `stage_courses`.
- **Access** (`courses.bb_access`, 231): what the last crawl found, `open` or `locked`; null until a crawl
  has reached the course.

## The steps

### Step 1. Nothing to enter: the term finds itself (migration 232)

Every sync stores Blackboard's course list (the memberships row). From it, the fold (`onboard_from_memberships`,
run first in the stage `bind_courses`):

- creates each term **newer than every term bb2dash knows** as `planned`, named as Blackboard names it
  ("Spring 2027", code SPRING27). Older terms (last spring, the years before) are never created. Its dates
  are the season's usual Syracuse dates, marked **estimated** (`terms.dates_estimated`); they only widen
  the calendar read, and changing them clears the mark;
- creates each of that term's courses from its shell name (subject, number, section, title) and binds it
  to the shell at once (`source = 'blackboard'`). Student memberships only; organizations and names that
  carry no shell code are ignored.

The sync after that crawls the new term (`sync_crawl_scope()` names every planned term).

What Blackboard's list cannot give: the exact term dates, credits, meeting times and rooms, and lecture
versus lab (every shell, both halves of a pair included, becomes its own course).

**Optional: entering a term by hand.** On **Terms and courses** a person can still enter a term Blackboard
does not list yet, with its courses (pasted from MySlice or typed). Each reads **Waiting for Blackboard**
and binds when its shell appears; what the person typed (title, kind, credits) is kept.

### Step 2. Shells appear (state 1, when it happens)

The next sync lists the new shells in its memberships row. For each in-scope shell the crawler first asks
two cheap questions: the course itself and the first item of its content. If Blackboard refuses either
(401 or 403), or the course's own flags say unavailable and its content is empty, the course is **locked**:

- the crawler posts one small `course_locked` row for it and crawls nothing else of it;
- `bind_expected_courses` binds it to its expected course all the same, and records `bb_access = 'locked'`;
- the screen reads **Locked on Blackboard**; the course rail still shows the active (old) term;
- no "matches no course" question is raised for a locked shell nobody entered: it asks once it opens.

Why a locked course is not crawled: its content and gradebook reads come back refused and empty. An empty
crawl of a course with nothing stored is harmless, but the same empty crawl of a course that **locks
later** (a past term's shell) would read as every item gone, and the calendar push deletes events for
items a crawl no longer reports. A `course_locked` row is read by no stage except the bind, so nothing a
locked course "lacks" is ever folded.

A sync whose every in-scope course is locked still folds (231 widened `transform_tick`, which before
waited for at least one full course row).

### Step 3. Shells open (state 2)

The first sync that finds a course open crawls it in full, as any course. `bb_access` turns `open` and the
screen reads **On Blackboard**. If the course skipped state 1, this is also the run that binds it.

### Step 4. Roll over

When the new term starts, **Make active** on its card (asked twice). The old term is archived: it leaves
the course rail, and stays readable and searchable. It is still crawled until Blackboard closes it (233, step 5). An archived term cannot be made
active again from the screen.

### Step 5. After the term (state 3)

The archived term is crawled until its close date, the last day of the month after the one it ends in (Fall:
January 31), so late grades still arrive; after that it is not (migration 233). A planned or active term whose course locks again (the school
closing it) is caught by step 2's rule: it reads **Locked on Blackboard** and its stored content stays
as it was.

## Spring 2027, as observed

- The eight SPRING27 shells reached Stack's memberships between 2026-12-14 11:06Z and 2026-12-15 06:01Z,
  visible and locked (Stack, 2026-12-17): PSC 332 M001, IST 342 M001, IST 402 M001, IST 425 M001,
  EAR 111 M001 and M008, EAR 105 M020 and M023. The two EAR pairs are two sections of one course each
  (likely lecture with a lab or recitation); each section is entered as its own course, with its own kind.
- Fall 2026 is still `active` (its end date, 2026-12-15, has passed); the rollover is Stack's step 4.
- No SPRING27 term had been entered when the shells appeared. Stack (2026-12-17): "I shouldn't need to enter
  anything", which 232 answers. Replayed on a local copy of the schema (Postgres container, migrations 001 to
  232) with his real course list: SPRING27 and its eight courses were created and bound, then read locked
  on an all-locked crawl, then one read open.
- Not known yet: which flags Blackboard's memberships list sets on a locked shell. Since 231 the crawler
  keeps them raw (`available`, `availability` on each memberships entry); the first sync after the `sync`
  rebuild records them, and this document should then name them.

## What to check after each step

| After | Check |
|---|---|
| Step 1 | The new term's card reads "estimated: found on Blackboard" with every course listed; `select sync_crawl_scope()` names the term; stage `bind_courses` counts `terms_created` and `courses_created` |
| Step 2 | Each course reads Locked on Blackboard (or On Blackboard if it already opened); the sync's log line names the locked courses; `sync_stage_runs` stage `bind_courses` counts `bound` and `locked` |
| Step 3 | Each course reads On Blackboard; its content and gradebook appear |
| Step 4 | The rail shows only the new term; the old term reads archived |

## Multi-user note

Phase 28 (tenancy, migration 248) moves a term's status to a per-account table (`term_enrollments`) and
`sync_crawl_scope()` to the operator's terms. Access (`bb_access`) and binding stay on `courses`, keyed per
owner there. The states and steps above do not change.

## Known gaps

- A course dropped before the term starts stays in the term (Blackboard stops listing it; nothing removes it yet).
- A merged shell (`...MERGED.SPRING27...`) and its section shells each become a course when both are listed.
- Rollover stays one press: archiving Fall stops its crawl while its last grades may still be posting.
