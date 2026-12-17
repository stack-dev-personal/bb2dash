/**
 * The assistant bubble (Phase 33, brief 133), read off the mounted component
 * over the fake client in `workspace-harness.tsx`, with the real message
 * column, sources list and service line: the bubble is a second screen of the
 * Workspace assistant, so what it sends and reads is the Workspace's.
 *
 *   * closed, it reads nothing and holds no channel; it is not on `/workspace`;
 *   * open, it shows the welcome, the suggested tasks from the reader's own
 *     upcoming work, and the box with the caret in it;
 *   * a typed question is `workspace_ask_with` into a new conversation with the
 *     page's default options, the conversation is remembered, and the answer
 *     arrives live and then as the stored row;
 *   * a suggestion sends its own question, course and depth; the one that ends
 *     "in Workspace" asks into a new conversation and opens the page on it;
 *   * Stop cancels the open request; New chat lets go of the conversation;
 *   * a remembered conversation that is gone is dropped, and a question into a
 *     conversation the database no longer has is asked once more into a new one;
 *   * a refusal is said under the box in its own sentence;
 *   * the sources row swaps the chat for that answer's sources, and Back and
 *     Escape bring the chat back; Escape on the chat closes the panel and hands
 *     focus to the round button;
 *   * a failed channel still shows the finished answer's sources (the rows are
 *     read again when the request closes).
 */

import { QueryClientProvider } from '@tanstack/react-query';
import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { newQueryClient } from './hydration-harness';
import { NEW_CONVERSATION, NEW_REQUEST, fake, joined, openTopics, resetFake, settle, type Row } from './workspace-harness';

const route = vi.hoisted(() => ({ pathname: '/' }));

vi.mock('@/lib/supabase/client', async () =>
  (await import('./workspace-harness')).supabaseClientMock(),
);
vi.mock('next/navigation', async () => ({
  ...(await import('./workspace-harness')).navigationMock(),
  usePathname: () => route.pathname,
}));

const labels = await import('@/lib/assistant-labels');
const pageLabels = await import('@/lib/workspace-labels');
const { ASSISTANT_STORAGE_PREFIX, resetAssistantStore } = await import('@/lib/assistant-store');
const { courseToday } = await import('@/lib/course-dimension');
const { workspaceKeys } = await import('@/lib/queries.workspace');
const { DEFAULT_ASK_OPTIONS } = await import('@/lib/queries.workspace-ask');
const { AssistantBubble } = await import('@/components/assistant/AssistantBubble');

const ME = '11111111-1111-4111-8111-111111111111';
const STORAGE_KEY = `${ASSISTANT_STORAGE_PREFIX}${ME}`;
const A = '6f1c2a54-9b1e-4c0d-8a55-0d2f3b7c9e11';
const QUESTION = 'c9a7d3e2-55aa-4f10-b1d2-7e8f9a0b1c2d';
const ANSWER = 'a7c1d2e3-55aa-4f10-b1d2-7e8f9a0b1c2d';
const NEW_QUESTION = 'b8d2e3f4-66bb-4a21-92e3-8f9a0b1c2d3e';

/** A New York date `days` after today, by the calendar. */
function dayFromToday(days: number): string {
  const today = courseToday(new Date());
  return new Date(Date.parse(`${today}T12:00:00Z`) + days * 86_400_000).toISOString().slice(0, 10);
}

function workItem(id: string, title: string, days: number, fields: Row = {}): Row {
  return {
    item_kind: 'assignment',
    item_id: id,
    course_id: 'IST.352',
    title,
    category: 'assignment',
    due_on: dayFromToday(days),
    status: 'not_started',
    in_workload: true,
    undated: false,
    ...fields,
  };
}

const COURSES: Row[] = [
  { display_id: 'IST.352', code: 'IST 352', title: 'Applied Information Security', shell_ids: ['IST.352'] },
  { display_id: 'ECN.304', code: 'ECN 304', title: 'Economics of Social Issues', shell_ids: ['ECN.304'] },
];

/** A heartbeat three seconds old: the service is up. */
const STATUS_UP: Row = { polled_at: new Date().toISOString(), runner: 'workspace@test', open_requests: 0, polled_age_seconds: 3 };

function seedUpcoming(): void {
  fake.state.rows = {
    ...fake.state.rows,
    v_course_display: COURSES,
    v_work_items: [
      workItem('lab', 'Lab 6: Firewall rule audit', 2),
      workItem('quiz', 'Quiz 7', 4, { course_id: 'ECN.304', category: 'quiz' }),
    ],
    v_workspace_status: [STATUS_UP],
  };
}

/** One finished question in conversation A, with two sources. */
function seedDoneConversation(): void {
  fake.state.rows = {
    ...fake.state.rows,
    workspace_conversations: [{ id: A, title: 'What is due?', archived: false, updated_at: null }],
    workspace_messages: [
      { id: QUESTION, conversation_id: A, role: 'user', content: 'What is due?', finished: true },
      {
        id: ANSWER,
        conversation_id: A,
        role: 'assistant',
        request_id: 42,
        tier: 'low',
        content: 'Lab 6 is due first [M70].',
        tool_calls: [],
        finished: true,
        error_code: null,
      },
    ],
    workspace_requests: [{ id: 42, conversation_id: A, user_message_id: QUESTION, state: 'done', error_code: null }],
    workspace_turns: [
      {
        request_id: 42,
        depth: 'quick',
        tier: 'low',
        plan_state: 'none',
        retrieval_state: 'found',
        found_n: 2,
        passages_n: 2,
        memory_n: 0,
        feed_rows: 12,
        attachments: [],
        created_at: '2026-12-17T14:00:00Z',
      },
    ],
    workspace_request_options: [
      { request_id: 42, depth: 'quick', format: 'rich', routine_id: null, course_display_id: null, course_ids: null },
    ],
    workspace_sources: [
      sourceRow(1, { text_id: 70, title: 'Lab 6 handout.pdf', unit_kind: 'page', unit_no: 1 }),
      sourceRow(2, { kind: 'feed', file_id: null, course_id: null, title: 'Planner and grades feed', unit_kind: null, unit_no: null }),
    ],
  };
}

function sourceRow(ord: number, fields: Row): Row {
  return {
    request_id: 42,
    ord,
    kind: 'material',
    origin: 'auto',
    file_id: 7,
    text_id: null,
    document_id: null,
    doc_text_id: null,
    course_id: 'IST.352',
    title: 'file',
    unit_kind: null,
    unit_no: null,
    ...fields,
  };
}

/** The page's cache, kept so a test can do what a poll does: read the requests again. */
let client = newQueryClient();

function mount() {
  client = newQueryClient();
  return render(
    <QueryClientProvider client={client}>
      <AssistantBubble userId={ME} />
    </QueryClientProvider>,
  );
}

function launcher(): HTMLElement {
  const button = document.querySelector('[data-assistant-launcher]');
  if (!(button instanceof HTMLElement)) throw new Error('no launcher');
  return button;
}

function panel(): HTMLElement {
  return screen.getByRole('dialog', { name: labels.ASSISTANT_TITLE });
}

function box(): HTMLTextAreaElement {
  return screen.getByRole('textbox', { name: labels.ASSISTANT_FIELD_LABEL }) as HTMLTextAreaElement;
}

async function openBubble() {
  const view = mount();
  fireEvent.click(launcher());
  await settle();
  return view;
}

function asks(): Row[] {
  return fake.state.rpcCalls.filter((call) => call.fn === 'workspace_ask_with').map((call) => call.args);
}

async function type(text: string): Promise<void> {
  fireEvent.change(box(), { target: { value: text } });
  fireEvent.keyDown(box(), { key: 'Enter' });
  await settle();
}

beforeEach(() => {
  resetFake();
  window.localStorage.clear();
  resetAssistantStore();
  route.pathname = '/';
  seedUpcoming();
});

afterEach(() => {
  window.localStorage.clear();
  resetAssistantStore();
});

describe('closed', () => {
  it('draws the round button and reads nothing: no table, no function, no channel', async () => {
    mount();
    await settle();
    expect(launcher()).toHaveAttribute('aria-expanded', 'false');
    expect(launcher()).toHaveAccessibleName(labels.ASSISTANT_OPEN_LABEL);
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(fake.state.log).toEqual([]);
  });

  it('is not on the Workspace page, open or not', async () => {
    route.pathname = '/workspace';
    const { container } = mount();
    await settle();
    expect(container.querySelector('[data-assistant]')).toBeNull();
    expect(fake.state.log).toEqual([]);
  });
});

describe('open, with no conversation', () => {
  it('shows the welcome, puts the caret in the box and holds the lobby channel alone', async () => {
    await openBubble();
    expect(launcher()).toHaveAttribute('aria-expanded', 'true');
    expect(launcher()).toHaveAttribute('aria-controls', panel().id);
    expect(within(panel()).getByText(labels.ASSISTANT_WELCOME_LINE)).toBeInTheDocument();
    expect(box()).toHaveFocus();
    await joined('workspace:lobby');
    expect(openTopics()).toEqual(['workspace:lobby']);
    // No conversation: New chat has nothing to leave, and the link goes to the lobby.
    expect(within(panel()).queryByRole('button', { name: labels.ASSISTANT_NEW_CHAT_LABEL })).toBeNull();
    expect(within(panel()).getByRole('link', { name: labels.ASSISTANT_WORKSPACE_LABEL })).toHaveAttribute(
      'href',
      '/workspace',
    );
  });

  it('suggests from the reader\'s own upcoming work', async () => {
    await openBubble();
    const list = await screen.findByRole('list', { name: labels.ASSISTANT_SUGGESTIONS_LABEL });
    await waitFor(() => expect(within(list).getAllByRole('button')).toHaveLength(3));
    expect(within(list).getAllByRole('button').map((button) => button.textContent)).toEqual([
      labels.UPCOMING_SUGGESTION_LABEL,
      'Materials for IST 352: Lab 6: Firewall rule audit',
      'Work on ECN 304: Quiz 7 in Workspace',
    ]);
  });

  it('with nothing due, suggests the planner question alone', async () => {
    fake.state.rows = { ...fake.state.rows, v_work_items: [] };
    await openBubble();
    const list = screen.getByRole('list', { name: labels.ASSISTANT_SUGGESTIONS_LABEL });
    expect(within(list).getAllByRole('button').map((button) => button.textContent)).toEqual([
      labels.UPCOMING_SUGGESTION_LABEL,
    ]);
  });

  it('says so when the upcoming work could not be read, and still offers the planner question', async () => {
    fake.state.readErrors = { v_work_items: { code: '42501', message: 'permission denied' } };
    await openBubble();
    expect(await screen.findByText(labels.suggestionsProblemLine('permission denied'))).toBeInTheDocument();
    expect(screen.getByRole('button', { name: labels.UPCOMING_SUGGESTION_LABEL })).toBeEnabled();
  });

  it('sends nothing for an empty box', async () => {
    await openBubble();
    expect(screen.getByRole('button', { name: pageLabels.ASK_LABEL })).toBeDisabled();
    fireEvent.keyDown(box(), { key: 'Enter' });
    await settle();
    expect(asks()).toEqual([]);
  });
});

describe('a typed question', () => {
  it('is a Workspace question into a new conversation, which the bubble then remembers', async () => {
    await openBubble();
    await type('When is Lab 6 due?');

    expect(asks()).toEqual([
      { p_conversation_id: null, p_text: 'When is Lab 6 due?', p_options: { ...DEFAULT_ASK_OPTIONS, files: [], uploads: [] } },
    ]);
    expect(window.localStorage.getItem(STORAGE_KEY)).toBe(NEW_CONVERSATION);
    expect(panel()).toHaveAttribute('data-conversation', NEW_CONVERSATION);
    expect(box().value).toBe('');
    // The box was not remounted by its own first question: the caret is still in it.
    expect(box()).toHaveFocus();
    expect(await within(panel()).findByText('When is Lab 6 due?')).toBeInTheDocument();
    // The bubble left the lobby's channel for the conversation's, and holds one.
    await joined(`workspace:${NEW_CONVERSATION}`);
    await waitFor(() => expect(openTopics()).toEqual([`workspace:${NEW_CONVERSATION}`]));
    expect(fake.state.maxOpen).toBe(1);
    expect(within(panel()).getByRole('link', { name: labels.ASSISTANT_OPEN_IN_WORKSPACE_LABEL })).toHaveAttribute(
      'href',
      `/workspace?c=${NEW_CONVERSATION}`,
    );
  });

  it('shows the answer live, then as the stored row', async () => {
    await openBubble();
    await type('When is Lab 6 due?');
    const channel = await joined(`workspace:${NEW_CONVERSATION}`);
    act(() => channel.status('SUBSCRIBED'));

    act(() => channel.emit('delta', { request_id: NEW_REQUEST, seq: 1, delta: 'Lab 6 is due ' }));
    act(() => channel.emit('delta', { request_id: NEW_REQUEST, seq: 2, delta: 'on Saturday.' }));
    expect(await within(panel()).findByText('Lab 6 is due on Saturday.')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: pageLabels.STOP_LABEL })).toBeEnabled();

    fake.state.rows = {
      ...fake.state.rows,
      workspace_requests: fake.state.rows.workspace_requests.map((row) => ({ ...row, state: 'done' })),
      workspace_messages: [
        ...fake.state.rows.workspace_messages,
        {
          id: ANSWER,
          conversation_id: NEW_CONVERSATION,
          role: 'assistant',
          request_id: NEW_REQUEST,
          tier: 'low',
          content: 'Lab 6 is due on Saturday, December 19.',
          tool_calls: [],
          finished: true,
          error_code: null,
        },
      ],
    };
    act(() => channel.emit('done', { request_id: NEW_REQUEST, message_id: ANSWER, state: 'done' }));
    expect(await within(panel()).findByText('Lab 6 is due on Saturday, December 19.')).toBeInTheDocument();
    await waitFor(() => expect(screen.getByRole('button', { name: pageLabels.ASK_LABEL })).toBeInTheDocument());
  });

  it('a follow-up goes into the same conversation', async () => {
    seedDoneConversation();
    window.localStorage.setItem(STORAGE_KEY, A);
    await openBubble();
    await within(panel()).findByText('What is due?');
    await type('And after that?');
    expect(asks()).toHaveLength(1);
    expect(asks()[0]).toMatchObject({ p_conversation_id: A, p_text: 'And after that?' });
  });

  it('says a refusal under the box in its own sentence, and clears it on the next keystroke', async () => {
    await openBubble();
    fake.state.rpc.workspace_ask_with = () => ({ data: null, error: { code: '23505', message: 'duplicate key value' } });
    await type('Hello?');
    const problem = await waitFor(() => {
      const line = document.querySelector('[data-assistant-problem]');
      if (!(line instanceof HTMLElement)) throw new Error('no problem line');
      return line;
    });
    expect(problem.textContent).toBe(pageLabels.REFUSAL_STILL_ANSWERING);
    expect(box().value).toBe('Hello?');
    fireEvent.change(box(), { target: { value: 'Hello again?' } });
    expect(document.querySelector('[data-assistant-problem]')).toBeNull();
  });

  it('Shift+Enter is a new line and sends nothing', async () => {
    await openBubble();
    fireEvent.change(box(), { target: { value: 'one' } });
    fireEvent.keyDown(box(), { key: 'Enter', shiftKey: true });
    await settle();
    expect(asks()).toEqual([]);
  });
});

describe('a suggested task', () => {
  it('sends its own question, inside its course and at its depth', async () => {
    await openBubble();
    fireEvent.click(await screen.findByRole('button', { name: 'Materials for IST 352: Lab 6: Firewall rule audit' }));
    await settle();
    expect(asks()).toHaveLength(1);
    expect(asks()[0]).toMatchObject({
      p_conversation_id: null,
      p_options: { course: 'IST.352', depth: 'standard', format: 'rich', routine: null },
    });
    expect(String(asks()[0].p_text)).toMatch(/^Pull up every course file and reading I need for IST 352's "Lab 6: Firewall rule audit"/);
    expect(panel()).toHaveAttribute('data-conversation', NEW_CONVERSATION);
  });

  it('takes no press while a question is being answered', async () => {
    await openBubble();
    fireEvent.click(screen.getByRole('button', { name: labels.UPCOMING_SUGGESTION_LABEL }));
    await settle();
    await waitFor(() => expect(screen.getByRole('button', { name: pageLabels.STOP_LABEL })).toBeInTheDocument());
    expect(screen.getByRole('button', { name: labels.UPCOMING_SUGGESTION_LABEL })).toBeDisabled();
    expect(asks()).toHaveLength(1);
    expect(asks()[0]).toMatchObject({ p_text: labels.UPCOMING_SUGGESTION_PROMPT, p_options: { depth: 'quick', course: null } });
  });

  it('"in Workspace" asks into a new conversation and opens the page on it, leaving the bubble\'s chat alone', async () => {
    seedDoneConversation();
    window.localStorage.setItem(STORAGE_KEY, A);
    await openBubble();
    fireEvent.click(await screen.findByRole('button', { name: 'Work on ECN 304: Quiz 7 in Workspace' }));
    await settle();

    expect(asks()).toHaveLength(1);
    expect(asks()[0]).toMatchObject({ p_conversation_id: null, p_options: { course: 'ECN.304', depth: 'auto' } });
    expect(fake.state.router.push).toHaveBeenCalledWith(`/workspace?c=${NEW_CONVERSATION}`);
    // The bubble closed for the hop and still remembers its own chat.
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(window.localStorage.getItem(STORAGE_KEY)).toBe(A);
  });
});

describe('Stop and New chat', () => {
  it('Stop cancels the open request', async () => {
    await openBubble();
    await type('A long one');
    fireEvent.click(await screen.findByRole('button', { name: pageLabels.STOP_LABEL }));
    await settle();
    expect(fake.state.rpcCalls.filter((call) => call.fn === 'workspace_cancel').map((call) => call.args)).toEqual([
      { p_request_id: NEW_REQUEST },
    ]);
    await waitFor(() => expect(screen.getByRole('button', { name: pageLabels.ASK_LABEL })).toBeInTheDocument());
  });

  it('New chat lets go of the conversation and gives the box the caret', async () => {
    seedDoneConversation();
    window.localStorage.setItem(STORAGE_KEY, A);
    await openBubble();
    await within(panel()).findByText('What is due?');
    fireEvent.click(within(panel()).getByRole('button', { name: labels.ASSISTANT_NEW_CHAT_LABEL }));
    await settle();
    expect(window.localStorage.getItem(STORAGE_KEY)).toBeNull();
    expect(panel()).not.toHaveAttribute('data-conversation');
    expect(within(panel()).getByText(labels.ASSISTANT_WELCOME_LINE)).toBeInTheDocument();
    expect(within(panel()).queryByText('What is due?')).toBeNull();
    expect(box()).toHaveFocus();
  });
});

describe('a conversation that is gone', () => {
  it('a remembered id with no rows is dropped, and the chat is empty', async () => {
    window.localStorage.setItem(STORAGE_KEY, A);
    await openBubble();
    await waitFor(() => expect(window.localStorage.getItem(STORAGE_KEY)).toBeNull());
    expect(within(panel()).getByText(labels.ASSISTANT_WELCOME_LINE)).toBeInTheDocument();
    expect(within(panel()).queryByText(pageLabels.COLUMN_NOT_FOUND_LINE)).toBeNull();
  });

  it('a question the database refuses for a missing conversation is asked once more into a new one', async () => {
    seedDoneConversation();
    window.localStorage.setItem(STORAGE_KEY, A);
    await openBubble();
    await within(panel()).findByText('What is due?');
    // The conversation's row went (another device archived it away): the database refuses the id with
    // 23503, and a question into no conversation is answered as `workspace_ask_with` answers it.
    fake.state.rpc.workspace_ask_with = (args) => {
      if (args.p_conversation_id !== null) {
        return { data: null, error: { code: '23503', message: 'violates foreign key constraint' } };
      }
      fake.state.rows = {
        ...fake.state.rows,
        workspace_messages: [
          ...fake.state.rows.workspace_messages,
          { id: NEW_QUESTION, conversation_id: NEW_CONVERSATION, role: 'user', content: args.p_text, finished: true },
        ],
        workspace_requests: [
          ...fake.state.rows.workspace_requests,
          { id: NEW_REQUEST, conversation_id: NEW_CONVERSATION, user_message_id: NEW_QUESTION, state: 'queued' },
        ],
      };
      return { data: { conversation_id: NEW_CONVERSATION, message_id: NEW_QUESTION, request_id: NEW_REQUEST }, error: null };
    };
    await type('Still there?');
    expect(asks().map((args) => args.p_conversation_id)).toEqual([A, null]);
    expect(window.localStorage.getItem(STORAGE_KEY)).toBe(NEW_CONVERSATION);
    expect(document.querySelector('[data-assistant-problem]')).toBeNull();
    expect(await within(panel()).findByText('Still there?')).toBeInTheDocument();
    expect(within(panel()).queryByText('What is due?')).toBeNull();
  });
});

describe('sources', () => {
  it('the sources row swaps the chat for that answer\'s sources; Back and Escape bring the chat back', async () => {
    seedDoneConversation();
    window.localStorage.setItem(STORAGE_KEY, A);
    await openBubble();
    fireEvent.click(await within(panel()).findByRole('button', { name: pageLabels.sourcesCountLine(2) }));

    const view = await waitFor(() => {
      const found = panel().querySelector('[data-assistant-sources]');
      if (!(found instanceof HTMLElement)) throw new Error('no sources view');
      return found;
    });
    expect(await within(view).findByText('Lab 6 handout.pdf')).toBeInTheDocument();
    expect(within(view).getByText('Planner and grades feed')).toBeInTheDocument();
    // The chat is kept, not shown: its box is still in the tree, and no reader can reach it.
    expect(panel().querySelector('textarea')?.closest('[hidden]')).not.toBeNull();
    expect(screen.queryByRole('textbox', { name: labels.ASSISTANT_FIELD_LABEL })).toBeNull();

    fireEvent.click(within(view).getByRole('button', { name: new RegExp(labels.ASSISTANT_BACK_LABEL) }));
    expect(panel().querySelector('[data-assistant-sources]')).toBeNull();
    expect(box().closest('[hidden]')).toBeNull();

    // A chip opens the same view; Escape there goes back to the chat, not out of the panel.
    fireEvent.click(within(panel()).getByRole('button', { name: pageLabels.sourceChipLabel(1) }));
    expect(panel().querySelector('[data-assistant-sources]')).not.toBeNull();
    fireEvent.keyDown(panel(), { key: 'Escape' });
    expect(panel().querySelector('[data-assistant-sources]')).toBeNull();
    expect(screen.getByRole('dialog')).toBeInTheDocument();
  });

  it('a finished answer shows its sources even when no broadcast said so', async () => {
    await openBubble();
    await type('What is due?');
    await within(panel()).findByText('What is due?');
    // The channel never joined: no `sources` and no `done` event will arrive.
    fake.state.rows = {
      ...fake.state.rows,
      workspace_requests: fake.state.rows.workspace_requests.map((row) => ({ ...row, state: 'done' })),
      workspace_messages: [
        ...fake.state.rows.workspace_messages,
        {
          id: ANSWER,
          conversation_id: NEW_CONVERSATION,
          role: 'assistant',
          request_id: NEW_REQUEST,
          tier: 'low',
          content: 'Lab 6 is due first.',
          tool_calls: [],
          finished: true,
          error_code: null,
        },
      ],
      workspace_sources: [sourceRow(1, { request_id: NEW_REQUEST, title: 'Lab 6 handout.pdf' })],
    };
    // What the 5 s poll does: the requests are read again, and the open one is seen closed.
    await act(async () => {
      await client.invalidateQueries({ queryKey: workspaceKeys.requests(NEW_CONVERSATION) });
    });
    expect(await within(panel()).findByText('Lab 6 is due first.')).toBeInTheDocument();
    expect(await within(panel()).findByRole('button', { name: pageLabels.sourcesCountLine(1) })).toBeInTheDocument();
  });
});

describe('closing', () => {
  it('Escape on the chat closes the panel and hands focus to the round button', async () => {
    await openBubble();
    fireEvent.keyDown(box(), { key: 'Escape' });
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(launcher()).toHaveFocus();
    expect(launcher()).toHaveAttribute('aria-expanded', 'false');
  });

  it('the header\'s Close and the round button both close it, and the channel is left', async () => {
    await openBubble();
    await joined('workspace:lobby');
    fireEvent.click(within(panel()).getByRole('button', { name: labels.ASSISTANT_CLOSE_LABEL }));
    expect(screen.queryByRole('dialog')).toBeNull();
    await waitFor(() => expect(openTopics()).toEqual([]));

    fireEvent.click(launcher());
    await settle();
    expect(screen.getByRole('dialog')).toBeInTheDocument();
    fireEvent.click(launcher());
    expect(screen.queryByRole('dialog')).toBeNull();
  });

  it('Open in Workspace closes the bubble on the way', async () => {
    seedDoneConversation();
    window.localStorage.setItem(STORAGE_KEY, A);
    await openBubble();
    const link = within(panel()).getByRole('link', { name: labels.ASSISTANT_OPEN_IN_WORKSPACE_LABEL });
    expect(link).toHaveAttribute('href', `/workspace?c=${A}`);
    link.addEventListener('click', (event) => event.preventDefault());
    fireEvent.click(link);
    expect(screen.queryByRole('dialog')).toBeNull();
    expect(window.localStorage.getItem(STORAGE_KEY)).toBe(A);
  });
});

describe('the service line', () => {
  it('says the service is offline under the box when the heartbeat is old', async () => {
    fake.state.rows = {
      ...fake.state.rows,
      v_workspace_status: [{ ...STATUS_UP, polled_age_seconds: 900 }],
    };
    await openBubble();
    expect(await within(panel()).findByText(pageLabels.OFFLINE_LINE)).toBeInTheDocument();
  });
});
