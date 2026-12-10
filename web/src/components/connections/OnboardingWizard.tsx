'use client';

import { useRouter } from 'next/navigation';
import { useCallback, useEffect, useState } from 'react';
import { setOnboardingState } from '@/lib/queries.connections';
import { getSupabaseBrowserClient, type SupabaseBrowserClient } from '@/lib/supabase/client';
import { BlackboardConnect } from './BlackboardConnect';
import { CalendarFeed } from './CalendarFeed';
import { FirstSync } from './FirstSync';
import styles from './Connections.module.css';

/**
 * The new-user setup, one step at a time (Phase 29, brief 129 §6). Account comes first and is done by the
 * time this page renders (Phase 28's sign-up). Blackboard and Calendar are this phase's; Term and courses
 * (Phase 27), AI provider (Phase 30) and Plan (Phase 31) slot their own panels in here when the sprint's
 * branches meet. The last step queues the first sync and follows it (254).
 *
 * First run: Today sends an account whose profiles.onboarding_state is not 'complete' here (lib/onboarding.ts).
 * Opening the wizard marks it 'in_progress'; a finished first sync, or "Skip setup", marks it 'complete'.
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
};

export interface OnboardingWizardProps {
  initial?: StepId;
  client?: SupabaseBrowserClient;
}

export function OnboardingWizard({ initial = 'blackboard', client }: OnboardingWizardProps) {
  const sb = client ?? getSupabaseBrowserClient();
  const router = useRouter();
  const [step, setStep] = useState<StepId>(initial);
  const index = STEPS.findIndex((s) => s.id === step);

  useEffect(() => {
    // Best effort: a missing profiles table (before the tenancy cut-over) is not the student's problem.
    setOnboardingState(sb, 'in_progress').catch(() => undefined);
  }, [sb]);

  const finish = useCallback(() => {
    void setOnboardingState(sb, 'complete')
      .catch(() => undefined)
      .then(() => {
        router.replace('/');
        router.refresh();
      });
  }, [sb, router]);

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
      {step === 'build' ? <FirstSync client={sb} onFinish={finish} onGoTo={(id) => setStep(id)} /> : null}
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
        {index < STEPS.length - 1 ? (
          <button className={styles.button} type="button" onClick={() => setStep(STEPS[index + 1]?.id ?? step)}>
            Next
          </button>
        ) : null}
        <button className={styles.quiet} type="button" onClick={finish}>
          Skip setup
        </button>
      </div>
    </main>
  );
}
