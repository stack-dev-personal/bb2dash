/**
 * Phase 27 (migration 230): which memberships a crawl covers. The sync container hands runAll the
 * planned and active terms from sync_crawl_scope(); the Windows skill still passes one termName.
 */
import { createRequire } from 'node:module';

import { describe, expect, it } from 'vitest';

const require = createRequire(import.meta.url);
const { selectMemberships } = require('../../ingest/bb_crawler.js') as {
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
