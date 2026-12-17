/**
 * bb2dash: the assistant bubble's suggested tasks (Phase 33, brief 133).
 *
 * Up to three, built from the reader's own upcoming work, the way the lobby's
 * example prompts are (`workspace-examples.ts`, whose candidates these are):
 *
 *   1. `upcoming`   what is due in the next 7 days. Always there: it names no
 *                   item, so it invents none.
 *   2. `materials`  the files and readings for the next open item due, asked
 *                   inside that item's course.
 *   3. `workspace`  start a Workspace conversation on an item (the next exam or
 *                   quiz when there is one, else the next other item) and open
 *                   the page on it. The question is the lobby's own example
 *                   line for that item.
 *
 * With no open item in the window only the first shows: no title, course or
 * date is ever made up.
 *
 * Pure: the rows and today's New York date come in as arguments.
 */

import type { CourseDisplay, WorkItem } from './queries.today';
import type { WorkspaceDepth } from './queries.workspace-ask';
import {
  UPCOMING_SUGGESTION_LABEL,
  UPCOMING_SUGGESTION_PROMPT,
  materialsSuggestionLabel,
  materialsSuggestionPrompt,
  workspaceSuggestionLabel,
} from './assistant-labels';
import { courseCodeOf, dateWords, exampleCandidates, type ExampleInput, type ExamplePrompt } from './workspace-examples';

export type AssistantSuggestionKind = 'upcoming' | 'materials' | 'workspace';

/** `ask` answers in the bubble; `workspace` asks into a new conversation and opens the Workspace page on it. */
export type AssistantSuggestionAction = 'ask' | 'workspace';

export interface AssistantSuggestion {
  key: string;
  kind: AssistantSuggestionKind;
  action: AssistantSuggestionAction;
  /** The chip's words. */
  label: string;
  /** The question a press sends, whole. */
  prompt: string;
  /** The `v_course_display.display_id` the question is asked inside, or null for all courses. */
  course: string | null;
  /**
   * The depth the question is asked at. A suggestion's wording is fixed, so its model is too, and a
   * title's own words ("Lab 4: Build a model") never send a lookup to the top tier through the router.
   */
  depth: WorkspaceDepth;
}

export const ASSISTANT_SUGGESTIONS_MAX = 3;

const UPCOMING: AssistantSuggestion = Object.freeze({
  key: 'upcoming',
  kind: 'upcoming',
  action: 'ask',
  label: UPCOMING_SUGGESTION_LABEL,
  prompt: UPCOMING_SUGGESTION_PROMPT,
  course: null,
  // A read of the planner feed: the low tier, one turn.
  depth: 'quick',
});

/** The display a course id belongs to (its own id, or one of its shells), or null when none holds it. */
export function courseDisplayIdOf(courseId: string, courses: readonly CourseDisplay[]): string | null {
  const display = courses.find((course) => course.display_id === courseId || course.shell_ids.includes(courseId));
  return display?.display_id ?? null;
}

function itemOf(candidate: ExamplePrompt, items: readonly WorkItem[]): WorkItem | null {
  return items.find((item) => item.item_kind === candidate.itemKind && item.item_id === candidate.itemId) ?? null;
}

/** The longest title a suggestion's question carries. */
export const SUGGESTION_TITLE_MAX = 120;

/**
 * A Blackboard title as it goes into a question: one line, no double quotes
 * (the question quotes it), at most 120 characters. A title is a professor's
 * text, and a pressed suggestion sends it as the reader's own words, so it goes
 * in short and inside quotes, not as free text.
 */
export function titleInPrompt(title: string): string {
  const oneLine = title.replace(/["\u201c\u201d]/g, "'").replace(/\s+/g, ' ').trim();
  const points = Array.from(oneLine);
  return points.length <= SUGGESTION_TITLE_MAX ? oneLine : `${points.slice(0, SUGGESTION_TITLE_MAX - 1).join('').trimEnd()}\u2026`;
}

function materialsFor(candidate: ExamplePrompt, input: ExampleInput): AssistantSuggestion | null {
  const item = itemOf(candidate, input.items);
  if (item === null) return null;
  const facts = { title: item.title, course: courseCodeOf(item.course_id, input.courses) };
  return {
    key: `materials:${candidate.key}`,
    kind: 'materials',
    action: 'ask',
    label: materialsSuggestionLabel(facts),
    prompt: materialsSuggestionPrompt({
      course: facts.course,
      title: titleInPrompt(item.title),
      date: dateWords(candidate.dueOn),
    }),
    course: courseDisplayIdOf(item.course_id, input.courses),
    // The middle tier: its planning turn writes the searches that find an item's files.
    depth: 'standard',
  };
}

function workspaceFor(candidate: ExamplePrompt, input: ExampleInput): AssistantSuggestion | null {
  const item = itemOf(candidate, input.items);
  if (item === null) return null;
  return {
    key: `workspace:${candidate.key}`,
    kind: 'workspace',
    action: 'workspace',
    label: workspaceSuggestionLabel({ title: item.title, course: courseCodeOf(item.course_id, input.courses) }),
    prompt: candidate.text,
    course: courseDisplayIdOf(item.course_id, input.courses),
    // The page's own router decides, as it would for the same line typed in the lobby.
    depth: 'auto',
  };
}

/**
 * The item the Workspace suggestion is about: the next exam or quiz; else the
 * next item that is not the materials suggestion's, so the two chips name two
 * things when there are two; else that one item.
 */
function workspaceCandidateOf(candidates: readonly ExamplePrompt[]): ExamplePrompt | null {
  const [first, ...others] = candidates;
  if (first === undefined) return null;
  return candidates.find((candidate) => candidate.form === 'exam') ?? others[0] ?? first;
}

/** The bubble's suggestions, in the order they show. */
export function assistantSuggestions(input: ExampleInput): readonly AssistantSuggestion[] {
  const candidates = exampleCandidates(input);
  const next = candidates[0];
  const forWorkspace = workspaceCandidateOf(candidates);
  const suggestions: (AssistantSuggestion | null)[] = [
    UPCOMING,
    next === undefined ? null : materialsFor(next, input),
    forWorkspace === null ? null : workspaceFor(forWorkspace, input),
  ];
  return suggestions
    .filter((suggestion): suggestion is AssistantSuggestion => suggestion !== null)
    .slice(0, ASSISTANT_SUGGESTIONS_MAX);
}
