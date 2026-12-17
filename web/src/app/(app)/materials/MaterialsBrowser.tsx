'use client';

import { MARK_CHAR, Mark, MarkedLabel } from '@/components/shell/icons';
import { useId, useMemo } from 'react';
import Link from 'next/link';
import { courseCode, type CourseSummary } from '@/lib/queries';
import { useCurrentCourses } from '@/lib/current-courses';
import { FileOpenAction } from '@/components/materials/FileOpenAction';
// The reading ladder is a different ladder (resolveReadingRoute); it still
// drives the stored-file button directly.
import { OpenStoredButton } from '@/components/materials/OpenStoredButton';
import {
  BUCKET_ORDER,
  bucketLabel,
  fileHonesty,
  fileTitle,
  fileTypeChip,
  formatBytes,
  groupReadings,
  resolveReadingRoute,
  resolveSyllabusFiles,
  useCourseSyllabi,
  useCurrentFiles,
  useReadings,
  type BbFileRow,
  type FileBucket,
  type ReadingRoute,
  type ReadingRow,
} from '@/lib/queries.materials';
import { sectionKey } from '@/lib/materials-collapse';
import { MATERIALS_COLLAPSE, useCollapseState } from '@/lib/collapse-state';
import { STAGED_LABEL, submissionOrigin } from '@/lib/queries.grades';
import tokens from '@/styles/tokens.module.css';
import styles from './Materials.module.css';

/* ---------------------------------------------------------------------------
 * A single file row (design cue: 03-lecture / 04-assignment material popouts).
 * ------------------------------------------------------------------------ */

function FileRow({ file, blackboardUrl = null }: { file: BbFileRow; blackboardUrl?: string | null }) {
  const honesty = fileHonesty(file);
  const title = fileTitle(file);
  const chip = fileTypeChip(file.mime_type, file.file_name);
  // R-18: a file Stack staged here carries the one call to action it can
  // honestly carry — bb2dash cannot submit it, Blackboard can.
  const origin = submissionOrigin(file);

  const meta: string[] = [];
  if (file.week_no != null) meta.push(`Week ${file.week_no}`);
  meta.push(chip);
  meta.push(formatBytes(file.bytes));

  // notes shown on hover per spec; also surfaced as a small marker so it is
  // discoverable rather than hidden.
  const hoverTitle = file.notes ?? undefined;

  return (
    <div className={styles.row}>
      <span className={styles.chip} aria-hidden="true">
        {chip}
      </span>
      <span className={styles.rowMain}>
        <span className={styles.rowTitle} title={hoverTitle}>
          {title}
          {file.notes && <span className={styles.noteMark} title={file.notes} aria-label="has a note">·note</span>}
        </span>
        <span className={styles.rowMeta}>{meta.join(' · ')}</span>
        {origin === 'staged' &&
          (blackboardUrl ? (
            <a
              className={styles.rowReason}
              href={blackboardUrl}
              target="_blank"
              rel="noreferrer"
              title="bb2dash cannot submit for you — open Blackboard and attach it there."
            >
              <MarkedLabel label={STAGED_LABEL} />
            </a>
          ) : (
            <span className={styles.rowReason}><MarkedLabel label={STAGED_LABEL} /></span>
          ))}
      </span>

      {origin === 'pulled_back' && (
        <span className={tokens.tagAccent} title="Pulled back out of Blackboard by a sync.">
          submitted copy
        </span>
      )}

      <FileOpenAction routes={file} showLabel />
    </div>
  );
}

/* ---------------------------------------------------------------------------
 * A reading row driven by the four-state Open ladder.
 * ------------------------------------------------------------------------ */

function readingRouteTagClass(kind: ReadingRoute['kind']): string {
  if (kind === 'library') return tokens.tagAccent;
  if (kind === 'external') return tokens.tagOutline;
  if (kind === 'instruction') return tokens.tagNeutral;
  return tokens.tagNeutral;
}

function ReadingRowView({
  reading,
  route,
  blackboardUrl = null,
}: {
  reading: ReadingRow;
  route: ReadingRoute;
  blackboardUrl?: string | null;
}) {
  const meta: string[] = [];
  if (reading.week_no != null) meta.push(`Week ${reading.week_no}`);
  meta.push(reading.required ? 'Required' : 'Optional');
  if (route.file?.mime_type != null) meta.push(fileTypeChip(route.file.mime_type, route.file.file_name));

  const title = reading.citation ?? reading.topic ?? 'Untitled reading';

  return (
    <div className={styles.row}>
      <span className={tokens.glyphReading} aria-hidden="true">
        R
      </span>
      <span className={styles.rowMain}>
        <span className={styles.rowTitle} title={reading.notes ?? undefined}>
          {title}
          {reading.notes && (
            <span className={styles.noteMark} title={reading.notes} aria-label="has a note">
              ·note
            </span>
          )}
        </span>
        <span className={styles.rowMeta}>{meta.join(' · ')}</span>
        <span className={styles.rowReason} title={route.reason}>
          {route.reason}
        </span>
      </span>

      <span className={readingRouteTagClass(route.kind)} title={route.reason}>
        {route.tag}
      </span>

      {route.kind === 'library' && route.file?.storage_path ? (
        <OpenStoredButton storagePath={route.file.storage_path} label={route.action} className={tokens.btnPrimary} />
      ) : route.href ? (
        <span className={styles.action}>
          <a
            className={route.kind === 'external' ? tokens.btnPrimary : tokens.btnSecondary}
            href={route.href}
            target="_blank"
            rel="noreferrer"
          >
            <MarkedLabel label={route.action} />
          </a>
        </span>
      ) : route.syllabus ? (
        /* M-3: there is no copy of this reading to open, so "How to access"
           opens the document that says how — through the same ladder every
           other file uses, so it is honest about stored bytes, a source link
           or a dead end. */
        <span className={styles.action}>
          <FileOpenAction
            routes={route.syllabus}
            blackboardUrl={blackboardUrl}
            action={route.action}
            title={`Opens ${fileTitle(route.syllabus)} — the course syllabus says how to get this reading.`}
            className={tokens.btnSecondary}
          />
        </span>
      ) : (
        <span className={styles.action}>
          <button type="button" className={tokens.btnSecondary} disabled title={route.reason}>
            {route.action}
          </button>
        </span>
      )}
    </div>
  );
}

/* ---------------------------------------------------------------------------
 * Per-course block: bucket sections in spec order, readings via the ladder.
 * ------------------------------------------------------------------------ */

interface CourseData {
  course: CourseSummary;
  filesByBucket: Map<string, BbFileRow[]>;
  otherFiles: BbFileRow[];
  readings: ReadingRow[];
  linkedFileByReadingId: Map<number, BbFileRow>;
  orphanReadingFiles: BbFileRow[];
  fileCount: number;
  /** M-3: this course's syllabus, when one could be resolved. */
  syllabus?: BbFileRow;
}

/**
 * M-1 (P-materials-1): a bucket folds away, and stays folded across reloads.
 *
 * A <button> with `aria-expanded`, not a <details>: the open/closed state is
 * owned by React so it can be persisted and restored, and a native <details>
 * would fight that on every re-render.
 */
function BucketSection({
  label,
  count,
  collapsed,
  onToggle,
  children,
}: {
  label: string;
  count: number;
  collapsed: boolean;
  onToggle: () => void;
  children: React.ReactNode;
}) {
  return (
    <section className={styles.bucket}>
      <button
        type="button"
        className={styles.bucketHead}
        aria-expanded={!collapsed}
        onClick={onToggle}
      >
        <span className={styles.bucketCaret} aria-hidden="true">
          {collapsed ? <Mark name="caretRight" /> : <Mark name="caretDown" />}
        </span>
        <span className={tokens.kicker}>{label}</span>
        <span className={styles.bucketCount}>{count}</span>
      </button>
      {!collapsed && <div className={styles.rows}>{children}</div>}
    </section>
  );
}

/**
 * M-1 (P-materials-3): readings blocked by the date they are assigned for,
 * undated last. The grouping rule lives in `groupReadings` — this only draws it.
 */
function ReadingsSection({
  data,
  collapsed,
  onToggle,
}: {
  data: CourseData;
  collapsed: boolean;
  onToggle: () => void;
}) {
  const bbUrl = data.course.bb_url ?? null;
  const total = data.readings.length + data.orphanReadingFiles.length;
  if (total === 0) return null;

  const groups = groupReadings(data.readings);

  return (
    <BucketSection
      label={bucketLabel('readings')}
      count={total}
      collapsed={collapsed}
      onToggle={onToggle}
    >
      {groups.map((group) => (
        <div key={group.key} className={styles.readingGroup}>
          <h4 className={styles.readingGroupHead}>
            <span className={styles.readingGroupLabel}>{group.heading}</span>
            <span className={styles.bucketCount}>{group.readings.length}</span>
          </h4>
          {group.readings.map((reading) => {
            const file = data.linkedFileByReadingId.get(Number(reading.id));
            const route = resolveReadingRoute(reading, file, bbUrl, data.syllabus);
            return (
              <ReadingRowView
                key={`r-${reading.id}`}
                reading={reading}
                route={route}
                blackboardUrl={bbUrl}
              />
            );
          })}
        </div>
      ))}
      {data.orphanReadingFiles.map((file) => (
        <FileRow key={`f-${file.id}`} file={file} blackboardUrl={bbUrl} />
      ))}
    </BucketSection>
  );
}

function CourseBlock({
  data,
  collapsed,
  onToggle,
}: {
  data: CourseData;
  collapsed: ReadonlySet<string>;
  onToggle: (key: string) => void;
}) {
  const { course } = data;
  const bodyId = useId();
  const readingTotal = data.readings.length + data.orphanReadingFiles.length;
  const totalItems = data.fileCount + data.readings.length;

  /** This course's bucket, as the collapse state names it. */
  const keyFor = (bucket: string) => sectionKey(course.id, bucket);

  const sections = BUCKET_ORDER.map((bucket: FileBucket) => {
    if (bucket === 'readings') {
      return readingTotal > 0 ? (
        <ReadingsSection
          key="readings"
          data={data}
          collapsed={collapsed.has(keyFor('readings'))}
          onToggle={() => onToggle(keyFor('readings'))}
        />
      ) : null;
    }
    const files = data.filesByBucket.get(bucket);
    if (!files || files.length === 0) return null;
    return (
      <BucketSection
        key={bucket}
        label={bucketLabel(bucket)}
        count={files.length}
        collapsed={collapsed.has(keyFor(bucket))}
        onToggle={() => onToggle(keyFor(bucket))}
      >
        {files.map((file) => (
          <FileRow key={file.id} file={file} blackboardUrl={course.bb_url ?? null} />
        ))}
      </BucketSection>
    );
  }).filter(Boolean);

  // Any files in buckets outside the spec order (my_submissions, media_links,
  // unclassified, …) — surfaced rather than silently dropped.
  if (data.otherFiles.length > 0) {
    const byBucket = new Map<string, BbFileRow[]>();
    for (const file of data.otherFiles) {
      const key = file.bucket ?? 'unfiled';
      const list = byBucket.get(key) ?? [];
      list.push(file);
      byBucket.set(key, list);
    }
    for (const [bucket, files] of byBucket) {
      sections.push(
        <BucketSection
          key={`other-${bucket}`}
          label={bucketLabel(bucket)}
          count={files.length}
          collapsed={collapsed.has(keyFor(bucket))}
          onToggle={() => onToggle(keyFor(bucket))}
        >
          {files.map((file) => (
            <FileRow key={file.id} file={file} blackboardUrl={course.bb_url ?? null} />
          ))}
        </BucketSection>,
      );
    }
  }

  // S2-materials-1 (B-3): the course's own key joins the same stored set.
  const courseFolded = collapsed.has(course.id);

  return (
    <section className={styles.course}>
      <div className={styles.courseHead}>
        <button
          type="button"
          className={styles.courseToggle}
          aria-expanded={!courseFolded}
          aria-controls={bodyId}
          onClick={() => onToggle(course.id)}
        >
          <span className={styles.bucketCaret} aria-hidden="true">
            {courseFolded ? <Mark name="caretRight" /> : <Mark name="caretDown" />}
          </span>
          <span className={styles.courseCode}>{courseCode(course)}</span>
          <span className={styles.courseTitle}>{course.title_short ?? course.title_bb ?? course.id}</span>
          <span className={styles.courseCount}>
            {totalItems} {totalItems === 1 ? 'item' : 'items'}
          </span>
        </button>
        <div className={styles.courseHeadRight}>
          {/* R-06: the same materials, in the folder tree Blackboard put them in. */}
          <Link className={styles.bbLink} href={`/course/${course.id}/classwork`}>
            Open in Classwork <Mark name="caretRight" char={MARK_CHAR.arrowRight} />
          </Link>
          {course.bb_url && (
            <a className={styles.bbLink} href={course.bb_url} target="_blank" rel="noreferrer">
              Blackboard <Mark name="arrowUpRight" />
            </a>
          )}
        </div>
      </div>
      <hr className={tokens.rule} />
      <div id={bodyId} className={styles.buckets}>
        {!courseFolded && sections}
      </div>
    </section>
  );
}

/* ---------------------------------------------------------------------------
 * The browser.
 * ------------------------------------------------------------------------ */

export function MaterialsBrowser() {
  // Phase 32: an archived term's files are reached from the Archive, through the course's own page.
  const courses = useCurrentCourses();
  const files = useCurrentFiles();
  const readings = useReadings();
  const syllabiQ = useCourseSyllabi();

  /**
   * M-1 / S2-materials-1: which courses and buckets are folded away. Read
   * through `useSyncExternalStore` (P-70), whose server snapshot is the default
   * (everything open), so the first client render agrees with the HTML it is
   * hydrating and no effect has to adopt storage afterwards (T-23).
   */
  const { collapsed, toggle: handleToggle } = useCollapseState(MATERIALS_COLLAPSE);

  const loading = courses.isPending || files.isPending || readings.isPending;
  // The syllabus read is NOT in `loading`: it only decides whether one action
  // on one kind of row can offer a document, and holding the whole screen for
  // it would be the wrong trade. A row simply says it has no route until it
  // answers. Nor is it in `failed` — a syllabus we cannot resolve is not a
  // materials browser we cannot show.
  const failed = courses.error ?? files.error ?? readings.error;

  const perCourse = useMemo<CourseData[]>(() => {
    if (!courses.data || !files.data || !readings.data) return [];

    const bucketSet = new Set<string>(BUCKET_ORDER);
    // M-3: which bb_files row IS each course's syllabus. Resolved once for the
    // whole screen, because a recitation shell's answer is its lecture's.
    const syllabi = resolveSyllabusFiles(syllabiQ.data ?? [], files.data);

    return courses.data
      .map((course): CourseData => {
        const courseFiles = files.data!.filter((f) => f.course_id === course.id);
        const courseReadings = readings.data!.filter((r) => r.course_id === course.id);

        const linkedFileByReadingId = new Map<number, BbFileRow>();
        for (const f of courseFiles) {
          if (f.reading_id != null) linkedFileByReadingId.set(Number(f.reading_id), f);
        }

        const filesByBucket = new Map<string, BbFileRow[]>();
        const otherFiles: BbFileRow[] = [];
        const orphanReadingFiles: BbFileRow[] = [];

        for (const f of courseFiles) {
          // Reading-linked files are shown through the reading ladder, not twice.
          if (f.reading_id != null) continue;
          if (f.bucket === 'readings') {
            orphanReadingFiles.push(f);
            continue;
          }
          if (f.bucket && bucketSet.has(f.bucket)) {
            const list = filesByBucket.get(f.bucket) ?? [];
            list.push(f);
            filesByBucket.set(f.bucket, list);
          } else {
            otherFiles.push(f);
          }
        }

        return {
          course,
          filesByBucket,
          otherFiles,
          readings: courseReadings,
          linkedFileByReadingId,
          orphanReadingFiles,
          fileCount: courseFiles.length,
          syllabus: syllabi.get(course.id),
        };
      })
      .filter((d) => d.fileCount > 0 || d.readings.length > 0);
  }, [courses.data, files.data, readings.data, syllabiQ.data]);

  if (failed) {
    return (
      <p className={styles.problem} role="alert">
        Could not load materials from Supabase: {failed.message}
      </p>
    );
  }

  if (loading) {
    return <p className={styles.loading}>Loading materials…</p>;
  }

  if (perCourse.length === 0) {
    return <p className={styles.loading}>No course materials have been pulled yet.</p>;
  }

  return (
    <div className={styles.browser}>
      {perCourse.map((data) => (
        <CourseBlock
          key={data.course.id}
          data={data}
          collapsed={collapsed}
          onToggle={handleToggle}
        />
      ))}
    </div>
  );
}
