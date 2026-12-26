/**
 * Phase 27 (migration 230): which memberships a crawl covers. The sync container hands runAll the
 * planned and active terms from sync_crawl_scope(); the Windows skill still passes one termName.
 */
import { createRequire } from 'node:module';

import { afterEach, describe, expect, it, vi } from 'vitest';

const require = createRequire(import.meta.url);
const { selectMemberships, installCrawler } = require('../../ingest/bb_crawler.js') as {
  installCrawler: (o: { userId: string; supabaseUrl: string; anonKey: string }) => any;
  selectMemberships: (
    mem: { id: string; termName: string | null }[],
    o?: { termName?: string | null; termNames?: string[] | null },
  ) => { id: string; termName: string | null }[];
};

const MEM = [
  { id: '_570161_1', termName: 'Fall 2026' },
  { id: '_561607_1', termName: 'Spring 2026' },
  { id: '_600001_1', termName: 'Spring 2027' },
  { id: '_000001_1', termName: null },
];

describe('selectMemberships', () => {
  it('takes every term in termNames, and only those', () => {
    expect(selectMemberships(MEM, { termNames: ['Fall 2026', 'Spring 2027'] }).map((m) => m.id)).toEqual(['_570161_1', '_600001_1']);
  });

  it('an empty termNames crawls no course (no planned or active term)', () => {
    expect(selectMemberships(MEM, { termNames: [] })).toEqual([]);
  });

  it('termNames wins over termName', () => {
    expect(selectMemberships(MEM, { termName: 'Spring 2026', termNames: ['Spring 2027'] }).map((m) => m.id)).toEqual(['_600001_1']);
  });

  it('keeps the one-term form and the crawl-everything default', () => {
    expect(selectMemberships(MEM, { termName: 'Fall 2026' }).map((m) => m.id)).toEqual(['_570161_1']);
    expect(selectMemberships(MEM)).toHaveLength(4);
  });
});

/**
 * Phase 27 (migration 231): a course Blackboard lists but will not open. Locked only on evidence; a
 * course whose content root answered with items is open whatever its flags say.
 */
const { courseLockState, mapMembership } = require('../../ingest/bb_crawler.js') as {
  courseLockState: (o?: { detailStatus?: number | null; detail?: Record<string, unknown> | null; probeStatus?: number | null; probeCount?: number }) => { locked: boolean; reason: string | null };
  mapMembership: (x: Record<string, unknown>) => Record<string, unknown>;
};

describe('courseLockState', () => {
  it('a refused course or content root is locked', () => {
    expect(courseLockState({ detailStatus: 403 })).toEqual({ locked: true, reason: 'course 403' });
    expect(courseLockState({ detail: { name: 'x' }, probeStatus: 403 })).toEqual({ locked: true, reason: 'content 403' });
    expect(courseLockState({ detail: { name: 'x' }, probeStatus: 401 }).locked).toBe(true);
  });

  it('flags alone lock a course only when its content root came back empty', () => {
    expect(courseLockState({ detail: { isAvailable: false }, probeCount: 0 })).toEqual({ locked: true, reason: 'unavailable, no content' });
    expect(courseLockState({ detail: { availability: { available: 'No' } }, probeCount: 0 }).locked).toBe(true);
    expect(courseLockState({ detail: { availability: { available: 'Disabled' } }, probeCount: 0 }).locked).toBe(true);
    expect(courseLockState({ detail: { isAvailable: false }, probeCount: 3 }).locked).toBe(false);
  });

  it('an open course, an empty open course and an odd answer are not locked', () => {
    expect(courseLockState({ detail: { isAvailable: true }, probeCount: 5 })).toEqual({ locked: false, reason: null });
    expect(courseLockState({ detail: { isAvailable: true }, probeCount: 0 }).locked).toBe(false);
    expect(courseLockState({ detail: { availability: { available: 'Yes' } } }).locked).toBe(false);
    expect(courseLockState({ detailStatus: 404 }).locked).toBe(false);
    expect(courseLockState({ detail: { isAvailable: false }, probeStatus: 404 }).locked).toBe(false);
    expect(courseLockState()).toEqual({ locked: false, reason: null });
  });
});

describe('mapMembership', () => {
  it('keeps the existing fields and adds Blackboard\'s raw availability flags', () => {
    const m = mapMembership({ id: '_309_1', role: 'S', lastAccessDate: null, course: {
      id: '_583702_1', name: 'IST.342.M001.SPRING27.Cybersecurity Policy', courseId: '36218.1272', termId: '_404_1',
      term: { name: 'Spring 2027' }, uuid: 'u', isAvailable: false, availability: { available: 'No' } } });
    expect(m).toMatchObject({ id: '_583702_1', termName: 'Spring 2027', membershipId: '_309_1', role: 'S', available: false, availability: 'No' });
  });

  it('absent flags read null, never a guess', () => {
    const m = mapMembership({ id: '_1', course: { id: '_2', name: 'n', term: { name: 'Fall 2026' } } });
    expect(m.available).toBeNull();
    expect(m.availability).toBeNull();
  });
});

describe('runAll with a locked course (231)', () => {
  const original = globalThis.fetch;
  afterEach(() => { globalThis.fetch = original; });
  const RUN = '00000000-0231-4000-8000-000000000001';

  it('posts the locked course as one course_locked row, crawls the open one, and still posts the calendar last', async () => {
    const posted: { kind: string; bb_course_id: string | null; payload: Record<string, unknown> }[] = [];
    const reads: string[] = [];
    globalThis.fetch = vi.fn(async (url: string, init?: RequestInit) => {
      const u = String(url);
      if (u.startsWith('https://example.invalid/rest/v1/bb_raw')) {
        posted.push(JSON.parse(String(init?.body)));
        return { ok: true, status: 201, json: async () => ({}) };
      }
      reads.push(u);
      if (u.includes('/users/_1_1/memberships')) {
        return { ok: true, status: 200, json: async () => ({ results: [
          { id: 'm1', role: 'S', course: { id: '_lock_1', name: 'IST.342.M001.SPRING27.Cybersecurity Policy', term: { name: 'Spring 2027' } } },
          { id: 'm2', role: 'S', course: { id: '_open_1', name: 'IST.323.M002.FALL26.Intro', term: { name: 'Fall 2026' } } },
        ] }) };
      }
      if (u.includes('/courses/_lock_1/contents/ROOT/children')) return { ok: false, status: 403, json: async () => ({}) };
      if (u.includes('/courses/_open_1/contents/ROOT/children')) return { ok: true, status: 200, json: async () => ({ results: [{ id: 'c1', title: 'Week 1' }] }) };
      return { ok: true, status: 200, json: async () => ({ results: [] }) };
    }) as unknown as typeof fetch;

    const bb = installCrawler({ userId: '_1_1', supabaseUrl: 'https://example.invalid', anonKey: 'k' });
    const out = await bb.runAll({ termNames: ['Fall 2026', 'Spring 2027'], runId: RUN, since: 's', until: 'u' });

    expect(posted.map((p) => p.kind)).toEqual(['memberships', 'course_locked', 'course', 'calendar']);
    expect(posted[1]).toMatchObject({ bb_course_id: '_lock_1', payload: { locked: true, reason: 'content 403', course: { id: '_lock_1', name: 'IST.342.M001.SPRING27.Cybersecurity Policy' } } });
    expect(out.log[1]).toEqual(['IST.342.M001.SPRING27.Cybersecurity Policy', 201, 'locked']);
    // Nothing past the two access reads is asked of the locked course.
    expect(reads.filter((u) => u.includes('/courses/_lock_1/') || u.endsWith('/courses/_lock_1?expand=effectiveAvailability'))).toHaveLength(2);
  });
});
