'use client';

/**
 * Everything a screen reads about one Workspace conversation, and the stream it
 * follows (Phase 21, task 16; Phase 24b). Moved out of `Workspace.tsx`, word
 * for word, when the assistant bubble (brief 133) became the second screen that
 * shows a conversation: the page and the bubble read the same rows by the same
 * rules, so an answer never reads one way on the page and another in the bubble.
 *
 * ONE CHANNEL PER SCREEN. `useWorkspaceStream` holds exactly one private
 * channel for whoever mounts this hook. The bubble is not mounted on
 * `/workspace`, so a tab never holds two.
 */

import { useEffect, useMemo } from 'react';
import { useQueryClient } from '@tanstack/react-query';
import { formatsOf, liveRequestOf } from '@/components/workspace/thread';
import {
  openRequestOf,
  useWorkspaceMessages,
  useWorkspaceRequests,
  workspaceKeys,
  type WorkspaceMessage,
  type WorkspaceRequest,
} from '@/lib/queries.workspace';
import type { WorkspaceSource } from '@/lib/queries.workspace-sources';
import {
  useWorkspaceRequestOptions,
  type WorkspaceFormat,
  type WorkspaceRequestOptions,
} from '@/lib/queries.workspace-ask';
import {
  invalidateWorkspaceProvenance,
  sourcesByRequest,
  useWorkspaceSourcesFor,
  useWorkspaceTurns,
} from '@/lib/queries.workspace-sources';
import { proposalKeys, useConversationProposals } from '@/lib/queries.workspace-proposals';
import { proposalsByRequest, type WorkspaceProposal } from '@/lib/workspace-proposals';
import { useWorkspaceStream, type WorkspaceStreamView } from '@/lib/use-workspace-stream';

const NO_REQUESTS: readonly WorkspaceRequest[] = [];
const NO_MESSAGES: readonly WorkspaceMessage[] = [];
const NO_OPTIONS: readonly WorkspaceRequestOptions[] = [];

/**
 * Rows of this conversation's requests only. The turn and options reads keep their previous rows while a new
 * id list is read (round 2, R2-2a), and a disabled read (the lobby, another conversation) can still hold the
 * last conversation's: those never reach this one.
 */
function ofRequests<T extends { request_id: number }>(rows: readonly T[] | undefined, requestIds: readonly number[]) {
  if (rows === undefined) return undefined;
  const known = new Set(requestIds);
  return rows.filter((row) => known.has(row.request_id));
}
const NO_FORMATS: ReadonlyMap<number, WorkspaceFormat> = new Map();
const NO_SOURCE_ROWS: ReadonlyMap<number, readonly WorkspaceSource[]> = new Map();
const NO_PROPOSAL_ROWS: ReadonlyMap<number, readonly WorkspaceProposal[]> = new Map();

/* ---------------------------------------------------------------------------
 * The rows of one conversation, and its channel
 * ------------------------------------------------------------------------ */

/**
 * A request that stops being the open one has its stored row: `workspace_finish()`
 * commits the request and the message together. So the messages are read once at
 * that moment, whatever told the page (the `done` broadcast, a poll, a refetch on
 * focus). The conversation's proposed planner changes are read again at the same moment: the
 * runner files them while it answers, and the cards show under the finished answer (Phase 25b).
 *
 * So are its turn rows and source rows (Phase 33). Until then only the `sources` and `done`
 * broadcasts moved them, so an answer that closed with its broadcast missed (a channel that
 * failed to join, a tab asleep) kept its tier badge, its fixed line and its sources row off the
 * screen until some later refetch. A missed broadcast costs live text, never the answer, and
 * now never the answer's sources either. Beside a `done` that did arrive this is the same
 * invalidation twice, which is one read.
 */
function useStoredRowOnClose(conversationId: string | null, openRequestId: number | null): void {
  const queryClient = useQueryClient();

  useEffect(() => {
    if (conversationId === null || openRequestId === null) return undefined;
    return () => {
      void queryClient.invalidateQueries({ queryKey: workspaceKeys.messages(conversationId) });
      void queryClient.invalidateQueries({ queryKey: proposalKeys.conversation(conversationId) });
      invalidateWorkspaceProvenance(queryClient, conversationId, openRequestId);
    };
  }, [conversationId, openRequestId, queryClient]);
}

/** Read the status again, once, each time `requestId` becomes a request (or another one). */
function useStatusRereadFor(requestId: number | null): void {
  const queryClient = useQueryClient();

  useEffect(() => {
    if (requestId === null) return;
    void queryClient.invalidateQueries({ queryKey: workspaceKeys.status() });
  }, [requestId, queryClient]);
}

/**
 * The offline line is said from a status row re-read every 30 s, so it is
 * re-read at once at the two moments the page learns the service is answering
 * (the PM's ruling U1): a request in view becomes `claimed`, and its first
 * delta arrives.
 */
function useStatusOnAnswer(
  openRequest: WorkspaceRequest | null,
  followed: WorkspaceRequest | null,
  stream: WorkspaceStreamView,
): void {
  useStatusRereadFor(openRequest?.state === 'claimed' ? openRequest.id : null);
  // The first delta: text from seq 1, or a stream joined late (its text is held back).
  const receiving = stream.text !== '' || stream.late;
  useStatusRereadFor(followed !== null && receiving ? followed.id : null);
}

/** Everything the screen reads about one conversation, once hydrated, and the stream it follows. */
export function useConversation(conversationId: string | null, hydrated: boolean) {
  const requests = useWorkspaceRequests(conversationId);
  const requestRows = hydrated ? (requests.data ?? NO_REQUESTS) : NO_REQUESTS;
  const openRequest = openRequestOf(requestRows);
  // The messages poll is decided from the requests: one open, or one just closed and unstored.
  const messages = useWorkspaceMessages(conversationId, requestRows);
  useStoredRowOnClose(conversationId, openRequest?.id ?? null);
  const messageRows = hydrated ? (messages.data ?? NO_MESSAGES) : NO_MESSAGES;
  const requestIds = useMemo(() => requestRows.map((request) => request.id), [requestRows]);
  const turns = useWorkspaceTurns(conversationId, requestIds);
  const options = useWorkspaceRequestOptions(conversationId, requestIds);
  const turnRows = useMemo(() => ofRequests(turns.data, requestIds), [turns.data, requestIds]);
  const sources = useWorkspaceSourcesFor(conversationId, requestIds);
  const sourceRows = useMemo(
    () => sourcesByRequest(ofRequests(sources.data, requestIds)),
    [sources.data, requestIds],
  );
  const formats = useMemo(
    () => formatsOf(ofRequests(options.data, requestIds) ?? NO_OPTIONS),
    [options.data, requestIds],
  );
  const proposals = useConversationProposals(conversationId);
  const proposalRows = useMemo(
    () => proposalsByRequest(ofRequests(proposals.data, requestIds) ?? []),
    [proposals.data, requestIds],
  );

  // The newest request is followed until its stored answer has landed.
  const followed = liveRequestOf(requestRows, messageRows);
  const stream = useWorkspaceStream(conversationId, followed?.id ?? null);
  useStatusOnAnswer(openRequest, followed, stream);
  const live =
    followed === null
      ? null
      : { requestId: followed.id, text: stream.text, late: stream.late, searched: stream.sources !== null };

  return {
    requestRows,
    messageRows,
    openRequest,
    stream,
    live,
    turnRows: hydrated ? turnRows : undefined,
    sources: hydrated ? sourceRows : NO_SOURCE_ROWS,
    sourcesError: hydrated ? sources.error : null,
    proposals: hydrated ? proposalRows : NO_PROPOSAL_ROWS,
    proposalsError: hydrated ? proposals.error : null,
    formats: hydrated ? formats : NO_FORMATS,
    // Until both have answered, an id with no rows is still being read, not "not found".
    loaded: hydrated && requests.data !== undefined && messages.data !== undefined,
    // The options rows' failure is the composer's to say, under the box (round 2, R2-4): not said twice.
    readError: hydrated ? (requests.error ?? messages.error ?? turns.error) : null,
  };
}

export type Conversation = ReturnType<typeof useConversation>;
