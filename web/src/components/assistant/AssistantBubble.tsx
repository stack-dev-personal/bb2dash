'use client';

/**
 * The assistant bubble (Phase 33, brief 133): a round button at the bottom
 * left of every screen that opens the assistant's panel over the page, the way
 * a site's support chat does.
 *
 * WHERE IT IS. In the (app) layout, so it is on every signed-in screen and
 * keeps its state from one to the next. NOT on `/workspace`: that page is the
 * assistant at full size, and a tab holds one Workspace channel, the page's
 * (`use-workspace-stream.ts`, "One channel"). Nothing of it is mounted there.
 *
 * NOTHING IS READ WHILE IT IS CLOSED. The panel, and with it every query and
 * the Realtime channel, mounts on the first press and goes with a close.
 *
 * A DIALOG THAT IS NOT MODAL. The page behind stays in use; Escape closes the
 * panel from inside it and hands focus back to the button. It sits under the
 * item popout's backdrop (60) and over the bar's menus (30).
 *
 * The root carries `data-assistant` and, while open, `data-open`.
 */

import { usePathname } from 'next/navigation';
import { useId, useRef } from 'react';
import { Mark } from '@/components/shell/icons';
import { WORKSPACE_PATH } from '@/components/workspace/route';
import { ASSISTANT_CLOSE_LABEL, ASSISTANT_OPEN_LABEL } from '@/lib/assistant-labels';
import { useAssistant } from '@/lib/assistant-store';
import { AssistantPanel } from './AssistantPanel';
import { ChatCircleIcon } from './icons';
import styles from './Assistant.module.css';

/** The Workspace page and anything under it. */
function onWorkspace(pathname: string | null): boolean {
  return pathname === WORKSPACE_PATH || (pathname?.startsWith(`${WORKSPACE_PATH}/`) ?? false);
}

export interface AssistantBubbleProps {
  /** The signed-in account: the bubble's remembered conversation is kept per account. */
  userId: string;
}

export function AssistantBubble({ userId }: AssistantBubbleProps) {
  const pathname = usePathname();
  const assistant = useAssistant(userId);
  const launcher = useRef<HTMLButtonElement>(null);
  const panelId = useId();

  if (onWorkspace(pathname)) return null;

  const { open } = assistant;
  const close = () => {
    assistant.setOpen(false);
    launcher.current?.focus();
  };

  return (
    <div className={styles.host} data-assistant data-open={open ? '' : undefined}>
      {open && (
        <AssistantPanel
          id={panelId}
          conversationId={assistant.conversationId}
          onConversation={assistant.setConversation}
          onClose={close}
          onLeave={() => assistant.setOpen(false)}
        />
      )}
      <button
        ref={launcher}
        type="button"
        className={styles.launcher}
        aria-label={open ? ASSISTANT_CLOSE_LABEL : ASSISTANT_OPEN_LABEL}
        aria-expanded={open}
        aria-controls={open ? panelId : undefined}
        title={open ? ASSISTANT_CLOSE_LABEL : ASSISTANT_OPEN_LABEL}
        data-assistant-launcher
        onClick={() => assistant.setOpen(!open)}
      >
        {open ? <Mark name="close" /> : <ChatCircleIcon />}
      </button>
    </div>
  );
}
