import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import { FirstSync } from '@/components/connections/FirstSync';
import type { SupabaseBrowserClient } from '@/lib/supabase/client';

/** A Supabase stand-in for the step: bb_ingest_request (254) and the account's latest sync row. */
function fakeClient(opts: { refuse?: string; after?: { state: string; result: unknown } }) {
  const calls: string[] = [];
  let row: null | { id: number; state: string; result: unknown } = null;
  const ok = (data: unknown) => Promise.resolve({ data, error: null });
  const client = {
    from: () => ({
      select: () => ({ eq: () => ({ order: () => ({ limit: () => ok(row ? [row] : []) }) }) }),
    }),
    rpc: (fn: string) => {
      calls.push(fn);
      if (opts.refuse) return Promise.resolve({ data: null, error: { message: `bb_ingest_request: ${opts.refuse}`, code: '55000' } });
      row = { id: 9, state: 'queued', result: null };
      if (opts.after) setTimeout(() => { row = { id: 9, ...opts.after! }; }, 0);
      return ok(9);
    },
  };
  return { client: client as unknown as SupabaseBrowserClient, calls };
}

describe('FirstSync', () => {
  it('queues the first sync, follows it, and finishes when it is done', async () => {
    const { client, calls } = fakeClient({ after: { state: 'done', result: { lines: [] } } });
    const onFinish = vi.fn();
    render(<FirstSync client={client} pollMs={10} onFinish={onFinish} onGoTo={() => undefined} />);
    fireEvent.click(await screen.findByRole('button', { name: 'Start the first sync' }));
    await waitFor(() => expect(onFinish).toHaveBeenCalledTimes(1));
    expect(calls).toEqual(['bb_ingest_request']);
    expect(screen.getByRole('status').textContent).toMatch(/ready/);
  });

  it('sends the student back to Blackboard when it is not connected', async () => {
    const { client } = fakeClient({ refuse: 'connect Blackboard first' });
    const onGoTo = vi.fn();
    render(<FirstSync client={client} onFinish={() => undefined} onGoTo={onGoTo} />);
    fireEvent.click(await screen.findByRole('button', { name: 'Start the first sync' }));
    fireEvent.click(await screen.findByRole('button', { name: 'Go to Blackboard' }));
    expect(onGoTo).toHaveBeenCalledWith('blackboard');
  });

  it('a lapsed sign-in says so and offers to sign in again', async () => {
    const { client } = fakeClient({ after: { state: 'failed', result: { error: 'signin_needed', lines: [] } } });
    const onGoTo = vi.fn();
    render(<FirstSync client={client} pollMs={10} onFinish={() => undefined} onGoTo={onGoTo} />);
    fireEvent.click(await screen.findByRole('button', { name: 'Start the first sync' }));
    fireEvent.click(await screen.findByRole('button', { name: 'Sign in again' }));
    expect(onGoTo).toHaveBeenCalledWith('blackboard');
    expect(screen.getByRole('alert').textContent).toMatch(/signed you out/);
  });
});
