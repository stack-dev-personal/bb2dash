'use client';

/**
 * The Workspace screen (Phase 21, task 16; Phase 24b, tasks 9 to 11).
 *
 * The page lays itself out in the pane the shell gives it (frozen (f)): the
 * conversations rail, a column at a reading measure, and the side panel while
 * `?panel=<tab>` names one. While the content pane is at least 1024 px wide the
 * panel is the grid's third track; in a narrower pane it is a sheet from the
 * right (round 2, W-3: the pane, not the window, `use-workspace-panel.ts`);
 * under 720 px the rail is a sheet too, opened by one button at the top of the
 * column (D-J). The column
 * starts with today's New York date and its weekday (amendment (g)) and holds
 * the lobby when no conversation is selected (`Lobby`, W-87's) or the thread
 * (`ThreadView.tsx`).
 *
 * WHERE AN ANSWER COMES FROM. Live, as Realtime Broadcast deltas on the page's
 * one private channel (`use-workspace-stream.ts`), and once more as the stored
 * row `workspace_finish()` writes. The stored row is the record. The page
 * learns that a stream has ended from the `done` broadcast and from a refetch
 * when the tab regains focus; whichever shows the request closed, the messages
 * are read once more (`useStoredRowOnClose`): a missed broadcast costs live
 * text, never the answer. Since Phase 24b the conversation's turn rows and
 * options rows are read beside them: the searching line, the fixed lines and
 * the format come from them (`thread.ts`).
 *
 * TWO PARTS. `Workspace` reads the rows and holds the channel (`use-conversation.ts`,
 * shared with the assistant bubble since brief 133), and stays
 * mounted from one conversation to the next so the old channel is left before
 * the next is joined (the lobby holds `workspace:lobby`). `Thread` is keyed by
 * the conversation.
 *
 * THE PANEL'S ANSWER. A chip or a sources row picks the answer the Sources tab
 * lists; the pick is page state and goes when the conversation changes. With
 * nothing picked the tab lists the newest answer whose turn row is known (PM
 * default R-2).
 *
 * HYDRATION. The rows come from a query cache that is restored from
 * localStorage before this boundary hydrates, and the server never has them.
 * So they are read only once `useHydrated()` is true; the first client render
 * is the server's, with the panel docked and no date line.
 *
 * The stream area carries what it is doing as data attributes, for a walk or a
 * spec to read: `data-topic`, `data-channel`, `data-channel-detail` and
 * `data-request-id` (the open request, when there is one).
 */

import { useState, type ReactNode } from 'react';
import { useRouter, useSearchParams } from 'next/navigation';
import { PopoutShell } from '@/components/popout/PopoutShell';
import { ConversationList } from '@/components/workspace/ConversationList';
import { Lobby } from '@/components/workspace/Lobby';
import { SidePanel, SidePanelSheet } from '@/components/workspace/SidePanel';
import { Thread } from '@/components/workspace/ThreadView';
import {
  CONVERSATION_PARAM,
  PANEL_PARAM,
  conversationHref,
  parsePanelTab,
  type PanelTab,
} from '@/components/workspace/route';
import { useConversation, type Conversation } from '@/components/workspace/use-conversation';
import { courseToday } from '@/lib/course-dimension';
import { WORKSPACE_STATUS_REFETCH_MS, parseConversationId } from '@/lib/queries.workspace';
import { useHydrated } from '@/lib/use-hydrated';
import { useNow } from '@/lib/use-now';
import type { WorkspaceStreamView } from '@/lib/use-workspace-stream';
import { todayWords } from '@/lib/workspace-examples';
import { CONVERSATIONS_HEADING, SHOW_PANEL_LABEL, todayLine } from '@/lib/workspace-labels';
import { panelDocks, usePaneWidth, usePanel, type Panel } from './use-workspace-panel';
import styles from './Workspace.module.css';

/* ---------------------------------------------------------------------------
 * The parts of the screen
 * ------------------------------------------------------------------------ */

/** The column's wrapper: what the channel is doing, as data attributes (see the header). */
function StreamArea(props: { stream: WorkspaceStreamView; openRequestId: number | undefined; children: ReactNode }) {
  const { stream } = props;
  return (
    <div
      className={styles.stream}
      data-workspace-stream
      data-topic={stream.topic}
      data-channel={stream.channel}
      data-channel-detail={stream.channelDetail ?? undefined}
      data-request-id={props.openRequestId}
    >
      {props.children}
    </div>
  );
}

/** "Today is Thursday, October 15, 2026.": the New York date, once hydrated (amendment (g)). */
function DateLine({ now, hydrated }: { now: number; hydrated: boolean }) {
  if (!hydrated) return <span className={styles.today} />;
  const today = courseToday(new Date(now));
  return (
    <p className={styles.today} data-today={today}>
      {todayLine(todayWords(today))}
    </p>
  );
}

/** The top of the column: the rail's button under 720 px, the date, and Show panel while it is folded. */
function ColumnBar(props: { now: number; hydrated: boolean; panel: Panel; onRail: () => void }) {
  return (
    <div className={styles.bar}>
      <span className={styles.railSlot}>
        <button type="button" className={styles.railButton} onClick={props.onRail}>
          {CONVERSATIONS_HEADING}
        </button>
      </span>
      <DateLine now={props.now} hydrated={props.hydrated} />
      {props.panel.tab === null && (
        <button type="button" className={styles.showPanel} onClick={props.panel.show}>
          {SHOW_PANEL_LABEL}
        </button>
      )}
    </div>
  );
}

/** The thread of a selected conversation. */
function ThreadOf(props: { conversationId: string; conversation: Conversation; now: number; panel: Panel }) {
  const { conversation } = props;
  return (
    <Thread
      key={props.conversationId}
      conversationId={props.conversationId}
      requests={conversation.requestRows}
      messages={conversation.messageRows}
      openRequest={conversation.openRequest}
      live={conversation.live}
      markStopped={conversation.stream.markStopped}
      turnRows={conversation.turnRows}
      sources={conversation.sources}
      sourcesError={conversation.sourcesError}
      proposals={conversation.proposals}
      proposalsError={conversation.proposalsError}
      formats={conversation.formats}
      loaded={conversation.loaded}
      readError={conversation.readError}
      now={props.now}
      onOpenSources={props.panel.openSources}
    />
  );
}

function PanelOf(props: { panel: Panel; now: number; sheet: boolean }) {
  const { panel } = props;
  if (panel.tab === null) return null;
  const shared = {
    tab: panel.tab,
    sourcesRequestId: panel.requestId,
    sourcesOrd: panel.ord,
    sourcesBlocks: panel.blocks,
    now: props.now,
    onTab: panel.open,
    onHide: panel.hide,
  };
  if (props.sheet) return <SidePanelSheet {...shared} />;
  return (
    <aside className={styles.panelTrack}>
      <SidePanel {...shared} />
    </aside>
  );
}

export function Workspace() {
  const searchParams = useSearchParams();
  const router = useRouter();
  const conversationId = parseConversationId(searchParams.get(CONVERSATION_PARAM));
  const hydrated = useHydrated();
  const now = useNow(WORKSPACE_STATUS_REFETCH_MS);
  const conversation = useConversation(conversationId, hydrated);
  const panel = usePanel(conversationId, parsePanelTab(searchParams.get(PANEL_PARAM)), conversation);
  // Docked or a sheet, by the content pane's width (round 2, W-3).
  const [root, setRoot] = useState<HTMLDivElement | null>(null);
  const sheet = !panelDocks(usePaneWidth(root));
  // The rail's sheet belongs to the route it was opened on: a pick closes it.
  const route = searchParams.toString();
  const [railOpenOn, setRailOpenOn] = useState<string | null>(null);
  const openRequestId = conversation.stream.stopped ? undefined : conversation.openRequest?.id;
  const list = (
    <ConversationList
      selectedId={conversationId}
      now={now}
      onArchivedSelected={() => router.replace(conversationHref(null))}
    />
  );

  return (
    <>
      <div
        ref={setRoot}
        className={styles.workspace}
        data-panel-docked={panel.tab !== null && !sheet ? '' : undefined}
      >
        <div className={styles.rail}>{list}</div>
        <div className={styles.pageColumn}>
          <ColumnBar now={now} hydrated={hydrated} panel={panel} onRail={() => setRailOpenOn(route)} />
          <StreamArea stream={conversation.stream} openRequestId={openRequestId}>
            {conversationId === null ? (
              <Lobby now={now} onCreated={(id) => router.replace(conversationHref(id))} />
            ) : (
              <ThreadOf conversationId={conversationId} conversation={conversation} now={now} panel={panel} />
            )}
          </StreamArea>
        </div>
        {!sheet && <PanelOf panel={panel} now={now} sheet={false} />}
      </div>
      {sheet && <PanelOf panel={panel} now={now} sheet />}
      {railOpenOn === route && (
        <div className={styles.railSheet}>
          <PopoutShell label={CONVERSATIONS_HEADING} onClose={() => setRailOpenOn(null)}>
            {list}
          </PopoutShell>
        </div>
      )}
    </>
  );
}
