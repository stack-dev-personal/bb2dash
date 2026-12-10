'use client';

/**
 * AI provider settings (Phase 30): how the Workspace assistant's answers are
 * paid for, the user's own Anthropic key, and this month's usage.
 *
 * `AiSettingsView` is the whole screen from props (tests mount it); the
 * default export wires it to the queries. The key field is a password input
 * whose value lives only in this component's state until it is sent to the
 * `ai-key` function, and is cleared once the function has stored it. Nothing
 * on screen ever shows more of a saved key than its last four characters.
 */

import { useId, useState, type FormEvent } from 'react';
import { relativeTime } from '@/lib/queries.sync';
import { useAiSettings, useAiSettingsActions } from '@/lib/queries.ai-settings';
import { queryErrorMessage } from '@/components/shared/QueryState';
import {
  KEY_STATUS_LABEL,
  MODE_DETAIL,
  MODE_LABEL,
  capLine,
  capShare,
  formatUsd,
  keyShapeProblem,
  modeProblem,
  type AiMode,
  type AiSettings,
} from '@/lib/ai-settings';
import shell from '@/app/(app)/Shell.module.css';
import styles from './AiSettings.module.css';

export interface AiSettingsViewProps {
  settings: AiSettings;
  onPickMode: (mode: AiMode) => void;
  pickingMode: AiMode | null;
  pickError: string | null;
  onSaveKey: (key: string) => Promise<unknown>;
  savingKey: boolean;
  saveError: string | null;
  onRevokeKey: () => void;
  revokingKey: boolean;
  revokeError: string | null;
  now?: Date;
}

const TIER_LABEL = { haiku: 'Haiku', sonnet: 'Sonnet', opus: 'Opus' } as const;

export function AiSettingsView(props: AiSettingsViewProps) {
  const { settings: s } = props;
  const problem = modeProblem(s);
  const showKey = s.modes.includes('byok') || s.key !== null;
  const share = capShare(s.usage.appKeyCostMicros, s.capMicros);

  return (
    <div className={styles.screen}>
      <header className={shell.header}>
        <div className={shell.headerText}>
          <span className={shell.kicker}>Account</span>
          <h1 className={shell.title}>AI provider</h1>
        </div>
      </header>

      {problem && (
        <p className={styles.problem} role="status">
          {problem}
        </p>
      )}

      <section className={styles.section} aria-labelledby="ai-mode-heading">
        <h2 id="ai-mode-heading" className={styles.heading}>
          How answers are paid for
        </h2>
        {s.modes.length === 0 ? (
          <p className={styles.note}>Your plan does not include the Workspace assistant.</p>
        ) : (
          <ModeChoice {...props} />
        )}
        {s.chosenMode === null && s.mode !== null && (
          <p className={styles.note}>You have not picked one, so the default applies: {MODE_LABEL[s.mode]}.</p>
        )}
        {props.pickError && (
          <p className={styles.error} role="alert">
            {props.pickError}
          </p>
        )}
      </section>

      {showKey && <KeySection {...props} />}

      <section className={styles.section} aria-labelledby="ai-usage-heading">
        <h2 id="ai-usage-heading" className={styles.heading}>
          This month{s.month ? ` (${s.month}, UTC)` : ''}
        </h2>
        <dl className={styles.facts}>
          <dt>Answers and background work</dt>
          <dd>{s.usage.calls === 1 ? '1 model call' : `${s.usage.calls.toLocaleString('en-US')} model calls`}</dd>
          <dt>Tokens</dt>
          <dd>
            {s.usage.inputTokens.toLocaleString('en-US')} in, {s.usage.outputTokens.toLocaleString('en-US')} out
          </dd>
          <dt>At Anthropic list price</dt>
          <dd>{formatUsd(s.usage.costMicros)}</dd>
          {s.usage.byokCostMicros > 0 && (
            <>
              <dt>Billed to your key</dt>
              <dd>{formatUsd(s.usage.byokCostMicros)}</dd>
            </>
          )}
          {s.modes.includes('app_key') && (
            <>
              <dt>Included AI used</dt>
              <dd>
                {formatUsd(s.usage.appKeyCostMicros)} of {capLine(s.capMicros).toLowerCase()}
              </dd>
              {/* The plan's tiers bound the app's key only; your own key reaches every model. */}
              <dt>Models included AI covers</dt>
              <dd>{s.modelTiers.length ? s.modelTiers.map((t) => TIER_LABEL[t]).join(', ') : 'none'}</dd>
            </>
          )}
        </dl>
        {share !== null && (
          <meter
            className={styles.meter}
            aria-label="Included AI used this month"
            min={0}
            max={1}
            low={0.75}
            high={0.99}
            optimum={0}
            value={share}
          >
            {Math.round(share * 100)}%
          </meter>
        )}
        {!s.planKnown && (
          <p className={styles.note}>Plans come with billing. Until then the default plan applies: your own key only.</p>
        )}
      </section>
    </div>
  );
}

function ModeChoice({ settings: s, onPickMode, pickingMode }: AiSettingsViewProps) {
  const name = useId();
  const current = s.chosenMode ?? s.mode;
  return (
    <fieldset className={styles.choices} disabled={pickingMode !== null}>
      <legend className="sr-only">How answers are paid for</legend>
      {s.modes.map((mode) => {
        const needsKey = mode === 'byok' && s.key?.status !== 'valid';
        return (
          <label key={mode} className={styles.choice} data-checked={current === mode ? '' : undefined}>
            <input
              type="radio"
              name={name}
              value={mode}
              checked={current === mode}
              disabled={needsKey}
              aria-busy={pickingMode === mode}
              onChange={() => onPickMode(mode)}
            />
            <span className={styles.choiceText}>
              <span className={styles.choiceLabel}>{MODE_LABEL[mode]}</span>
              <span className={styles.choiceDetail}>
                {needsKey ? 'Save a working key below to pick this.' : MODE_DETAIL[mode]}
              </span>
            </span>
          </label>
        );
      })}
    </fieldset>
  );
}

function KeySection({ settings: s, onSaveKey, savingKey, saveError, onRevokeKey, revokingKey, revokeError, now }: AiSettingsViewProps) {
  const [value, setValue] = useState('');
  const [shapeError, setShapeError] = useState<string | null>(null);
  const inputId = useId();
  const helpId = useId();

  async function submit(event: FormEvent) {
    event.preventDefault();
    const problem = keyShapeProblem(value);
    setShapeError(problem);
    if (problem) return;
    try {
      await onSaveKey(value);
      setValue('');
    } catch {
      /* saveError carries the reason; the field keeps the key so a typo can be fixed */
    }
  }

  return (
    <section className={styles.section} aria-labelledby="ai-key-heading">
      <h2 id="ai-key-heading" className={styles.heading}>
        Your Anthropic API key
      </h2>
      {s.key ? (
        <div className={styles.keyRow}>
          <span className={styles.keyMask}>sk-ant-…{s.key.hint ?? '····'}</span>
          <span className={styles.keyStatus} data-status={s.key.status}>
            {KEY_STATUS_LABEL[s.key.status]}
          </span>
          <span className={styles.keyMeta}>
            {s.key.lastUsedAt ? `last used ${relativeTime(s.key.lastUsedAt, now)}` : 'not used yet'}
          </span>
          <button type="button" className={styles.buttonQuiet} onClick={onRevokeKey} disabled={revokingKey}>
            {revokingKey ? 'Removing…' : 'Remove key'}
          </button>
        </div>
      ) : (
        <p className={styles.note}>No key saved.</p>
      )}
      {revokeError && (
        <p className={styles.error} role="alert">
          {revokeError}
        </p>
      )}
      <form className={styles.keyForm} onSubmit={submit} noValidate>
        <label htmlFor={inputId} className={styles.fieldLabel}>
          {s.key ? 'Replace it with a new key' : 'Paste your key'}
        </label>
        <div className={styles.fieldRow}>
          <input
            id={inputId}
            className={styles.input}
            type="password"
            autoComplete="off"
            spellCheck={false}
            placeholder="sk-ant-…"
            value={value}
            onChange={(e) => {
              setValue(e.target.value);
              setShapeError(null);
            }}
            aria-describedby={helpId}
            aria-invalid={shapeError !== null || saveError !== null}
          />
          <button type="submit" className={styles.button} disabled={savingKey || value.trim() === ''} aria-busy={savingKey}>
            {savingKey ? 'Checking…' : 'Save key'}
          </button>
        </div>
        <p id={helpId} className={styles.note}>
          Create a key in the Anthropic Console under API keys. We check it with one free call to Anthropic, encrypt it so
          only the assistant’s server can read it, and never show it again.
        </p>
        {(shapeError ?? saveError) && (
          <p className={styles.error} role="alert">
            {shapeError ?? saveError}
          </p>
        )}
      </form>
    </section>
  );
}

const errorText = (error: unknown): string | null => (error ? queryErrorMessage(error) : null);

export default function AiSettingsScreen() {
  const query = useAiSettings();
  const { setMode, saveKey, revokeKey } = useAiSettingsActions();

  if (query.isPending) return <p className={styles.note}>loading…</p>;
  if (query.isError || !query.data) {
    return (
      <p className={styles.error} role="alert">
        Could not load your AI settings: {queryErrorMessage(query.error)}
      </p>
    );
  }
  return (
    <AiSettingsView
      settings={query.data}
      onPickMode={(mode) => setMode.mutate(mode)}
      pickingMode={setMode.isPending ? (setMode.variables ?? null) : null}
      pickError={errorText(setMode.error)}
      onSaveKey={(key) => saveKey.mutateAsync(key)}
      savingKey={saveKey.isPending}
      saveError={errorText(saveKey.error)}
      onRevokeKey={() => revokeKey.mutate()}
      revokingKey={revokeKey.isPending}
      revokeError={errorText(revokeKey.error)}
    />
  );
}
