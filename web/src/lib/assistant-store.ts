'use client';

/**
 * The assistant bubble's own state (Phase 33, brief 133): whether the panel is
 * open, and which Workspace conversation it shows.
 *
 * OPEN is page state. The bubble lives in the (app) layout, which stays mounted
 * from screen to screen, so the panel stays as it was across a navigation and a
 * reload starts closed.
 *
 * THE CONVERSATION is remembered per browser and per account
 * (`bb2dash.assistant.conversation.<user id>`), so the bubble resumes its last
 * chat until New chat is pressed. Only a uuid is kept, nothing of what was
 * said: the conversation itself is a `workspace_conversations` row, read under
 * the reader's row security like any other. A stored id that is no longer
 * theirs (archived away, another account's on a shared browser before the key
 * carried the account) reads as not found and is dropped
 * (`AssistantPanel.tsx`).
 *
 * localStorage is best-effort, as `sidebar-preference.ts` says of its own: where
 * it throws, the chat simply does not survive a reload.
 *
 * One module-level value read through `useSyncExternalStore`, as
 * `depth-store.ts` is; the server and the hydrating render read closed, with no
 * conversation.
 */

import { useMemo, useSyncExternalStore } from 'react';
import { parseConversationId } from './queries.workspace';

export const ASSISTANT_STORAGE_PREFIX = 'bb2dash.assistant.conversation.';

export interface AssistantState {
  readonly open: boolean;
  readonly conversationId: string | null;
}

const CLOSED: AssistantState = Object.freeze({ open: false, conversationId: null });

/** The account the state in hand belongs to; null before the first read. */
let account: string | null = null;
let state: AssistantState = CLOSED;
const listeners = new Set<() => void>();

function storageKey(userId: string): string {
  return `${ASSISTANT_STORAGE_PREFIX}${userId}`;
}

/** The stored conversation id, or null when there is none, it is not a uuid, or storage throws. */
export function readStoredConversation(userId: string): string | null {
  try {
    return parseConversationId(globalThis.localStorage?.getItem(storageKey(userId)) ?? null);
  } catch {
    return null;
  }
}

function writeStoredConversation(userId: string, conversationId: string | null): void {
  try {
    if (conversationId === null) globalThis.localStorage?.removeItem(storageKey(userId));
    else globalThis.localStorage?.setItem(storageKey(userId), conversationId);
  } catch {
    /* storage unavailable; the chat simply does not survive the reload */
  }
}

function emit(next: AssistantState): void {
  state = next;
  for (const listener of listeners) listener();
}

/** The state for this account: read from storage the first time it is asked for, and when the account changes. */
function snapshotFor(userId: string): AssistantState {
  if (account !== userId) {
    account = userId;
    state = { open: false, conversationId: readStoredConversation(userId) };
  }
  return state;
}

function subscribe(onChange: () => void): () => void {
  listeners.add(onChange);
  return () => listeners.delete(onChange);
}

export interface AssistantControls {
  setOpen(open: boolean): void;
  /** Show this conversation from now on (the first question made it), or none (New chat). */
  setConversation(conversationId: string | null): void;
}

function controlsFor(userId: string): AssistantControls {
  return {
    setOpen(open) {
      const current = snapshotFor(userId);
      if (current.open !== open) emit({ ...current, open });
    },
    setConversation(conversationId) {
      const current = snapshotFor(userId);
      const next = parseConversationId(conversationId);
      if (current.conversationId === next) return;
      writeStoredConversation(userId, next);
      emit({ ...current, conversationId: next });
    },
  };
}

/** The bubble's state and its two setters, for the signed-in account. */
export function useAssistant(userId: string): AssistantState & AssistantControls {
  const current = useSyncExternalStore(
    subscribe,
    () => snapshotFor(userId),
    () => CLOSED,
  );
  // Stable from render to render, so an effect may name a setter without running again for it.
  const controls = useMemo(() => controlsFor(userId), [userId]);
  return { ...current, ...controls };
}

/** For tests: forget the account in hand, so the next read comes from storage again. */
export function resetAssistantStore(): void {
  account = null;
  state = CLOSED;
  listeners.clear();
}
