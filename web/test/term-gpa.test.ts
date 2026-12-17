/**
 * Phase 32: the Archive's GPA (`term-gpa.ts`). Syracuse's rule, checked against hand arithmetic.
 */
import fc from 'fast-check';
import { describe, expect, it } from 'vitest';

import {
  GRADE_POINTS_MILLI,
  NOT_COUNTED_SYMBOLS,
  OFFICIAL_GRADES,
  courseGradePoints,
  creditsText,
  gpaCoverage,
  gpaOf,
  gpaText,
  gradePointsText,
  type GpaCourse,
} from '@/lib/term-gpa';

const course = (code: string, officialGrade: string | null, credits: number | null): GpaCourse => ({ code, officialGrade, credits });

describe('the grade points table (SU Academic Rules, table F)', () => {
  it('holds the published points per credit', () => {
    expect(GRADE_POINTS_MILLI).toEqual({
      A: 4000, 'A-': 3667, 'B+': 3333, B: 3000, 'B-': 2667, 'C+': 2333, C: 2000, 'C-': 1667, D: 1000, 'D-': 667, F: 0, I: 0,
    });
  });

  it('knows every symbol the picker offers as either counted or not counted, never both', () => {
    for (const grade of OFFICIAL_GRADES) {
      const counted = grade in GRADE_POINTS_MILLI;
      expect(counted !== NOT_COUNTED_SYMBOLS.includes(grade), grade).toBe(true);
    }
    expect(OFFICIAL_GRADES).not.toContain('A+'); // Syracuse awards no A+
  });
});

describe('gpaOf', () => {
  it('divides grade points by credits', () => {
    // A- (3.667) x 3 + B+ (3.333) x 3 = 21.000 over 6 credits
    const result = gpaOf([course('IST 323', 'A-', 3), course('ECN 304', 'B+', 3)]);
    expect(result.gpaMilli).toBe(3500);
    expect(result.credits).toBe(6);
    expect(result.complete).toBe(true);
  });

  it('truncates to three decimals and never rounds', () => {
    // A x 3 + A- x 4 = 12.000 + 14.668 = 26.668 over 7 = 3.80971...; rounding would say 3.810
    const result = gpaOf([course('A', 'A', 3), course('B', 'A-', 4)]);
    expect(result.gpaMilli).toBe(3809);
    expect(gpaText(result.gpaMilli as number)).toBe('3.809');
  });

  it('keeps the third decimal exact where floating point would not', () => {
    // 3.333 x 3 = 9.999 exactly; 9.999 / 3 must read 3.333, not 3.332
    expect(gpaOf([course('X', 'B+', 3)]).gpaMilli).toBe(3333);
    expect(gpaOf([course('X', 'C-', 1.5), course('Y', 'C-', 1.5)]).gpaMilli).toBe(1667);
  });

  it('weights by credits, half credits included', () => {
    // A x 1.5 + C x 3 = 6 + 6 = 12 over 4.5 = 2.666...
    const result = gpaOf([course('LAB', 'A', 1.5), course('LEC', 'C', 3)]);
    expect(result.gpaMilli).toBe(2666);
    expect(result.credits).toBe(4.5);
  });

  it('counts an Incomplete as an F and says which course it was', () => {
    const result = gpaOf([course('IST 323', 'A', 3), course('PSC 332', 'I', 3)]);
    expect(result.gpaMilli).toBe(2000);
    expect(result.incompletes).toEqual(['PSC 332']);
  });

  it('leaves P, WD and the other uncounted symbols out by the rule, and is still complete', () => {
    const result = gpaOf([course('IST 323', 'B', 3), course('EAR 111', 'P', 4), course('GEO 103', 'WD', 3)]);
    expect(result.gpaMilli).toBe(3000);
    expect(result.credits).toBe(3);
    expect(result.leftOut).toEqual([
      { code: 'EAR 111', reason: 'not_counted', grade: 'P' },
      { code: 'GEO 103', reason: 'not_counted', grade: 'WD' },
    ]);
    expect(result.complete).toBe(true);
  });

  it('leaves out a course with no grade or no credits, and is then not complete', () => {
    const result = gpaOf([course('IST 323', 'A', 3), course('ECN 304', null, 3), course('IST 352', 'B', null), course('IST 195', 'B', 0)]);
    expect(result.gpaMilli).toBe(4000);
    expect(result.counted).toEqual(['IST 323']);
    expect(result.leftOut.map((entry) => entry.reason)).toEqual(['no_grade', 'no_credits', 'no_credits']);
    expect(result.complete).toBe(false);
  });

  it('states no number at all when nothing counts, never a zero', () => {
    expect(gpaOf([]).gpaMilli).toBeNull();
    expect(gpaOf([course('IST 323', null, 3)]).gpaMilli).toBeNull();
    expect(gpaOf([course('IST 323', 'P', 3)]).gpaMilli).toBeNull();
    // An F is a real zero, and is stated.
    expect(gpaOf([course('IST 323', 'F', 3)]).gpaMilli).toBe(0);
    expect(gpaText(0)).toBe('0.000');
  });

  it('does not count a symbol it does not know', () => {
    const result = gpaOf([course('IST 323', 'A+', 3)]);
    expect(result.gpaMilli).toBeNull();
    expect(result.leftOut[0]?.reason).toBe('not_counted');
  });

  const letter = fc.constantFrom(...Object.keys(GRADE_POINTS_MILLI));
  const credits = fc.integer({ min: 1, max: 120 }).map((tenths) => tenths / 10);
  const rows = fc.array(fc.tuple(letter, credits), { minLength: 1, maxLength: 12 });

  it('stays between the lowest and the highest grade entered (property)', () => {
    fc.assert(
      fc.property(rows, (list) => {
        const result = gpaOf(list.map(([grade, cr], i) => course(`C${i}`, grade, cr)));
        const points = list.map(([grade]) => GRADE_POINTS_MILLI[grade] as number);
        expect(result.gpaMilli).not.toBeNull();
        expect(result.gpaMilli as number).toBeGreaterThanOrEqual(Math.min(...points));
        expect(result.gpaMilli as number).toBeLessThanOrEqual(Math.max(...points));
      }),
    );
  });

  it('does not depend on the order of the courses (property)', () => {
    fc.assert(
      fc.property(rows, (list) => {
        const forward = gpaOf(list.map(([grade, cr], i) => course(`C${i}`, grade, cr)));
        const backward = gpaOf([...list].reverse().map(([grade, cr], i) => course(`C${i}`, grade, cr)));
        expect(backward.gpaMilli).toBe(forward.gpaMilli);
        expect(backward.credits).toBeCloseTo(forward.credits, 6);
      }),
    );
  });
});

describe('the words under the number', () => {
  it('names what is covered and each thing left out, with its reason', () => {
    const result = gpaOf([
      course('IST 323', 'A', 3),
      course('ECN 304', null, 3),
      course('IST 352', 'B', null),
      course('EAR 111', 'P', 4),
      course('PSC 332', 'I', 3),
    ]);
    expect(gpaCoverage(result)).toEqual([
      'From the official grades you entered: 2 of 5 courses, 6 credits.',
      'No official grade entered yet: ECN 304.',
      'Credits missing: IST 352.',
      "Not counted by Syracuse's rule: EAR 111 (P).",
      'An Incomplete counts as an F until it is resolved: PSC 332.',
    ]);
  });

  it('says nothing about coverage when there is no number, only what is missing', () => {
    expect(gpaCoverage(gpaOf([course('IST 323', null, 3), course('ECN 304', null, 3)]))).toEqual([
      'No official grade entered yet: IST 323 and ECN 304.',
    ]);
    expect(gpaCoverage(gpaOf([]))).toEqual([]);
  });

  it('prints credits without a trailing .0', () => {
    expect(creditsText(13)).toBe('13');
    expect(creditsText(4.5)).toBe('4.5');
  });
});

describe('grade points (the transcript column)', () => {
  it("is points per credit times credits, exact, and printed truncated", () => {
    expect(gradePointsText(courseGradePoints({ officialGrade: 'A-', credits: 3 })!)).toBe('11.001');
    expect(gradePointsText(courseGradePoints({ officialGrade: 'B', credits: 4 })!)).toBe('12.000');
    // 3.667 x 1.5 = 5.5005: truncated to 5.500, not rounded up.
    expect(gradePointsText(courseGradePoints({ officialGrade: 'A-', credits: 1.5 })!)).toBe('5.500');
    expect(gradePointsText(courseGradePoints({ officialGrade: 'F', credits: 3 })!)).toBe('0.000');
  });

  it('is nothing for a course that does not count', () => {
    expect(courseGradePoints({ officialGrade: null, credits: 3 })).toBeNull();
    expect(courseGradePoints({ officialGrade: 'P', credits: 3 })).toBeNull();
    expect(courseGradePoints({ officialGrade: 'A', credits: null })).toBeNull();
    expect(courseGradePoints({ officialGrade: 'A', credits: 0 })).toBeNull();
  });

  it("totals to the sum of the courses' points, and the GPA is that total over the credits", () => {
    fc.assert(
      fc.property(
        fc.array(
          fc.record({
            officialGrade: fc.option(fc.constantFrom(...OFFICIAL_GRADES), { nil: null }),
            credits: fc.option(fc.integer({ min: 0, max: 120 }).map((tenths) => tenths / 10), { nil: null }),
          }),
          { maxLength: 12 },
        ),
        (rows) => {
          const result = gpaOf(rows.map((row, i) => ({ code: `C${i}`, ...row })));
          const sum = rows.reduce((total, row) => total + (courseGradePoints(row) ?? 0), 0);
          expect(result.pointsMilliTenths).toBe(sum);
          if (result.gpaMilli !== null) {
            expect(result.gpaMilli).toBe(Math.floor(sum / Math.round(result.credits * 10)));
          }
        },
      ),
    );
  });
});
