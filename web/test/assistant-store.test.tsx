/**
 * The assistant bubble's state (Phase 33, brief 133): open is page state, the
 * conversation is remembered per browser and per account, and only as a uuid.
 */

import { act, renderHook } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it } from 'vitest';
import {
  ASSISTANT_STORAGE_PREFIX,
  readStoredConversation,
  resetAssistantStore,
  useAssistant,
} from '@/lib/assistant-store';

const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
const CHAT = '6f1c2a54-9b1e-4c0d-8a55-0d2f3b7c9e11';

beforeEach(() => {
  window.localStorage.clear();
  resetAssistantStore();
});
afterEach(() => {
  window.localStorage.clear();
  resetAssistantStore();
});

describe('useAssistant', () => {
  it('starts closed with no conversation', () => {
    const { result } = renderHook(() => useAssistant(ME));
    expect(result.current.open).toBe(false);
    expect(result.current.conversationId).toBeNull();
  });

  it('opens and closes without touching storage', () => {
    const { result } = renderHook(() => useAssistant(ME));
    act(() => result.current.setOpen(true));
    expect(result.current.open).toBe(true);
    expect(window.localStorage.length).toBe(0);
    act(() => result.current.setOpen(false));
    expect(result.current.open).toBe(false);
  });

  it('remembers the conversation under the account, and forgets it on New chat', () => {
    const { result } = renderHook(() => useAssistant(ME));
    act(() => result.current.setConversation(CHAT));
    expect(result.current.conversationId).toBe(CHAT);
    expect(window.localStorage.getItem(`${ASSISTANT_STORAGE_PREFIX}${ME}`)).toBe(CHAT);
    act(() => result.current.setConversation(null));
    expect(result.current.conversationId).toBeNull();
    expect(window.localStorage.getItem(`${ASSISTANT_STORAGE_PREFIX}${ME}`)).toBeNull();
  });

  it('resumes the stored conversation on the next visit, closed', () => {
    window.localStorage.setItem(`${ASSISTANT_STORAGE_PREFIX}${ME}`, CHAT);
    const { result } = renderHook(() => useAssistant(ME));
    expect(result.current.conversationId).toBe(CHAT);
    expect(result.current.open).toBe(false);
  });

  it("never shows one account another account's conversation", () => {
    window.localStorage.setItem(`${ASSISTANT_STORAGE_PREFIX}${OTHER}`, CHAT);
    const { result } = renderHook(() => useAssistant(ME));
    expect(result.current.conversationId).toBeNull();
  });

  it('reads anything that is not a uuid as no conversation, and stores none', () => {
    window.localStorage.setItem(`${ASSISTANT_STORAGE_PREFIX}${ME}`, '<script>alert(1)</script>');
    expect(readStoredConversation(ME)).toBeNull();
    const { result } = renderHook(() => useAssistant(ME));
    expect(result.current.conversationId).toBeNull();
    act(() => result.current.setConversation('not-a-uuid'));
    expect(result.current.conversationId).toBeNull();
  });

  it('keeps its setters from render to render', () => {
    const { result, rerender } = renderHook(() => useAssistant(ME));
    const { setOpen, setConversation } = result.current;
    rerender();
    expect(result.current.setOpen).toBe(setOpen);
    expect(result.current.setConversation).toBe(setConversation);
  });
});
