'use client';

/**
 * The bubble's ask (Phase 33, brief 133): `workspace_ask_with`, the same
 * function the Workspace composer calls, through the same mutation
 * (`useAskWorkspaceWith`), so a question from the bubble is a Workspace request
 * like any other: one queue, one runner, one meter.
 *
 * Two things differ from the page's `useComposerAsk`:
 *
 *   * A CHAT THAT IS GONE STARTS A NEW ONE. The bubble remembers its
 *     conversation in the browser, so the id can outlive the row. When the
 *     database says the conversation does not exist (23503), the same question
 *     is asked once more into a new one, and the reader never sees the miss.
 *   * `start` asks into a new conversation whatever the bubble is showing: the
 *     "in Workspace" suggestion, whose conversation the page opens.
 *
 * A refusal (too long, still answering, an option the database rejects) is
 * kept for the line under the box, in its own sentence; any other failure is
 * said in the page's words for it (`askProblemLine`).
 */

import { useRef, useState } from 'react';
import {
  WorkspaceRefusal,
  isMissingConversation,
  workspaceErrorReason,
  type WorkspaceAskResult,
} from '@/lib/queries.workspace';
import {
  DEFAULT_ASK_OPTIONS,
  WorkspaceOptionsRefusal,
  useAskWorkspaceWith,
  type WorkspaceAskOptions,
  type WorkspaceDepth,
} from '@/lib/queries.workspace-ask';
import { askProblemLine } from '@/lib/workspace-labels';

/** What a question from the bubble may choose: the course it is asked inside, and its depth. */
export interface AssistantAskChoices {
  course?: string | null;
  depth?: WorkspaceDepth;
}

function optionsFor(choices: AssistantAskChoices): WorkspaceAskOptions {
  return {
    ...DEFAULT_ASK_OPTIONS,
    course: choices.course ?? DEFAULT_ASK_OPTIONS.course,
    depth: choices.depth ?? DEFAULT_ASK_OPTIONS.depth,
  };
}

/** The sentence for a failed ask: a refusal's own, else the page's problem line. */
export function askFailureLine(error: unknown): string {
  if (error instanceof WorkspaceRefusal || error instanceof WorkspaceOptionsRefusal) return error.message;
  return askProblemLine(workspaceErrorReason(error));
}

export interface AssistantAsk {
  /** Ask into the bubble's conversation (a new one when it has none, or when its own is gone). */
  ask(text: string, choices?: AssistantAskChoices): Promise<WorkspaceAskResult | null>;
  /** Ask into a new conversation, leaving the bubble's as it is. */
  start(text: string, choices?: AssistantAskChoices): Promise<WorkspaceAskResult | null>;
  pending: boolean;
  /** The line under the box, or null. */
  problem: string | null;
  clearProblem(): void;
}

export function useAssistantAsk(conversationId: string | null): AssistantAsk {
  const mutation = useAskWorkspaceWith();
  const [problem, setProblem] = useState<string | null>(null);
  /** A question is on its way. A ref, because a held Enter repeats before the pending state has rendered. */
  const sending = useRef(false);

  async function send(
    into: string | null,
    text: string,
    choices: AssistantAskChoices,
  ): Promise<WorkspaceAskResult | null> {
    if (sending.current) return null;
    sending.current = true;
    setProblem(null);
    const options = optionsFor(choices);
    try {
      try {
        return await mutation.mutateAsync({ conversationId: into, text, options });
      } catch (error) {
        if (into === null || !isMissingConversation(error)) throw error;
        return await mutation.mutateAsync({ conversationId: null, text, options });
      }
    } catch (error) {
      setProblem(askFailureLine(error));
      return null;
    } finally {
      sending.current = false;
    }
  }

  return {
    ask: (text, choices = {}) => send(conversationId, text, choices),
    start: (text, choices = {}) => send(null, text, choices),
    pending: mutation.isPending,
    problem,
    clearProblem: () => setProblem(null),
  };
}
