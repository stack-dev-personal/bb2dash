import { describe, expect, it } from 'vitest';
import { buildCalendar, escapeText, feedToken, foldLine, type FeedRow } from '@/lib/ics';

const NOW = new Date('2026-12-10T18:00:00Z');
const row = (o: Partial<FeedRow>): FeedRow => ({ uid: 'IST.445/q1@bb2dash', summary: 'IST.445: Quiz 1', starts_at: null, ends_at: null, all_day: null, course: 'IST.445', ...o });

describe('ics', () => {
  it('escapes TEXT per RFC 5545', () => {
    expect(escapeText('a,b;c\\d\ne')).toBe(String.raw`a\,b\;c\\d\n` + 'e');
  });

  it('folds at 75 octets, continuation lines start with a space, multi-byte characters are never split', () => {
    const long = `SUMMARY:${'é'.repeat(60)}`;
    const folded = foldLine(long);
    const enc = new TextEncoder();
    for (const [i, part] of folded.split('\r\n').entries()) {
      expect(enc.encode(part).length).toBeLessThanOrEqual(75);
      if (i > 0) expect(part.startsWith(' ')).toBe(true);
    }
    expect(folded.split('\r\n').map((p, i) => (i ? p.slice(1) : p)).join('')).toBe(long);
    expect(foldLine('SHORT:x')).toBe('SHORT:x');
  });

  it('timed events in UTC, date-only as all-day with an exclusive end, CRLF throughout', () => {
    const text = buildCalendar(
      [
        row({ starts_at: '2026-12-14T23:59:00-05:00', ends_at: '2026-12-14T23:59:00-05:00' }),
        row({ uid: 'IST.445/paper@bb2dash', summary: 'IST.445: Paper, draft', all_day: '2026-12-31' }),
        row({ uid: 'nothing@bb2dash' }),
      ],
      NOW,
    );
    expect(text.endsWith('END:VCALENDAR\r\n')).toBe(true);
    expect(text.split('\r\n').every((l) => !l.includes('\n'))).toBe(true);
    expect(text).toContain('DTSTART:20261215T045900Z');
    expect(text).toContain('DTSTART;VALUE=DATE:20261231');
    expect(text).toContain('DTEND;VALUE=DATE:20270101');
    expect(text).toContain('SUMMARY:IST.445: Paper\\, draft');
    expect(text).toContain('DTSTAMP:20261210T180000Z');
    expect(text.match(/BEGIN:VEVENT/g)).toHaveLength(2);
  });

  it('accepts only a 43-character url-safe token, with or without .ics', () => {
    const t = 'A'.repeat(42) + '_';
    expect(feedToken(`${t}.ics`)).toBe(t);
    expect(feedToken(t)).toBe(t);
    expect(feedToken('short.ics')).toBeNull();
    expect(feedToken(`${t}x.ics`)).toBeNull();
    expect(feedToken('../../etc/passwd')).toBeNull();
  });
});
