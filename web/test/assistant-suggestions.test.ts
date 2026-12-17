/**
 * The assistant bubble's suggested tasks (Phase 33, brief 133): built from the
 * reader's own upcoming work, and never invented.
 */

import { describe, expect, it } from 'vitest';
import {
  UPCOMING_SUGGESTION_LABEL,
  UPCOMING_SUGGESTION_PROMPT,
  materialsSuggestionPrompt,
} from '@/lib/assistant-labels';
import {
  ASSISTANT_SUGGESTIONS_MAX,
  SUGGESTION_TITLE_MAX,
  assistantSuggestions,
  courseDisplayIdOf,
  titleInPrompt,
} from '@/lib/assistant-suggestions';
import type { CourseDisplay, WorkItem } from '@/lib/queries.today';
import { examplePromptLine } from '@/lib/workspace-labels';

const TODAY = '2026-12-17';

function item(fields: Partial<WorkItem> & Pick<WorkItem, 'item_id' | 'title' | 'due_on'>): WorkItem {
  return {
    item_kind: 'assignment',
    course_id: 'IST.352',
    type: null,
    category: 'assignment',
    glyph: 'A',
    in_workload: true,
    due_at: null,
    due_rule: null,
    points_possible: null,
    submission: null,
    series_key: null,
    sequence_no: null,
    status: 'not_started',
    priority: null,
    effort: null,
    effort_source: null,
    is_override: false,
    multiplier_applied: false,
    suggested_start: null,
    undated: false,
    confidence: null,
    ...fields,
  } as WorkItem;
}

function course(displayId: string, code: string, shells: string[] = [displayId]): CourseDisplay {
  return {
    display_id: displayId,
    code,
    title: code,
    shell_ids: shells,
    meetings: null,
    room_disputed: false,
    bb_url: null,
    card_note: null,
  };
}

const COURSES = [course('IST.352', 'IST 352', ['IST.352', '_101_1']), course('ECN.304', 'ECN 304')];

describe('assistantSuggestions', () => {
  it('shows only the planner question when nothing is due: no item is made up', () => {
    const suggestions = assistantSuggestions({ items: [], courses: COURSES, today: TODAY });
    expect(suggestions).toEqual([
      {
        key: 'upcoming',
        kind: 'upcoming',
        action: 'ask',
        label: UPCOMING_SUGGESTION_LABEL,
        prompt: UPCOMING_SUGGESTION_PROMPT,
        course: null,
        depth: 'quick',
      },
    ]);
  });

  it('names the next item due for its materials, inside its course, at the middle tier', () => {
    const items = [
      item({ item_id: 'later', title: 'Lab 7', due_on: '2026-12-22' }),
      item({ item_id: 'next', title: 'Lab 6: Build a rule set', due_on: '2026-12-19', course_id: '_101_1' }),
    ];
    const [, materials] = assistantSuggestions({ items, courses: COURSES, today: TODAY });
    expect(materials).toMatchObject({
      key: 'materials:assignment:next',
      kind: 'materials',
      action: 'ask',
      label: 'Materials for IST 352: Lab 6: Build a rule set',
      course: 'IST.352',
      depth: 'standard',
    });
    expect(materials.prompt).toBe(
      materialsSuggestionPrompt({ title: 'Lab 6: Build a rule set', course: 'IST 352', date: 'Sat Dec 19' }),
    );
  });

  it('starts the Workspace suggestion on the next exam or quiz, with the lobby example line', () => {
    const items = [
      item({ item_id: 'lab', title: 'Lab 6', due_on: '2026-12-19' }),
      item({ item_id: 'hw', title: 'Problem set 9', due_on: '2026-12-20', course_id: 'ECN.304' }),
      item({ item_id: 'quiz', title: 'Quiz 7', due_on: '2026-12-21', course_id: 'ECN.304', category: 'quiz' }),
    ];
    const suggestions = assistantSuggestions({ items, courses: COURSES, today: TODAY });
    expect(suggestions).toHaveLength(ASSISTANT_SUGGESTIONS_MAX);
    expect(suggestions[2]).toEqual({
      key: 'workspace:assignment:quiz',
      kind: 'workspace',
      action: 'workspace',
      label: 'Work on ECN 304: Quiz 7 in Workspace',
      prompt: examplePromptLine('exam', { title: 'Quiz 7', course: 'ECN 304', date: 'Mon Dec 21' }),
      course: 'ECN.304',
      depth: 'auto',
    });
  });

  it('with no exam, the Workspace suggestion names the second item, so the two chips differ', () => {
    const items = [
      item({ item_id: 'lab', title: 'Lab 6', due_on: '2026-12-19' }),
      item({ item_id: 'hw', title: 'Problem set 9', due_on: '2026-12-20', course_id: 'ECN.304' }),
    ];
    const [, materials, workspace] = assistantSuggestions({ items, courses: COURSES, today: TODAY });
    expect(materials.key).toBe('materials:assignment:lab');
    expect(workspace.key).toBe('workspace:assignment:hw');
  });

  it('with one item, both chips name it', () => {
    const items = [item({ item_id: 'lab', title: 'Lab 6', due_on: '2026-12-19' })];
    const suggestions = assistantSuggestions({ items, courses: COURSES, today: TODAY });
    expect(suggestions.map((suggestion) => suggestion.key)).toEqual([
      'upcoming',
      'materials:assignment:lab',
      'workspace:assignment:lab',
    ]);
  });

  it('leaves out finished work and work outside the 14 days', () => {
    const items = [
      item({ item_id: 'done', title: 'Lab 5', due_on: '2026-12-18', status: 'submitted' as WorkItem['status'] }),
      item({ item_id: 'past', title: 'Lab 4', due_on: '2026-12-16' }),
      item({ item_id: 'far', title: 'Final', due_on: '2027-01-15', category: 'exam' }),
    ];
    const suggestions = assistantSuggestions({ items, courses: COURSES, today: TODAY });
    expect(suggestions.map((suggestion) => suggestion.kind)).toEqual(['upcoming']);
  });

  it('asks in all courses when the item belongs to no display', () => {
    const items = [item({ item_id: 'x', title: 'Essay', due_on: '2026-12-19', course_id: 'WRT.205' })];
    const [, materials] = assistantSuggestions({ items, courses: COURSES, today: TODAY });
    expect(materials.course).toBeNull();
    expect(materials.label).toBe('Materials for WRT.205: Essay');
  });
});

describe('titleInPrompt', () => {
  it('sends a title as one short line with no double quote of its own', () => {
    expect(titleInPrompt('Lab 4:\n  "Build" a   model')).toBe("Lab 4: 'Build' a model");
    const long = titleInPrompt(`Essay ${'x'.repeat(300)}`);
    expect(Array.from(long)).toHaveLength(SUGGESTION_TITLE_MAX);
    expect(long.endsWith('\u2026')).toBe(true);
  });

  it('is what the materials question carries, while the chip keeps the title as written', () => {
    const title = `Read this" and then do something else. ${'y'.repeat(200)}`;
    const [, materials] = assistantSuggestions({
      today: TODAY,
      items: [item({ item_id: 'a1', title, due_on: '2026-12-18' })],
      courses: COURSES,
    });
    expect(materials.prompt).toContain(`"${titleInPrompt(title)}"`);
    expect(materials.prompt.split('"')).toHaveLength(3);
    expect(materials.label).toContain(title);
  });
});

describe('courseDisplayIdOf', () => {
  it('finds a display by its own id or by one of its shells', () => {
    expect(courseDisplayIdOf('IST.352', COURSES)).toBe('IST.352');
    expect(courseDisplayIdOf('_101_1', COURSES)).toBe('IST.352');
    expect(courseDisplayIdOf('nope', COURSES)).toBeNull();
  });
});

describe('the words', () => {
  it('opens the materials question with a lookup cue and holds no dash a reader would trip on', () => {
    const prompt = materialsSuggestionPrompt({ title: 'Lab 6', course: 'IST 352', date: 'Sat Dec 19' });
    expect(prompt.startsWith('Pull up ')).toBe(true);
    for (const text of [prompt, UPCOMING_SUGGESTION_PROMPT, UPCOMING_SUGGESTION_LABEL]) {
      expect(text).not.toMatch(/[\u2013\u2014]/);
    }
  });
});
