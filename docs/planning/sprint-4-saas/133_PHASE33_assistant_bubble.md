# 133. Phase 33: the assistant bubble

Date: 2026-12-17. Branch `claude/project-thread-7jb1ra`. State: built, tested locally, **not merged, not deployed**.
Web only: no migration, no edge function, no container change.

## 1. What Stack asked for

> "an ai agent assistant that will utilize my api credits. This agent should be a small bubble in the bottom left of
> the screen that expands into a popout (like a chat with support on a lot of websites). Their should be a text input
> section, above which has recommendations on tasks the agent can help with (like telling you whats coming up, helping
> pull up all of the materials for an assignment thats coming up or spawning the thread in workshop). This agent will
> function by utilizing an anthropic api key and mix of models based on the task at hand."

## 2. What was built

A launcher in the bottom-left corner of every signed-in page. A press opens a chat panel:

| Part | What it does |
|---|---|
| Header | "Assistant", New chat, Open in Workspace, Close |
| Thread | The same answer rendering as the Workspace page: formatted text, numbered source chips, proposal cards, the runner's status line |
| Suggested tasks | Up to three chips above the box, built from the planner's next 14 days (section 4) |
| Composer | A text box. Enter sends, Shift+Enter is a new line. The button is Ask, or Stop while an answer is running |
| Sources view | A press on "N sources" swaps the thread for the list of course files behind the answer, each with Open |

On a phone (under 720 px) the panel is a full-window sheet under the nav. The bubble is not drawn on `/workspace`:
that page is the same assistant at full size.

## 3. The one design decision that shapes everything else

**The bubble is a second front end of the Workspace assistant, not a second assistant.**

The terms, bottom up:

* **Conversation**: a row of `workspace_conversations`. The Workspace page lists these in its rail.
* **Request**: one question, filed by the browser through the RPC `workspace_ask_with` under Stack's row security.
* **Runner**: the `workspace` container. It claims a request, gathers context from the database, calls the model,
  streams the answer over Supabase Realtime and stores it.
* **Router**: the runner's heuristic (`workspace/src/router.ts`) that picks Haiku, Sonnet or Opus per question.
* **Provider**: how the runner reaches the model. Today: the pinned CLI on Stack's subscription. With Phase 30
  (PR #152): also the Messages API with an API key, per account.

The bubble files a request into a conversation exactly as the page does. Everything after that is the runner's, so the
bubble inherits, without owning any of it: the mix of models, the read-only tools, the proposal gate, the usage meter
and the spend caps.

Why this and not a new server route in the web app that calls Anthropic directly:

1. **The key never enters the web app.** A route on Vercel would need the API key as a Vercel environment variable and
   a second place that must enforce caps, tenancy and tool limits. Phase 30 already seals keys so that only the runner
   can open them (its D-1).
2. **One meter.** A second path would spend outside `ai_usage_events`, so Phase 31's cap would not see it.
3. **One set of defenses.** The runner's prompt fencing and tool gate were reviewed across Phases 24a to 25b. A new
   path would start from nothing.
4. **"Spawning the thread in workshop" falls out for free.** A bubble chat already is a Workspace conversation, so
   "Open in Workspace" is a link, not a copy.

The cost of this choice is in section 7 (the runner must be up).

## 4. Suggested tasks

Built by `web/src/lib/assistant-suggestions.ts` from the same candidates as the Workspace lobby's example prompts. No
title, course or date is ever made up: with nothing due, only the first chip shows.

| Chip | Sends | Scope | Depth (model tier) |
|---|---|---|---|
| What is coming up | "What is coming up in the next 7 days, in date order, and what should I start first?" | all courses | Quick (low tier, one turn) |
| Materials for COURSE: TITLE | "Pull up every course file and reading I need for COURSE's "TITLE", due DATE, and say what each one is for." | that item's course | Standard (middle tier, with a search plan) |
| Work on COURSE: TITLE in Workspace | the lobby's own example line for that item, into a **new** conversation, then opens `/workspace?c=<id>` | that item's course | Auto (the router decides) |

Typed questions go at Auto: the router picks the tier from the words, as on the page.

Non-obvious: suggestion depths are fixed per chip. A title's own words ("Lab 4: Build a model") would otherwise push a
lookup to the top tier through the router's verb list.

## 5. Billing: what "use my API credits" means today and after Phase 30

This is the part most likely to surprise, so plainly:

* **Today (before Phase 30 is cut over)** every Workspace turn, the bubble's included, runs through the CLI on Stack's
  Claude subscription. No API key is used and no API credit is spent. That is how production works now, and this phase
  does not change it.
* **After Phase 30's cut-over** the account's AI mode decides. Set Stack's mode to "own key" (`byok`) in Settings and
  every turn, bubble and page, is billed to his Anthropic API key and metered in `ai_usage_events`. Other accounts can
  never use the subscription path (Anthropic's terms; Phase 30 enforces it).
* The bubble has no mode of its own. A bubble-only "always API" override would need a migration in Phase 30's block
  (open question 4).

So this phase delivers the surface; the API-key billing arrives with PR #152. Nothing here has to change when it does.

## 6. Security

| Risk | Where it is handled | State |
|---|---|---|
| API key reaching the browser or Vercel | No key, no provider call and no new secret in `web/`. The browser calls two existing RPCs and reads its own rows. | Holds by construction |
| Prompt injection from Blackboard content the assistant reads | The runner's: each context block fenced as data, the model's tools off except two gated read tools and one propose tool (AGENTS.md, Workspace). The assistant cannot write the planner; a proposal is a card Stack approves. | Inherited, unchanged |
| Injection through a suggestion | New here. A chip puts a professor's title into the reader's own question. The materials chip sends it as one line, at most 120 characters, inside quotes, with its own quotes replaced (`titleInPrompt`). The Workspace chip reuses the lobby's example line unchanged, so it carries the same exposure the lobby has had since Phase 24b. | Narrowed, not closed. Follow-up: apply the same cleaner to the lobby line |
| Rendering an answer | `AnswerBody` builds React text nodes only; no HTML from the model is inserted. | Inherited |
| Spend | A second entry point makes asking easier, so volume can rise. Limits are the runner's (five proposals a turn, tool limits per turn) and, after Phase 30, the monthly cap from Phase 31's `billing_entitlements`. Before that cut-over there is no dollar cap because no dollars are spent. | Depends on #152 and #149 |
| Another account on the same browser | The stored conversation id is kept per account (`bb2dash.assistant.conversation.<user id>`), a uuid and nothing else. Row security refuses another account's conversation; the bubble then drops the id. | Tested |
| Cross-tab leakage | The panel mounts, reads and subscribes only while open. Closed, the bubble holds no channel and runs no query. | Tested |

## 7. Limits and risks Stack should know before merging

1. **The assistant answers only while the runner is up.** The runner is a container on Stack's laptop. With the laptop
   off, the bubble shows the runner's status line and questions wait. On every page this will be more visible than it
   is on one page. A hosted runner is a separate piece of work.
2. **Before Phase 30, this spends subscription usage, not API credits** (section 5).
3. **A shared-hook change touches the Workspace page.** `useConversation` and `useStop` moved to
   `web/src/components/workspace/` so both surfaces use one copy. One behaviour changed: when a request closes, its
   turn and source rows are re-read even if the `done` broadcast never arrived. Before, the newest answer's sources
   could stay missing until a reload. The Workspace suites pass (503 of 503) with the change.
4. **`next.config.ts`**: `devIndicators.position` is now bottom-right. Development only: Next's badge sat on the
   launcher and took its clicks.
5. **Merge order**: PR #152 (Phase 30) also edits `web/test/token-audit.test.ts` near the same line. Whichever lands
   second resolves a one-line conflict.
6. **Tenancy (PR #150)**: the bubble makes no query of its own design. It calls the page's hooks, so it follows
   whatever row security the Workspace tables have before and after the cut-over.

## 8. Reuse and sources

* Repo code reused, not copied: `MessageList`, `AnswerBody`, `SourcesTab`, `ServiceStatus`, `buildTurns`,
  `useAskWorkspaceWith`, `useWorkspaceStream`, `exampleCandidates`, `PopoutShell`'s token set.
* Icons: three paths copied from Phosphor Icons (MIT, Copyright (c) 2023 Phosphor Icons,
  https://github.com/phosphor-icons/core, `assets/regular/`), cited in `web/src/components/assistant/icons.tsx`.
* No chat-widget library was added. The open-source ones bring their own styling system; this repo is CSS Modules on
  its own tokens with an audit that fails on outside values.

## 9. What was verified, and what was not

Verified in this cloud session:

* `npm test` in `web/`: 4,103 of 4,104 pass. The one failure (`PlannerWeek.series`, "All events") fails the same way
  on `main` without this branch.
* 43 new tests (suggestions 11, store 7, bubble 25), including a mutation check on the source re-read.
* `tsc --noEmit`, `eslint .` and `next build`: clean.
* Token audit: 0 findings in the new CSS.
* A walk of the real Next app in Chromium at 1280x800 dark, 1280x800 light and 390x780: open, press a chip, read the
  answer, press the materials chip, open the sources. The database behind it was a local stand-in with made-up rows.

Not verified:

* A real answer from the real runner. Cloud sessions cannot reach the project or the laptop.
* Live streaming in a browser. The stand-in had no Realtime; streaming is covered by the unit tests' fake channel.
* Anything with a real API key (Phase 30 is not cut over).
* The desktop shell. It loads the same web app, so the bubble should appear there; not run.
* A screen reader pass. Roles, labels and focus order are tested; no assistive technology was run.

## 10. Open questions (asked 2026-12-17, built on the recommended default of each)

1. Where the AI runs: **A** the existing runner plus Phase 30 (built) or B a new Vercel route.
2. "Spawn the thread in workshop": **A** every bubble chat is a Workspace conversation (built) or B separate throwaway chats.
3. What it may do: **A** answer, link, and propose planner changes as cards (built), B read and link only, or C act directly (advised against).
4. Stack's own API credits: **A** the account's AI mode decides (built) or B the bubble always uses the API key through a per-surface override, which needs a migration.

## 11. To put it live (only on Stack's word)

1. Look at the Vercel preview of the PR and say the look is right.
2. Merge the PR. Vercel deploys the web app. There is nothing to apply to the database and nothing to rebuild.
3. For API-key billing: Phase 30's cut-over (runbook 131, step D), then set the account's AI mode in Settings.
