'use client';

/**
 * The suggested tasks above the bubble's box (Phase 33, brief 133).
 *
 * Built by `assistantSuggestions` from the reader's own upcoming work: the
 * items of `v_work_items` due from today to 14 days on (New York dates), the
 * same read the lobby's example prompts make, so the rows are in the cache
 * already for anyone who has been on Home or the Workspace. A press sends the
 * suggestion's question at once; the one that ends "in Workspace" starts a
 * conversation there and opens the page on it.
 *
 * Before hydration and while the rows are read only the first suggestion shows:
 * it names no item, so it needs no row. A failed read keeps that one and says
 * its problem line.
 */

import { courseToday } from '@/lib/course-dimension';
import {
  assistantSuggestions,
  type AssistantSuggestion,
} from '@/lib/assistant-suggestions';
import { ASSISTANT_SUGGESTIONS_LABEL, suggestionsProblemLine } from '@/lib/assistant-labels';
import { useCourseDisplay, useWorkItemsWindow } from '@/lib/queries.today';
import { workspaceErrorReason } from '@/lib/queries.workspace';
import { useHydrated } from '@/lib/use-hydrated';
import { EXAMPLE_WINDOW_DAYS } from '@/lib/workspace-examples';
import styles from './Assistant.module.css';

const MS_PER_DAY = 86_400_000;

/** A YYYY-MM-DD date `days` later, by the calendar. */
function laterDate(date: string, days: number): string {
  return new Date(Date.parse(`${date}T12:00:00Z`) + days * MS_PER_DAY).toISOString().slice(0, 10);
}

export interface AssistantSuggestionsProps {
  /** The panel's clock: today's New York date is read from it. */
  now: number;
  /** One line that scrolls sideways, under a conversation; wrapped lines in an empty chat. */
  compact: boolean;
  /** A question is on its way or being answered: the chips take no press. */
  disabled: boolean;
  onPick: (suggestion: AssistantSuggestion) => void;
}

export function AssistantSuggestions({ now, compact, disabled, onPick }: AssistantSuggestionsProps) {
  // The clock reads 0 until its first subscriber has mounted (`use-now.ts`): no window is read from 1970.
  const ready = useHydrated() && now > 0;
  const today = courseToday(new Date(now));
  const items = useWorkItemsWindow(today, laterDate(today, EXAMPLE_WINDOW_DAYS), { enabled: ready });
  const courses = useCourseDisplay();
  const suggestions = assistantSuggestions({
    items: ready ? (items.data ?? []) : [],
    courses: ready ? (courses.data ?? []) : [],
    today,
  });

  return (
    <div className={styles.suggestionsBlock}>
      {ready && items.error ? (
        <p className={styles.problem} role="alert">
          {suggestionsProblemLine(workspaceErrorReason(items.error))}
        </p>
      ) : null}
      <ul
        className={styles.suggestions}
        aria-label={ASSISTANT_SUGGESTIONS_LABEL}
        data-assistant-suggestions
        data-compact={compact ? '' : undefined}
      >
        {suggestions.map((suggestion) => (
          <li key={suggestion.key} className={styles.suggestionItem}>
            <button
              type="button"
              className={styles.suggestion}
              data-suggestion={suggestion.kind}
              title={suggestion.prompt}
              disabled={disabled}
              onClick={() => onPick(suggestion)}
            >
              {suggestion.label}
            </button>
          </li>
        ))}
      </ul>
    </div>
  );
}
