'use client';

import { useState } from 'react';
import { BlackboardConnect } from './BlackboardConnect';
import { CalendarFeed } from './CalendarFeed';
import styles from './Connections.module.css';

/**
 * The new-user setup, one step at a time (Phase 29, brief 129 §6). Account comes first and is done by the
 * time this page renders (Phase 28's sign-up). Blackboard and Calendar are this phase's; Term and courses
 * (Phase 27), AI provider (Phase 30) and Plan (Phase 31) slot their own panels in here when the sprint's
 * branches meet, and the last step reads the first ingest's progress (Phase 27's per-course runs).
 */

export const STEPS = [
  { id: 'term', label: 'Term and courses' },
  { id: 'blackboard', label: 'Blackboard' },
  { id: 'calendar', label: 'Calendar' },
  { id: 'ai', label: 'AI provider' },
  { id: 'plan', label: 'Plan' },
  { id: 'build', label: 'Building your dashboard' },
] as const;

type StepId = (typeof STEPS)[number]['id'];

const ELSEWHERE: Partial<Record<StepId, string>> = {
  term: 'Pick the term and enter your schedule. This step is the new-semester screen.',
  ai: 'Use the app’s AI, or bring your own API key.',
  plan: 'Choose a plan. No payment is taken.',
  build: 'Your first full sync runs here, course by course, once Blackboard is connected.',
};

export function OnboardingWizard({ initial = 'blackboard' }: { initial?: StepId }) {
  const [step, setStep] = useState<StepId>(initial);
  const index = STEPS.findIndex((s) => s.id === step);

  return (
    <main className={styles.page}>
      <h1 className={styles.heading}>Set up your dashboard</h1>
      <ol className={styles.steps} aria-label="Setup steps">
        {STEPS.map((s) => (
          <li key={s.id} className={s.id === step ? styles.stepCurrent : styles.step} aria-current={s.id === step ? 'step' : undefined}>
            {s.label}
          </li>
        ))}
      </ol>
      {step === 'blackboard' ? <BlackboardConnect /> : null}
      {step === 'calendar' ? <CalendarFeed /> : null}
      {ELSEWHERE[step] ? (
        <section className={styles.panel}>
          <h2 className={styles.heading}>{STEPS[index]?.label}</h2>
          <p className={styles.lede}>{ELSEWHERE[step]}</p>
        </section>
      ) : null}
      <div className={styles.row}>
        <button className={styles.quiet} type="button" disabled={index === 0} onClick={() => setStep(STEPS[index - 1]?.id ?? step)}>
          Back
        </button>
        <button
          className={styles.button}
          type="button"
          disabled={index === STEPS.length - 1}
          onClick={() => setStep(STEPS[index + 1]?.id ?? step)}
        >
          Next
        </button>
      </div>
    </main>
  );
}
