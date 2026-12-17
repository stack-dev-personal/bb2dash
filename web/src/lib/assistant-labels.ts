/**
 * bb2dash: every word the assistant bubble shows (Phase 33, brief 133).
 *
 * One module, as `workspace-labels.ts` is for the Workspace page, so a test
 * reads the same string the screen draws. The bubble is a second screen of the
 * Workspace assistant: where the page already has the word (Ask, Stop, the
 * offline line, a refusal's sentence), the bubble uses the page's and this file
 * does not repeat it.
 */

/** The panel's name: its heading, and the accessible name of the region. */
export const ASSISTANT_TITLE = 'Assistant';

/** The round button, closed and open. */
export const ASSISTANT_OPEN_LABEL = 'Open the assistant';
export const ASSISTANT_CLOSE_LABEL = 'Close the assistant';

/** The header's three actions. */
export const ASSISTANT_NEW_CHAT_LABEL = 'New chat';
export const ASSISTANT_OPEN_IN_WORKSPACE_LABEL = 'Open in Workspace';
export const ASSISTANT_WORKSPACE_LABEL = 'Workspace';

/** The first line of an empty chat, and what the assistant reads to answer. */
export const ASSISTANT_WELCOME_LINE = 'Ask about your courses, deadlines and materials.';
export const ASSISTANT_WELCOME_DETAIL =
  'It reads your planner, your posted scores and your course files. It can propose a planner change; nothing is written until you approve it.';

export const ASSISTANT_FIELD_LABEL = 'Message the assistant';
export const ASSISTANT_PLACEHOLDER = 'Ask a question';

/** The row of suggested tasks above the box. */
export const ASSISTANT_SUGGESTIONS_LABEL = 'Suggested tasks';

/** The sources view that stands in for the page's side panel. */
export const ASSISTANT_SOURCES_HEADING = 'Sources';
export const ASSISTANT_BACK_LABEL = 'Back to the chat';

/** The always-there suggestion: a lookup over the planner feed. */
export const UPCOMING_SUGGESTION_LABEL = 'What is coming up';
export const UPCOMING_SUGGESTION_PROMPT =
  'What is coming up in the next 7 days, in date order, and what should I start first?';

/** "Materials for IST 352: Lab 4": the chip of the next item due. */
export function materialsSuggestionLabel(facts: { title: string; course: string }): string {
  return `Materials for ${facts.course}: ${facts.title}`;
}

/** The question that chip sends. It opens with a lookup cue, so the runner's router reads it as one. */
export function materialsSuggestionPrompt(facts: { title: string; course: string; date: string }): string {
  return `Pull up every course file and reading I need for ${facts.course}'s "${facts.title}", due ${facts.date}, and say what each one is for.`;
}

/** "Work on ECN 304: Quiz 5 in Workspace": the chip that starts a Workspace conversation. */
export function workspaceSuggestionLabel(facts: { title: string; course: string }): string {
  return `Work on ${facts.course}: ${facts.title} in Workspace`;
}

export function suggestionsProblemLine(reason: string): string {
  return `Could not load your upcoming work: ${reason}`;
}
