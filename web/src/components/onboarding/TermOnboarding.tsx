'use client';

/**
 * /onboarding — terms and the courses entered ahead of Blackboard (Phase 27, migration 230).
 *
 * A sync adds a new term and its courses by itself from Blackboard's course list (232); its dates are
 * marked estimated. Three parts. The terms bb2dash knows, each with its courses: an expected course reads "Waiting
 * for Blackboard" until a sync binds its shell, then "On Blackboard"; a shell Blackboard lists but
 * does not open yet reads "Locked on Blackboard" (231), which not every term passes through. A planned term can be made the
 * active one, which archives the term before it (asked twice, since an archived term cannot be made
 * active again here). And a form for the next term: its name, code and dates, and its courses, read
 * from a pasted MySlice schedule or typed row by row; every row is editable before it is saved.
 *
 * Writes go through the four functions 230 adds, never a table write, so the database checks every
 * value again. Until 230 is applied the page says so and offers nothing to press.
 *
 * Phase 32 (migration 280): an archived term's card says where it stands (wrapping up, ready to
 * seal, sealed) and links to the Archive, where its grades are; the active term can be ended with no
 * successor ("End this term"). Both appear only once 280 is applied.
 */

import Link from 'next/link';
import { useMemo, useState, type FormEvent } from 'react';

import { useArchiveTerm, useMyTerms } from '@/lib/queries.archive';
import { ARCHIVE_STATE_LABEL, type ArchiveTerm } from '@/lib/term-archive';

import {
  useActivateTerm,
  useSaveTermAndCourses,
  useTermCourses,
  useTerms,
  useWithdrawCourse,
  type NewCourse,
  type Term,
  type TermCourse,
} from '@/lib/queries.terms';
import { parseSchedule, termCodeFor, type CourseKind } from '@/lib/schedule-parse';
import tokens from '@/styles/tokens.module.css';
import styles from './TermOnboarding.module.css';

const KINDS: readonly CourseKind[] = ['lecture', 'recitation', 'lab', 'seminar', 'internship'];
const STATUS_LABEL: Record<Term['status'], string> = { planned: 'Planned', active: 'Active', archived: 'Archived' };

interface Row extends NewCourse {
  key: number;
}

let nextKey = 1;
function blankRow(): Row {
  return { key: nextKey++, subject: '', number: '', section: '', title: '', kind: 'lecture', credits: null, location: null, schedule: null };
}

/** A row the database would refuse, named in words; null when it looks right. */
export function rowProblem(r: NewCourse): string | null {
  if (!/^[A-Z]{2,4}$/.test(r.subject.trim().toUpperCase())) return 'subject like IST';
  if (!/^\d{3}[A-Z]?$/.test(r.number.trim().toUpperCase())) return 'number like 445';
  if (!/^[A-Z0-9]{1,6}$/.test(r.section.trim().toUpperCase())) return 'section like M001';
  if (r.title.trim() === '' || r.title.trim().length > 120) return 'a title';
  if (r.schedule !== null && r.schedule.length > 200) return 'a shorter meeting line';
  return null;
}

/** The status line of one course: where it stands on Blackboard (230, 231). */
export function courseStatus(c: Pick<TermCourse, 'provisioning' | 'bbAccess'>): string {
  if (c.provisioning === 'expected') return 'Waiting for Blackboard';
  return c.bbAccess === 'locked' ? 'Locked on Blackboard' : 'On Blackboard';
}

export function TermOnboarding() {
  const terms = useTerms();
  const archive = useMyTerms();

  if (terms.isPending) return <p className={styles.state}>Loading terms…</p>;
  if (terms.isError) {
    return (
      <p className={styles.state} role="alert">
        Could not load terms: {terms.error.message}
      </p>
    );
  }
  if (terms.data.notMigrated) {
    return (
      <p className={styles.notice} role="status">
        This screen needs migration 230 (terms and expected courses), which is not applied to the database yet.
        Nothing here can be saved until it is.
      </p>
    );
  }

  const list = terms.data.terms;
  // Phase 32: the archive state of each term, and whether 280's functions exist to be called.
  const archiveTerms = archive.data?.notMigrated === false ? archive.data.terms : null;
  return (
    <div className={styles.screen}>
      <section aria-labelledby="terms-heading" className={styles.section}>
        <h2 id="terms-heading" className={styles.h2}>
          Terms
        </h2>
        {list.length === 0 && <p className={styles.state}>No term yet.</p>}
        {list.map((term) => (
          <TermCard
            key={term.id}
            term={term}
            activeName={list.find((t) => t.status === 'active')?.name ?? null}
            archive={archiveTerms?.find((t) => t.id === term.id) ?? null}
            canEnd={archiveTerms !== null}
          />
        ))}
      </section>

      <NewTermForm known={list} />
    </div>
  );
}

function TermCard({
  term,
  activeName,
  archive,
  canEnd,
}: {
  term: Term;
  activeName: string | null;
  /** This term as the Archive reads it (280), or null before 280 or while that read is in flight. */
  archive: ArchiveTerm | null;
  /** 280 is applied, so `archive_term` exists. */
  canEnd: boolean;
}) {
  const courses = useTermCourses(term.id);
  const activate = useActivateTerm();
  const withdraw = useWithdrawCourse();
  const end = useArchiveTerm();
  const [confirming, setConfirming] = useState(false);
  const [ending, setEnding] = useState(false);
  const label = archive?.archiveState ? ARCHIVE_STATE_LABEL[archive.archiveState] : STATUS_LABEL[term.status];

  return (
    <article className={styles.card} aria-label={term.name}>
      <header className={styles.cardHead}>
        <div>
          <h3 className={styles.h3}>{term.name}</h3>
          <span className={styles.sub}>
            {term.startDate} to {term.endDate}
            {term.datesEstimated ? ' (estimated: found on Blackboard)' : ''}
          </span>
        </div>
        <span className={term.status === 'active' ? tokens.tagAccent : tokens.tagNeutral}>{label}</span>
      </header>

      {courses.isPending && <p className={styles.state}>Loading courses…</p>}
      {courses.isError && (
        <p className={styles.state} role="alert">
          Could not load courses: {courses.error.message}
        </p>
      )}
      {courses.isSuccess && courses.data.length === 0 && <p className={styles.state}>No course entered for this term.</p>}
      {courses.isSuccess && courses.data.length > 0 && (
        <ul className={styles.courseList}>
          {courses.data.map((c) => (
            <li key={c.id} className={styles.courseRow}>
              <span className={styles.code}>
                {c.subject} {c.number} {c.section}
              </span>
              <span className={styles.title}>{c.title}</span>
              <span className={styles.sub}>{c.scheduleText ?? ''}</span>
              <span className={courseStatus(c) === 'On Blackboard' ? styles.bound : styles.waiting}>
                {courseStatus(c)}
              </span>
              {c.provisioning === 'expected' && (
                <button
                  type="button"
                  className={tokens.btnGhost}
                  disabled={withdraw.isPending}
                  onClick={() => withdraw.mutate(c.id)}
                  aria-label={`Remove ${c.subject} ${c.number} ${c.section}`}
                >
                  Remove
                </button>
              )}
            </li>
          ))}
        </ul>
      )}

      {term.status === 'planned' && !confirming && (
        <button type="button" className={tokens.btnSecondary} onClick={() => setConfirming(true)}>
          Make {term.name} the active term
        </button>
      )}
      {term.status === 'planned' && confirming && (
        <div className={styles.confirm} role="group" aria-label="Confirm the rollover">
          <p className={styles.sub}>
            {activeName
              ? canEnd
                ? `${activeName} moves to the Archive: it stays readable and searchable, it keeps syncing until Blackboard closes its courses or you seal it, and it cannot be made active again here.`
                : `${activeName} will be archived: it stays readable and searchable, it is no longer synced, and it cannot be made active again here.`
              : 'This becomes the term the planner and the course rail show.'}
          </p>
          <button
            type="button"
            className={tokens.btnPrimary}
            disabled={activate.isPending}
            onClick={() => activate.mutate(term.id, { onSettled: () => setConfirming(false) })}
          >
            Make it active
          </button>
          <button type="button" className={tokens.btnGhost} onClick={() => setConfirming(false)}>
            Cancel
          </button>
        </div>
      )}
      {term.status === 'archived' && archive?.archiveState && (
        <Link href="/archive" className={tokens.btnGhost}>
          Open {term.name} in the Archive
        </Link>
      )}
      {term.status === 'active' && canEnd && !ending && (
        <button type="button" className={tokens.btnGhost} onClick={() => setEnding(true)}>
          End {term.name}
        </button>
      )}
      {term.status === 'active' && canEnd && ending && (
        <div className={styles.confirm} role="group" aria-label={`Confirm ending ${term.name}`}>
          <p className={styles.sub}>
            {term.name} moves to the Archive with no term active after it: it leaves Today, the Planner and Grades,
            stays readable and searchable, keeps syncing until Blackboard closes its courses or you seal it, and
            cannot be made active again here.
          </p>
          <button
            type="button"
            className={tokens.btnPrimary}
            disabled={end.isPending}
            onClick={() => end.mutate(term.id, { onSettled: () => setEnding(false) })}
          >
            End the term
          </button>
          <button type="button" className={tokens.btnGhost} onClick={() => setEnding(false)}>
            Cancel
          </button>
        </div>
      )}
      {(activate.isError || withdraw.isError || end.isError) && (
        <p className={styles.error} role="alert">
          {(activate.error ?? withdraw.error ?? end.error)?.message}
        </p>
      )}
    </article>
  );
}

function NewTermForm({ known }: { known: readonly Term[] }) {
  const save = useSaveTermAndCourses();
  const [name, setName] = useState('');
  const [code, setCode] = useState('');
  const [codeTouched, setCodeTouched] = useState(false);
  const [start, setStart] = useState('');
  const [end, setEnd] = useState('');
  const [paste, setPaste] = useState('');
  const [unread, setUnread] = useState<string[]>([]);
  const [rows, setRows] = useState<Row[]>([]);
  const [saved, setSaved] = useState<string | null>(null);

  const effectiveCode = codeTouched ? code : (termCodeFor(name) ?? '');
  const problems = useMemo(() => rows.map(rowProblem), [rows]);
  const archived = known.find((t) => t.id === effectiveCode.toUpperCase() && t.status === 'archived');
  const termProblem =
    name.trim() === ''
      ? 'Give the term a name, like Spring 2027.'
      : !/^[A-Z]{4,8}\d{2}$/.test(effectiveCode.toUpperCase())
        ? 'The code is the term as Blackboard writes it in a course name, like SPRING27.'
        : archived
          ? `${archived.name} is archived.`
          : start === '' || end === '' || end <= start
            ? 'Give a first and last day, the last after the first.'
            : null;
  const canSave = termProblem === null && rows.length > 0 && problems.every((p) => p === null) && !save.isPending;

  function readPaste() {
    const out = parseSchedule(paste);
    setRows((prev) => [...prev, ...out.courses.map((c) => ({ ...c, key: nextKey++ }))]);
    setUnread(out.unread);
    if (out.firstDay && start === '') setStart(out.firstDay);
    if (out.lastDay && end === '') setEnd(out.lastDay);
  }

  function update(key: number, patch: Partial<NewCourse>) {
    setRows((prev) => prev.map((r) => (r.key === key ? { ...r, ...patch } : r)));
  }

  function onSubmit(event: FormEvent) {
    event.preventDefault();
    if (!canSave) return;
    setSaved(null);
    save.mutate(
      {
        term: { code: effectiveCode.toUpperCase(), name: name.trim(), start, end },
        courses: rows.map(({ key: _key, ...c }) => ({
          ...c,
          subject: c.subject.trim().toUpperCase(),
          number: c.number.trim().toUpperCase(),
          section: c.section.trim().toUpperCase(),
          title: c.title.trim(),
        })),
      },
      {
        onSuccess: (ids) => {
          setSaved(`Saved ${ids.length} course${ids.length === 1 ? '' : 's'} for ${name.trim()}. Each waits for Blackboard to create its shell.`);
          setRows([]);
          setPaste('');
          setUnread([]);
        },
      },
    );
  }

  return (
    <form className={styles.section} onSubmit={onSubmit} aria-labelledby="new-term-heading">
      <h2 id="new-term-heading" className={styles.h2}>
        Add a term
      </h2>
      <p className={styles.sub}>
        A new term and its courses are added by themselves the first time a sync finds them in your Blackboard course
        list. Use this only for a term Blackboard does not list yet: each course entered here is linked to its Blackboard
        course the first time a sync finds a shell with the same code (for example IST.445.M001.SPRING27).
      </p>

      <div className={styles.termGrid}>
        <div className={tokens.field}>
          <label htmlFor="term-name">Term name, as Blackboard shows it</label>
          <input id="term-name" className={tokens.input} value={name} placeholder="Spring 2027" onChange={(e) => setName(e.target.value)} />
        </div>
        <div className={tokens.field}>
          <label htmlFor="term-code">Code in course names</label>
          <input
            id="term-code"
            className={tokens.input}
            value={effectiveCode}
            placeholder="SPRING27"
            onChange={(e) => {
              setCodeTouched(true);
              setCode(e.target.value.toUpperCase());
            }}
          />
        </div>
        <div className={tokens.field}>
          <label htmlFor="term-start">First day</label>
          <input id="term-start" type="date" className={tokens.input} value={start} onChange={(e) => setStart(e.target.value)} />
        </div>
        <div className={tokens.field}>
          <label htmlFor="term-end">Last day (finals included)</label>
          <input id="term-end" type="date" className={tokens.input} value={end} onChange={(e) => setEnd(e.target.value)} />
        </div>
      </div>

      <div className={tokens.field}>
        <label htmlFor="schedule-paste">Paste your class schedule from MySlice (optional)</label>
        <textarea
          id="schedule-paste"
          className={`${tokens.input} ${styles.paste}`}
          value={paste}
          onChange={(e) => setPaste(e.target.value)}
          placeholder={'IST 445 - Managing IT Projects\n31234  M001  Lecture  MoWe 9:30AM - 10:50AM  Hinds Hall 117 ...\n\nor one a line: IST 445 M001 Managing IT Projects'}
        />
      </div>
      <div className={styles.actions}>
        <button type="button" className={tokens.btnSecondary} disabled={paste.trim() === ''} onClick={readPaste}>
          Read schedule
        </button>
        <button type="button" className={tokens.btnGhost} onClick={() => setRows((prev) => [...prev, blankRow()])}>
          Add a row by hand
        </button>
      </div>
      {unread.length > 0 && (
        <div className={styles.notice} role="status">
          These lines were not read; add them by hand if they are courses:
          <ul className={styles.unread}>
            {unread.map((line) => (
              <li key={line}>{line}</li>
            ))}
          </ul>
        </div>
      )}

      {rows.length > 0 && (
        <table className={styles.table}>
          <caption className="sr-only">Courses to save</caption>
          <thead>
            <tr>
              <th scope="col">Subject</th>
              <th scope="col">Number</th>
              <th scope="col">Section</th>
              <th scope="col">Title</th>
              <th scope="col">Kind</th>
              <th scope="col">Credits</th>
              <th scope="col">Meets</th>
              <th scope="col">
                <span className="sr-only">Remove</span>
              </th>
            </tr>
          </thead>
          <tbody>
            {rows.map((r, i) => (
              <tr key={r.key} aria-invalid={problems[i] !== null}>
                <td>
                  <input aria-label="Subject" className={tokens.input} value={r.subject} onChange={(e) => update(r.key, { subject: e.target.value })} />
                </td>
                <td>
                  <input aria-label="Number" className={tokens.input} value={r.number} onChange={(e) => update(r.key, { number: e.target.value })} />
                </td>
                <td>
                  <input aria-label="Section" className={tokens.input} value={r.section} onChange={(e) => update(r.key, { section: e.target.value })} />
                </td>
                <td>
                  <input aria-label="Title" className={tokens.input} value={r.title} onChange={(e) => update(r.key, { title: e.target.value })} />
                  {problems[i] && <span className={styles.error}>Needs {problems[i]}</span>}
                </td>
                <td>
                  <select aria-label="Kind" className={tokens.input} value={r.kind} onChange={(e) => update(r.key, { kind: e.target.value as CourseKind })}>
                    {KINDS.map((k) => (
                      <option key={k} value={k}>
                        {k}
                      </option>
                    ))}
                  </select>
                </td>
                <td>
                  <input
                    aria-label="Credits"
                    className={tokens.input}
                    inputMode="decimal"
                    value={r.credits ?? ''}
                    onChange={(e) => update(r.key, { credits: e.target.value === '' ? null : Number(e.target.value) || null })}
                  />
                </td>
                <td>
                  <input
                    aria-label="Meets"
                    className={tokens.input}
                    value={r.schedule ?? ''}
                    onChange={(e) => update(r.key, { schedule: e.target.value === '' ? null : e.target.value })}
                  />
                </td>
                <td>
                  <button
                    type="button"
                    className={tokens.btnGhost}
                    onClick={() => setRows((prev) => prev.filter((x) => x.key !== r.key))}
                    aria-label={`Remove row ${i + 1}`}
                  >
                    Remove
                  </button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      )}

      {termProblem && rows.length > 0 && <p className={styles.sub}>{termProblem}</p>}
      <div className={styles.actions}>
        <button type="submit" className={tokens.btnPrimary} disabled={!canSave}>
          {save.isPending ? 'Saving…' : 'Save term and courses'}
        </button>
      </div>
      {save.isError && (
        <p className={styles.error} role="alert">
          Not saved: {save.error.message}
        </p>
      )}
      {saved && (
        <p className={styles.ok} role="status">
          {saved}
        </p>
      )}
    </form>
  );
}
