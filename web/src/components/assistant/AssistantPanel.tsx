'use client';

/**
 * The assistant bubble's panel (Phase 33, brief 133): a second screen of the
 * Workspace assistant, the size of a support chat.
 *
 * WHAT IT IS. Not a second assistant. A chat here is a `workspace_conversations`
 * row; a question is `workspace_ask_with`; the answer comes from the Workspace
 * runner, live on the conversation's Realtime channel and once more as the
 * stored row. So the model that answers, the key that pays for it, the meter,
 * the cap and the tools are the Workspace's, whatever they are for this
 * account (Phase 30). This file adds no path to a model and holds no key.
 *
 * WHAT IT SHARES WITH THE PAGE. The rows and the stream
 * (`use-conversation.ts`), Stop (`use-stop.ts`), the turns (`thread.ts`), the
 * message column with its formatted answers, source chips and proposal cards
 * (`MessageList.tsx`), the sources list (`SourcesTab.tsx`) and the service
 * line (`ServiceStatus.tsx`). An answer reads the same in both places.
 *
 * WHAT IS ITS OWN. The header (New chat, Open in Workspace, Close), the
 * suggested tasks above the box (`AssistantSuggestions.tsx`), a box with no
 * chips (`AssistantComposer.tsx`), and a sources view in place of the page's
 * side panel: a chip or the sources row under an answer swaps the chat for
 * that answer's sources, with Back.
 *
 * TWO PARTS, as the page has. `AssistantPanel` reads the rows and holds the
 * channel, and stays mounted from one conversation to the next. `Chat` holds
 * what belongs to one chat (the box's text, a failed ask, a pressed Stop) and
 * is keyed by an epoch that New chat steps: the bubble's own first question,
 * which gives the chat its id, does not remount it, so the box keeps focus.
 *
 * A CONVERSATION THAT IS GONE. The id is remembered in the browser and can
 * outlive its row. Once both reads have answered with no rows, the bubble lets
 * go of the id and shows an empty chat.
 *
 * The root carries `data-assistant-panel` and, while a conversation is shown,
 * `data-conversation`; the message column's own data attributes are the page's.
 */

import Link from 'next/link';
import { useRouter } from 'next/navigation';
import { useCallback, useEffect, useRef, useState, type KeyboardEvent } from 'react';
import { blocksOf } from '@/app/(app)/workspace/use-workspace-panel';
import { Mark } from '@/components/shell/icons';
import { MessageList } from '@/components/workspace/MessageList';
import { ServiceStatus } from '@/components/workspace/ServiceStatus';
import { SourcesTab } from '@/components/workspace/SourcesTab';
import { conversationHref, panelHref } from '@/components/workspace/route';
import { buildTurns, emptyColumnOf } from '@/components/workspace/thread';
import { useConversation, type Conversation } from '@/components/workspace/use-conversation';
import { useStop } from '@/components/workspace/use-stop';
import {
  ASSISTANT_BACK_LABEL,
  ASSISTANT_CLOSE_LABEL,
  ASSISTANT_NEW_CHAT_LABEL,
  ASSISTANT_OPEN_IN_WORKSPACE_LABEL,
  ASSISTANT_SOURCES_HEADING,
  ASSISTANT_TITLE,
  ASSISTANT_WELCOME_DETAIL,
  ASSISTANT_WELCOME_LINE,
  ASSISTANT_WORKSPACE_LABEL,
} from '@/lib/assistant-labels';
import type { AssistantSuggestion } from '@/lib/assistant-suggestions';
import { WORKSPACE_STATUS_REFETCH_MS, workspaceErrorReason } from '@/lib/queries.workspace';
import { useHydrated } from '@/lib/use-hydrated';
import { useNow } from '@/lib/use-now';
import { conversationProblemLine, sourcesProblemLine, stopProblemLine } from '@/lib/workspace-labels';
import { proposalsProblemLine } from '@/lib/workspace-proposals';
import { AssistantComposer } from './AssistantComposer';
import { AssistantSuggestions } from './AssistantSuggestions';
import { ArrowSquareOutIcon, PlusIcon } from './icons';
import { useAssistantAsk } from './use-assistant-ask';
import styles from './Assistant.module.css';

/** The answer whose sources stand in for the chat, and the conversation it was picked in. */
interface PickedSources {
  conversationId: string | null;
  requestId: number;
  /** The chip's row; null for the sources row, which picks the answer alone. */
  ord: number | null;
}

/* ---------------------------------------------------------------------------
 * The header
 * ------------------------------------------------------------------------ */

function Header(props: {
  conversationId: string | null;
  onNewChat: () => void;
  onLeave: () => void;
  onClose: () => void;
}) {
  const inConversation = props.conversationId !== null;
  const workspaceLabel = inConversation ? ASSISTANT_OPEN_IN_WORKSPACE_LABEL : ASSISTANT_WORKSPACE_LABEL;
  return (
    <header className={styles.header}>
      <h2 className={styles.title}>{ASSISTANT_TITLE}</h2>
      <div className={styles.actions}>
        {inConversation && (
          <button
            type="button"
            className={styles.action}
            aria-label={ASSISTANT_NEW_CHAT_LABEL}
            title={ASSISTANT_NEW_CHAT_LABEL}
            data-assistant-new
            onClick={props.onNewChat}
          >
            <PlusIcon />
          </button>
        )}
        <Link
          href={conversationHref(props.conversationId)}
          className={styles.action}
          aria-label={workspaceLabel}
          title={workspaceLabel}
          data-assistant-workspace
          onClick={props.onLeave}
        >
          <ArrowSquareOutIcon />
        </Link>
        <button
          type="button"
          className={styles.action}
          aria-label={ASSISTANT_CLOSE_LABEL}
          title={ASSISTANT_CLOSE_LABEL}
          data-assistant-close
          onClick={props.onClose}
        >
          <Mark name="close" />
        </button>
      </div>
    </header>
  );
}

/* ---------------------------------------------------------------------------
 * One answer's sources, in place of the chat
 * ------------------------------------------------------------------------ */

function SourcesView(props: {
  picked: PickedSources;
  conversation: Conversation;
  onBack: () => void;
  onMemory: () => void;
}) {
  const { picked } = props;
  return (
    <div className={styles.sourcesView} data-assistant-sources>
      <div className={styles.sourcesHead}>
        <button type="button" className={styles.back} onClick={props.onBack}>
          <Mark name="caretLeft" />
          {ASSISTANT_BACK_LABEL}
        </button>
        <h3 className={styles.sourcesHeading}>{ASSISTANT_SOURCES_HEADING}</h3>
      </div>
      <div className={styles.sourcesBody}>
        <SourcesTab
          requestId={picked.requestId}
          pickedOrd={picked.ord}
          blocks={blocksOf(props.conversation, picked.requestId)}
          onMemory={props.onMemory}
        />
      </div>
    </div>
  );
}

/* ---------------------------------------------------------------------------
 * One chat
 * ------------------------------------------------------------------------ */

/** What went wrong reading the conversation or stopping it, one line each, as the page words them. */
function problemLines(conversation: Conversation, stopError: unknown): string[] {
  const lines: string[] = [];
  if (conversation.readError) lines.push(conversationProblemLine(workspaceErrorReason(conversation.readError)));
  if (conversation.sourcesError) lines.push(sourcesProblemLine(workspaceErrorReason(conversation.sourcesError)));
  if (conversation.proposalsError) lines.push(proposalsProblemLine(conversation.proposalsError));
  if (stopError) lines.push(stopProblemLine(workspaceErrorReason(stopError)));
  return lines;
}

function Welcome() {
  return (
    <div className={styles.welcome} data-assistant-welcome>
      <p className={styles.welcomeLine}>{ASSISTANT_WELCOME_LINE}</p>
      <p className={styles.welcomeDetail}>{ASSISTANT_WELCOME_DETAIL}</p>
    </div>
  );
}

interface ChatProps {
  conversationId: string | null;
  conversation: Conversation;
  now: number;
  /** The sources view is up: the chat keeps its state and is not shown. */
  hidden: boolean;
  /** The first question made a conversation: the bubble shows it from now on. */
  onConversation: (conversationId: string) => void;
  /** The remembered conversation is not there: let go of it. */
  onGone: () => void;
  onOpenSources: (requestId: number, ord: number | null) => void;
  /** Leave for the Workspace page at this address. */
  onWorkspace: (href: string) => void;
}

function Chat(props: ChatProps) {
  const { conversationId, conversation, onGone } = props;
  const [text, setText] = useState('');
  const [askedQuestionId, setAskedQuestionId] = useState<string | null>(null);
  const box = useRef<HTMLTextAreaElement>(null);
  const asker = useAssistantAsk(conversationId);
  const stopper = useStop(conversationId, conversation.openRequest, conversation.stream.markStopped);

  // Stop was pressed on it: it reads as stopped, and the button as Ask, before the row does.
  const openRequest =
    conversation.openRequest !== null && !stopper.stopped.has(conversation.openRequest.id)
      ? conversation.openRequest
      : null;
  const turns =
    conversationId === null
      ? []
      : buildTurns({
          messages: conversation.messageRows,
          requests: conversation.requestRows,
          live: conversation.live,
          stoppedRequestIds: stopper.stopped,
          turnRows: conversation.turnRows,
          formats: conversation.formats,
        });
  const empty =
    conversationId === null
      ? null
      : emptyColumnOf({
          loaded: conversation.loaded,
          readFailed: Boolean(conversation.readError),
          askedIntoMissing: false,
          turns: turns.length,
        });
  const gone = empty === 'missing';
  useEffect(() => {
    if (gone) onGone();
  }, [gone, onGone]);

  // The box takes the caret when the chat opens, and again after New chat.
  useEffect(() => {
    box.current?.focus();
  }, []);

  async function send(question: string, choices?: { course: string | null; depth: AssistantSuggestion['depth'] }) {
    const result = await asker.ask(question, choices);
    if (result === null) return false;
    setAskedQuestionId(result.messageId);
    if (result.conversationId !== conversationId) props.onConversation(result.conversationId);
    return true;
  }

  async function submit() {
    if (await send(text)) setText('');
  }

  async function pick(suggestion: AssistantSuggestion) {
    const choices = { course: suggestion.course, depth: suggestion.depth };
    if (suggestion.action === 'ask') {
      await send(suggestion.prompt, choices);
      return;
    }
    const started = await asker.start(suggestion.prompt, choices);
    if (started !== null) props.onWorkspace(conversationHref(started.conversationId));
  }

  const busy = asker.pending || stopper.pending;
  const problems = problemLines(conversation, stopper.error);

  return (
    <div className={styles.chat} hidden={props.hidden}>
      <div className={styles.messages}>
        {conversationId === null || gone ? (
          <Welcome />
        ) : (
          <MessageList
            turns={turns}
            empty={empty}
            askedQuestionId={askedQuestionId}
            onOpenSources={props.onOpenSources}
            sources={conversation.sources}
            proposals={conversation.proposals}
          />
        )}
      </div>
      <div className={styles.dock}>
        {problems.map((line) => (
          <p key={line} className={styles.problem} role="alert">
            {line}
          </p>
        ))}
        <AssistantSuggestions
          now={props.now}
          compact={turns.length > 0}
          disabled={busy || openRequest !== null}
          onPick={(suggestion) => void pick(suggestion)}
        />
        <AssistantComposer
          ref={box}
          text={text}
          requestOpen={openRequest !== null}
          busy={busy}
          onChange={(next) => {
            setText(next);
            asker.clearProblem();
          }}
          onSubmit={() => void submit()}
          onStop={() => {
            if (openRequest !== null) stopper.stop(openRequest.id);
          }}
        />
        {asker.problem !== null && (
          <p className={styles.problem} role="alert" data-assistant-problem>
            {asker.problem}
          </p>
        )}
        <ServiceStatus now={props.now} />
      </div>
    </div>
  );
}

/* ---------------------------------------------------------------------------
 * The panel
 * ------------------------------------------------------------------------ */

export interface AssistantPanelProps {
  id: string;
  /** The Workspace conversation the bubble shows; null for an empty chat. */
  conversationId: string | null;
  /** Show this conversation from now on, or none. */
  onConversation: (conversationId: string | null) => void;
  /** Close the panel and hand focus back to the round button. */
  onClose: () => void;
  /** Close the panel without moving focus: the reader is leaving for the Workspace page. */
  onLeave: () => void;
}

export function AssistantPanel(props: AssistantPanelProps) {
  const { conversationId, onConversation, onLeave } = props;
  const router = useRouter();
  const hydrated = useHydrated();
  const now = useNow(WORKSPACE_STATUS_REFETCH_MS);
  const conversation = useConversation(conversationId, hydrated);
  const [epoch, setEpoch] = useState(0);
  const [picked, setPicked] = useState<PickedSources | null>(null);
  // A pick belongs to the conversation it was made in.
  const sources = picked !== null && picked.conversationId === conversationId ? picked : null;
  const openRequestId = conversation.stream.stopped ? undefined : conversation.openRequest?.id;

  const newChat = useCallback(() => {
    setEpoch((current) => current + 1);
    setPicked(null);
    onConversation(null);
  }, [onConversation]);
  const leaveFor = (href: string) => {
    onLeave();
    router.push(href);
  };

  function onKeyDown(event: KeyboardEvent<HTMLElement>) {
    if (event.key !== 'Escape' || event.defaultPrevented) return;
    event.stopPropagation();
    if (sources !== null) setPicked(null);
    else props.onClose();
  }

  return (
    <section
      id={props.id}
      className={styles.panel}
      role="dialog"
      aria-label={ASSISTANT_TITLE}
      data-assistant-panel
      data-conversation={conversationId ?? undefined}
      data-topic={conversation.stream.topic}
      data-channel={conversation.stream.channel}
      data-request-id={openRequestId}
      onKeyDown={onKeyDown}
    >
      <Header conversationId={conversationId} onNewChat={newChat} onLeave={onLeave} onClose={props.onClose} />
      {sources !== null && (
        <SourcesView
          picked={sources}
          conversation={conversation}
          onBack={() => setPicked(null)}
          onMemory={() => leaveFor(panelHref(conversationId, 'memory'))}
        />
      )}
      <Chat
        key={epoch}
        conversationId={conversationId}
        conversation={conversation}
        now={now}
        hidden={sources !== null}
        onConversation={onConversation}
        onGone={newChat}
        onOpenSources={(requestId, ord) => setPicked({ conversationId, requestId, ord })}
        onWorkspace={leaveFor}
      />
    </section>
  );
}
