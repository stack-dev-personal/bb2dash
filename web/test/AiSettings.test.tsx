/**
 * Phase 30: the AI provider screen from props. The modes the plan allows are the only choices; byok is
 * not pickable without a working key; a saved key shows its last four characters and never more; the
 * key field is a password field that empties once the key is stored; the month's spend is shown.
 */

import { fireEvent, render, screen, waitFor } from '@testing-library/react';
import { describe, expect, it, vi } from 'vitest';
import { AiSettingsView, type AiSettingsViewProps } from '@/components/settings/AiSettings';
import { normalizeAiSettings } from '@/lib/ai-settings';

const settings = normalizeAiSettings({
  mode: 'app_key',
  chosen_mode: null,
  modes: ['byok', 'app_key'],
  model_tiers: ['haiku', 'sonnet'],
  cap_usd_micros: 2000000,
  plan_known: true,
  key: null,
  month: '2026-12',
  usage: { cost_usd_micros: 500000, app_key_cost_usd_micros: 500000, byok_cost_usd_micros: 0, input_tokens: 1200, output_tokens: 300, calls: 3 },
})!;

function renderView(overrides: Partial<AiSettingsViewProps> = {}) {
  const props: AiSettingsViewProps = {
    settings,
    onPickMode: vi.fn(),
    pickingMode: null,
    pickError: null,
    onSaveKey: vi.fn(async () => undefined),
    savingKey: false,
    saveError: null,
    onRevokeKey: vi.fn(),
    revokingKey: false,
    revokeError: null,
    now: new Date('2026-12-10T12:00:00Z'),
    ...overrides,
  };
  render(<AiSettingsView {...props} />);
  return props;
}

describe('AiSettingsView', () => {
  it('offers only the plan modes, with byok locked until a key works', () => {
    renderView();
    const radios = screen.getAllByRole('radio');
    expect(radios).toHaveLength(2);
    expect(screen.getByRole('radio', { name: /Your own Anthropic API key/ })).toBeDisabled();
    expect(screen.getByRole('radio', { name: /Included with your plan/ })).toBeChecked();
    expect(screen.queryByText(/Operator/)).toBeNull();
    expect(screen.getByText(/the default applies: Included with your plan/)).toBeInTheDocument();
  });

  it('picks a mode', () => {
    const props = renderView({ settings: { ...settings, key: { status: 'valid', hint: 'a1B2', createdAt: null, verifiedAt: null, lastUsedAt: null } } });
    fireEvent.click(screen.getByRole('radio', { name: /Your own Anthropic API key/ }));
    expect(props.onPickMode).toHaveBeenCalledWith('byok');
  });

  it('shows a saved key as its last four characters and its status', () => {
    renderView({ settings: { ...settings, key: { status: 'invalid', hint: 'a1B2', createdAt: null, verifiedAt: null, lastUsedAt: '2026-12-10T11:00:00Z' } } });
    expect(screen.getByText('sk-ant-…a1B2')).toBeInTheDocument();
    expect(screen.getByText('Rejected by Anthropic')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: 'Remove key' })).toBeEnabled();
  });

  it('sends the key from a password field and empties it once stored', async () => {
    const props = renderView();
    const field = screen.getByLabelText('Paste your key') as HTMLInputElement;
    expect(field.type).toBe('password');
    expect(field.autocomplete).toBe('off');
    const key = `sk-ant-api03-${'k'.repeat(40)}`;
    fireEvent.change(field, { target: { value: key } });
    fireEvent.click(screen.getByRole('button', { name: 'Save key' }));
    await waitFor(() => expect(props.onSaveKey).toHaveBeenCalledWith(key));
    await waitFor(() => expect(field.value).toBe(''));
  });

  it('refuses an obvious non-key without sending it', () => {
    const props = renderView();
    fireEvent.change(screen.getByLabelText('Paste your key'), { target: { value: 'sk-proj-123' } });
    fireEvent.click(screen.getByRole('button', { name: 'Save key' }));
    expect(props.onSaveKey).not.toHaveBeenCalled();
    expect(screen.getByRole('alert')).toHaveTextContent(/starts with sk-ant-/);
  });

  it('shows the month: calls, tokens, list price and the included share', () => {
    renderView();
    expect(screen.getByText('3 model calls')).toBeInTheDocument();
    expect(screen.getByText('1,200 in, 300 out')).toBeInTheDocument();
    expect(screen.getByText('$0.50 of $2.00 a month')).toBeInTheDocument();
    expect(screen.getByLabelText('Included AI used this month')).toHaveValue(0.25);
    expect(screen.getByText('Haiku, Sonnet')).toBeInTheDocument();
  });

  it('names model tiers only beside included AI: a plan without it says nothing that would limit your own key', () => {
    renderView({ settings: { ...settings, modes: ['byok'], mode: 'byok', modelTiers: [], capMicros: 0 } });
    expect(screen.queryByText('Models included AI covers')).not.toBeInTheDocument();
    expect(screen.queryByText('none')).not.toBeInTheDocument();
  });

  it('offers the operator subscription only when the view lists it', () => {
    renderView({ settings: { ...settings, modes: ['byok', 'app_key', 'subscription_cli'], mode: 'subscription_cli' } });
    expect(screen.getByRole('radio', { name: /Operator's Claude subscription/ })).toBeChecked();
  });
});
