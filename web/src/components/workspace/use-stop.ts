'use client';

/**
 * Stop, for whoever shows a conversation (Phase 24b, brief 111, "Stop"; round 2,
 * R2-2b). Moved out of `ThreadView.tsx`, word for word, when the assistant
 * bubble (brief 133) became the second screen with a Stop button.
 */

import { useState } from 'react';
import { useCancelWorkspaceRequest, type WorkspaceRequest } from '@/lib/queries.workspace';

const NONE_STOPPED: ReadonlySet<number> = new Set();

/**
 * Stop. The request is marked the moment the button is pressed; the stream is
 * told once the cancel answers true, so nothing it sends for that request
 * moves the page any more. A cancel that fails or comes too late marks nothing.
 *
 * A Stop that failed is reported only while the request it was pressed on is
 * the open one (`openRequest`, as the rows have it): once that request has
 * finished there is nothing left to stop, and the next one never had Stop
 * pressed on it.
 */
export function useStop(
  conversationId: string | null,
  openRequest: WorkspaceRequest | null,
  markStopped: (requestId: number) => void,
) {
  const [stopped, setStopped] = useState<ReadonlySet<number>>(NONE_STOPPED);
  const cancel = useCancelWorkspaceRequest(conversationId);
  const failedOnOpen = openRequest !== null && openRequest.id === cancel.variables;

  function stop(requestId: number) {
    const unmark = () => setStopped((ids) => new Set([...ids].filter((id) => id !== requestId)));
    setStopped((ids) => new Set([...ids, requestId]));
    cancel.mutate(requestId, {
      onSuccess: (changed) => {
        if (changed) markStopped(requestId);
        else unmark();
      },
      onError: unmark,
    });
  }

  return {
    stopped,
    stop,
    error: failedOnOpen ? cancel.error : null,
    pending: cancel.isPending,
  };
}
