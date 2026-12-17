/** Phase 27: the pasted schedule reader (src/lib/schedule-parse.ts). */
import { describe, expect, it } from 'vitest';

import { parseSchedule, termCodeFor } from '../src/lib/schedule-parse';

// PeopleSoft's list view as a paste arrives: tabs between columns, a status block, a section table.
const LIST_VIEW = [
  'IST 445 - Managing IT Projects',
  'Status\tUnits\tGrading\tGrade',
  'Enrolled\t3.00\tGraded',
  'Class Nbr\tSection\tComponent\tDays & Times\tRoom\tInstructor\tStart/End Date',
  '31234\tM001\tLecture\tMoWe 9:30AM - 10:50AM\tHinds Hall 117\tJane Doe\t01/12/2027 - 04/27/2027',
  '',
  'GEO 155 - The Natural Environment',
  'Enrolled\t3.00\tGraded',
  'Class Nbr\tSection\tComponent\tDays & Times\tRoom\tInstructor\tStart/End Date',
  '40001\tM001\tLecture\tTuTh 11:00AM - 12:20PM\tHeroy Geology Lab 220\tA. Smith\t01/12/2027 - 04/27/2027',
  '40002\tM004\tLaboratory\tFr 9:30AM - 11:25AM\tHeroy Geology Lab 101\tStaff\t01/13/2027 - 04/28/2027',
  '',
  'IST 471 - Internship in Info Mgmt and Tech',
  'Enrolled\t1.00\tGraded',
  '50001\tM800\tIndependent Study\tTBA\tTBA\tStaff\t01/12/2027 - 04/27/2027',
].join('\n');

describe('parseSchedule: the list view', () => {
  const out = parseSchedule(LIST_VIEW);

  it('reads every section as a course row with its kind and credits', () => {
    expect(out.courses.map((c) => `${c.subject}.${c.number}.${c.section}:${c.kind}:${c.credits}`)).toEqual([
      'IST.445.M001:lecture:3',
      'GEO.155.M001:lecture:3',
      'GEO.155.M004:lab:null',
      'IST.471.M800:internship:1',
    ]);
  });

  it('keeps the title, the meeting time and the room', () => {
    expect(out.courses[0]).toMatchObject({
      title: 'Managing IT Projects',
      schedule: 'MoWe 9:30AM - 10:50AM, Hinds Hall 117',
      location: 'Hinds Hall 117',
    });
    expect(out.courses[3]!.schedule).toBe('TBA, TBA');
  });

  it('suggests the term dates from the sections', () => {
    expect(out.firstDay).toBe('2027-01-12');
    expect(out.lastDay).toBe('2027-04-28');
    expect(out.unread).toEqual([]);
  });

  it('reads the same table pasted with runs of spaces instead of tabs', () => {
    const spaced = parseSchedule(LIST_VIEW.replace(/\t/g, '   '));
    expect(spaced.courses).toHaveLength(4);
    expect(spaced.courses[1]!.schedule).toBe('TuTh 11:00AM - 12:20PM, Heroy Geology Lab 220');
  });
});

describe('parseSchedule: one course a line', () => {
  it('reads "IST 445 M001 Title" and "IST.445.M001 Title", in any case', () => {
    const out = parseSchedule('IST 445 M001 Managing IT Projects\nist.343.m002 Data in Society\nWRT 307 M805');
    expect(out.courses.map((c) => [c.subject, c.number, c.section, c.title])).toEqual([
      ['IST', '445', 'M001', 'Managing IT Projects'],
      ['IST', '343', 'M002', 'Data in Society'],
      ['WRT', '307', 'M805', 'WRT 307'],
    ]);
  });

  it('keeps one row per section and reports what it could not read', () => {
    const out = parseSchedule('IST 445 M001 A\nIST 445 M001 A again\nIST 445 - Heading with no section\nhello');
    expect(out.courses).toHaveLength(1);
    expect(out.unread).toEqual(['IST 445 - Heading with no section']);
  });

  it('returns nothing for an empty paste', () => {
    expect(parseSchedule('')).toEqual({ courses: [], firstDay: null, lastDay: null, unread: [] });
  });
});

describe('termCodeFor', () => {
  it('gives the code Blackboard puts in a shell name', () => {
    expect(termCodeFor('Spring 2027')).toBe('SPRING27');
    expect(termCodeFor('fall 2027')).toBe('FALL27');
    expect(termCodeFor('Spring27')).toBeNull();
  });
});
