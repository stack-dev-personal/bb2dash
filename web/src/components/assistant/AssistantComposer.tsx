'use client';

/**
 * The bubble's box (Phase 33, brief 133): one text field and one button.
 *
 * The Workspace composer's chips (course, depth, routine, attachments) stay on
 * the page; a question that needs them is one press away ("Open in
 * Workspace"). The keys are the page's: Enter sends, Shift+Enter is a new
 * line, Enter while an input method is composing picks a candidate, and while
 * a request is open Enter sends nothing and the button reads Stop.
 */

import type { KeyboardEvent, Ref } from 'react';
import { ASSISTANT_FIELD_LABEL, ASSISTANT_PLACEHOLDER } from '@/lib/assistant-labels';
import { ASK_LABEL, STOP_LABEL } from '@/lib/workspace-labels';
import styles from './Assistant.module.css';

/** The box's height in lines; it scrolls inside itself past them. */
const BOX_ROWS = 2;

export interface AssistantComposerProps {
  /** The box itself, so its owner can hand it the caret. */
  ref?: Ref<HTMLTextAreaElement>;
  text: string;
  /** A request is open in the conversation: the button reads Stop. */
  requestOpen: boolean;
  /** A question or a Stop is on its way. */
  busy: boolean;
  onChange: (text: string) => void;
  onSubmit: () => void;
  onStop: () => void;
}

export function AssistantComposer({ ref, ...props }: AssistantComposerProps) {
  const { text, requestOpen, busy } = props;
  const nothingToSend = !requestOpen && text.trim() === '';

  function onKeyDown(event: KeyboardEvent<HTMLTextAreaElement>) {
    if (event.key !== 'Enter' || event.shiftKey || event.nativeEvent.isComposing) return;
    event.preventDefault();
    if (requestOpen || busy || nothingToSend) return;
    props.onSubmit();
  }

  return (
    <div className={styles.composer}>
      <textarea
        ref={ref}
        className={styles.box}
        aria-label={ASSISTANT_FIELD_LABEL}
        placeholder={ASSISTANT_PLACEHOLDER}
        rows={BOX_ROWS}
        value={text}
        onChange={(event) => props.onChange(event.target.value)}
        onKeyDown={onKeyDown}
      />
      <button
        type="button"
        className={styles.ask}
        disabled={busy || nothingToSend}
        onClick={() => (requestOpen ? props.onStop() : props.onSubmit())}
      >
        {requestOpen ? STOP_LABEL : ASK_LABEL}
      </button>
    </div>
  );
}
