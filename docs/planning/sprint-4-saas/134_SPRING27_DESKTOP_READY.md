# 134: Desktop app ready for Spring 2027

Written 2026-12-26 (UTC). Goal, from Stack: the desktop app ready for the new semester by the end of 2027-01-01
Eastern. Status: a plan plus one small test fix. Of the order below, nothing has run.

## What the goal needs

The desktop app is a window around the deployed web app, and the installed build already matches `desktop/` on
`main` (tree `c23e3c9e`). So no desktop build is needed. What is missing is the web release, one migration and
the sync container.

| Needed | Not needed for this goal |
|---|---|
| #148 (Phase 27): Terms and courses, the crawler that reads its terms from the database | #150 tenancy, #151, #152, #149 |
| Migration 233, already on prod | #153 and migration 280 |
| The fix on `feat/spring27-desktop-ready`, stacked on #148 | #154, and `feat/semester-planner-local` (its 281 needs #150) |
| Migration 232 (230 and 231 are already on prod) | A desktop build |

## Findings, checked 2026-12-26

* Prod's migration list has 230, 231 and 233. 232 is not applied.
* **The running `sync` container still holds the crawler from `main`, fixed to "Fall 2026".** Its image was built on
  2026-12-17, but not from #148's code. Spring cannot sync until it is rebuilt after the merge.
* A planned term is crawled beside the active one (`sync_crawl_scope()`, 230). Spring can sync while Fall stays
  active, so neither tenancy nor 280 blocks loading Spring.
* `activate_term` archives the old term, and an archived term cannot be made active again. **Since migration 233 (on
  prod 2026-12-26 04:12Z) an archived term keeps syncing until Blackboard closes it, January 31 for Fall 2026.** So
  Spring can be made active on any day, and 280 is not needed for that.

## Order

1. Merge the fix into #148, then #148 into `main`. Vercel deploys the web app.
2. Optional, Stack: on **Terms and courses**, paste the Spring schedule from MySlice. Doing this before step 3 keeps
   his titles, kinds, credits and meeting times: the shells then bind to his courses. After step 3 a course is
   already bound, and entering it again changes nothing.
3. Apply 232 to prod, byte-identical, after a dry run in a transaction that is rolled back.
4. Update the `main` checkout and rebuild `sync` alone, by name, with no sync open.
5. Run one sync to create and bind Spring, then a second to crawl it. Check the list in document 123.
6. Stack opens the desktop app and looks at Terms and courses, Today, Planner and one Spring course.
7. Rollover, as below.

## Rollover

Stack presses **Make active** on Spring once step 5 has loaded it. Late Fall grades still arrive until January 31. If
the tenancy cut-over runs before then, 248 to 280 go on in one sitting, because 248 removes 233's rule and 280
restores it.

## Undo

* Web: redeploy the previous production deployment.
* `sync`: rebuild it alone from the previous commit.
* 232: additive (a column, a trigger, two functions, one function body replaced). 231 holds the earlier body of
  `bind_expected_courses`; restoring it needs a new reviewed migration.
* Make active: no undo from the screen.
