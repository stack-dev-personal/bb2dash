/**
 * HTTP client for the bb2dash retrieval surface.
 *
 * Ranked retrieval goes through the `search` Edge Function, which embeds the
 * query with the same gte-small session that embedded the corpus and calls the
 * SQL functions from migrations 010–012. Point reads (one text unit, the course
 * list) go through PostgREST on `public`, which IS exposed on this project —
 * unlike the harness `rag` schema. Since Phase 28's 249 every read is of one
 * account: the operator's for this server's service key (search_files,
 * materials_text, materials_courses), and the Workspace request's account in
 * the batch (`request_id`).
 *
 * Every response row is validated before it reaches the model: a shape change
 * upstream surfaces as an error, not as silently empty fields.
 */

import { z } from 'zod';
import type { Mode } from './config.js';
import { ApiError } from './errors.js';
import {
  type AttachmentKind,
  type AttachmentRead,
  type WorkspaceHit,
  attachmentReadSchema,
  workspaceHitSchema,
  workspaceSearchBodySchema,
} from './workspace-shapes.js';

export type { Mode } from './config.js';

/**
 * Where the excerpt came from (migration 021):
 *   - `fts_headline`  — ts_headline over the matched part (or the whole unit)
 *   - `vector_part`   — the head of the part the snippet was cut from
 *   - `unit_head`     — the head of the whole unit (no passage evidence)
 * A server that predates 021 sends nothing, which reads as `null`.
 */
export const SNIPPET_SOURCES = ['fts_headline', 'vector_part', 'unit_head'] as const;
export type SnippetSource = (typeof SNIPPET_SOURCES)[number];

export interface SearchRequest {
  q: string;
  course: string | null;
  mode: Mode;
  limit: number;
  /** Cosine floor on vector evidence; null sends none. */
  minSimilarity: number | null;
  /** Include files superseded by a newer version. Sent only when true. */
  includeSuperseded: boolean;
}

/** One retrieval unit (a `bb_file_text` row), normalised across the three modes. */
export interface MaterialHit {
  fileId: number;
  textId: number;
  courseId: string;
  bucket: string;
  fileName: string;
  unitKind: string;
  unitNo: number;
  /** RRF sum (hybrid only). Ordering only — ceiling 2/(k+1) ≈ 0.039 at k=50. */
  score: number | null;
  /** Real cosine similarity (hybrid, vector). Null in fts mode. */
  similarity: number | null;
  /** ts_rank (fts only). */
  rank: number | null;
  /** The part the snippet was cut from; null for a whole-unit snippet or an unembedded unit. */
  partNo: number | null;
  /** How the excerpt was produced. Null when the server predates migration 021. */
  snippetSource: SnippetSource | null;
  /** Matched passage (hybrid, fts) or the full unit text (vector). */
  excerpt: string;
}

export interface SearchResult {
  hits: MaterialHit[];
  /** True when the server echoed `min_similarity` — i.e. the v3 function applied the floor. */
  floorApplied: boolean;
}

export interface MaterialText {
  textId: number;
  unitKind: string;
  unitNo: number;
  charCount: number;
  text: string;
  file: {
    fileId: number;
    fileName: string;
    courseId: string;
    bucket: string;
    path: string | null;
  };
}

export interface CourseRow {
  id: string;
  title: string;
  kind: string | null;
}

export interface MaterialsClient {
  readonly description: string;
  search(request: SearchRequest): Promise<SearchResult>;
  getText(textId: number): Promise<MaterialText | null>;
  listCourses(): Promise<CourseRow[]>;
}

/** The workspace store's two reads, used by the batch entry and by nothing the model can call. */
export interface WorkspaceSearchRequest {
  q: string;
  kinds: readonly string[];
  /** Null means no course filter. */
  courses: readonly string[] | null;
  limit: number;
  /** Null sends no floor. */
  minSimilarity: number | null;
  /** 249: the Workspace request the runner is answering; its account is the one searched. */
  requestId?: number;
}

export interface WorkspaceClient {
  searchWorkspace(request: WorkspaceSearchRequest, timeoutMs?: number): Promise<WorkspaceHit[]>;
  /** With a request id (249) the read is that Workspace request's account's: another account's file reads as missing. */
  readAttachment(kind: AttachmentKind, id: number, maxChars: number, timeoutMs?: number, requestId?: number): Promise<AttachmentRead>;
}

// ---------------------------------------------------------------- schemas

const hitRow = z.object({
  file_id: z.number(),
  text_id: z.number(),
  // bb_files.course_id is nullable (a file whose Blackboard shell never mapped
  // to a course). One such unit must not turn a whole result set into an error.
  course_id: z.string().nullable(),
  bucket: z.string(),
  file_name: z.string(),
  unit_kind: z.string(),
  unit_no: z.number(),
  score: z.number().nullish(),
  similarity: z.number().nullish(),
  rank: z.number().nullish(),
  part_no: z.number().nullish(),
  // Free-form on the wire on purpose: an older server omits it and a future one
  // may add a label. Neither should turn a whole result set into an error, so
  // the value is narrowed to the known set in normaliseHit.
  snippet_source: z.string().nullish(),
  snippet: z.string().nullish(),
  text: z.string().nullish(),
});

const searchBody = z.object({
  results: z.array(z.unknown()),
  min_similarity: z.number().nullish(),
});

const fileJoin = z.object({
  id: z.number(),
  file_name: z.string(),
  course_id: z.string().nullable(),
  bucket: z.string(),
  path: z.string().nullable(),
});

const textRow = z.object({
  id: z.number(),
  unit_kind: z.string(),
  unit_no: z.number(),
  text: z.string(),
  char_count: z.number().nullable(),
  // PostgREST renders a many-to-one join as an object, but older configs and
  // ambiguous relationships yield a one-element array. Accept both.
  bb_files: z.union([fileJoin, z.array(fileJoin)]).nullable(),
});

const courseRow = z.object({
  id: z.string(),
  title_short: z.string().nullable(),
  kind: z.string().nullable(),
});

// ---------------------------------------------------------------- client

export interface SupabaseClientOptions {
  supabaseUrl: string;
  serviceKey: string;
  timeoutMs: number;
  fetchImpl?: typeof fetch;
}

const SEARCH_PATH = '/functions/v1/search';
const WORKSPACE_SEARCH_PATH = '/functions/v1/workspace-search';
const ATTACHMENT_READ_PATH = '/rest/v1/rpc/workspace_attachment_read';
/** 249: the read for the account of the Workspace request named. */
const ATTACHMENT_READ_FOR_REQUEST_PATH = '/rest/v1/rpc/workspace_attachment_read_for_request';

/**
 * PostgREST's own PGRST202 hint ("Perhaps you meant to call …") describes the
 * overload it found, which sends the reader off to change the caller. The real
 * fix is the migration the call was written for, and which one that is depends
 * on what the request asked for.
 */
const MISSING_FUNCTION_HINT =
  'No SQL function matched the call. Apply db/migrations/012_hybrid_similarity.sql (hybrid_search_file_text with p_min_similarity and a similarity column) and confirm the deployed search function matches supabase/functions/search/index.ts.';
const MISSING_FUNCTION_HINT_SUPERSEDED =
  'No SQL function matched the call. This request asked for include_superseded, which needs db/migrations/021_matched_snippets.sql (p_include_superseded on all three search functions) and the v4 search Edge Function. Apply 021 and redeploy, or drop include_superseded to search with the older signature.';
/** Rendered course id for a file with no course mapping. */
export const UNASSIGNED_COURSE = '(unassigned)';
/** 249: the point reads go through functions that read one account (db/migrations/249). */
const MATERIALS_TEXT_PATH = '/rest/v1/rpc/materials_text';
const MATERIALS_COURSES_PATH = '/rest/v1/rpc/materials_courses';

export class SupabaseMaterialsClient implements MaterialsClient, WorkspaceClient {
  readonly description: string;

  readonly #url: string;
  readonly #key: string;
  readonly #timeoutMs: number;
  readonly #fetch: typeof fetch;

  constructor(options: SupabaseClientOptions) {
    this.#url = options.supabaseUrl.replace(/\/+$/, '');
    this.#key = options.serviceKey;
    this.#timeoutMs = options.timeoutMs;
    this.#fetch = options.fetchImpl ?? globalThis.fetch;
    this.description = `bb2dash search Edge Function + PostgREST at ${this.#url}`;
  }

  async search(request: SearchRequest): Promise<SearchResult> {
    const body: Record<string, unknown> = {
      q: request.q,
      course: request.course,
      mode: request.mode,
      limit: request.limit,
    };
    if (request.minSimilarity !== null) body['min_similarity'] = request.minSimilarity;
    // Sent only when true, because false is already the server-side default:
    // there is nothing to say, and saying it would make a v3 function forward a
    // parameter its SQL functions do not have.
    if (request.includeSuperseded) body['include_superseded'] = true;

    const raw = await this.#request(
      SEARCH_PATH,
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(body),
      },
      request.includeSuperseded ? MISSING_FUNCTION_HINT_SUPERSEDED : MISSING_FUNCTION_HINT,
    );

    const parsed = searchBody.safeParse(raw);
    if (!parsed.success) {
      throw new ApiError(
        'The search function returned an unexpected shape (no `results` array).',
        'The deployed `search` Edge Function may be out of sync with supabase/functions/search/index.ts. Redeploy it.',
      );
    }

    const hits = parsed.data.results.map((row, index) => {
      const hit = hitRow.safeParse(row);
      if (!hit.success) {
        throw new ApiError(
          `Result ${index + 1} from the search function has an unexpected shape: ${hit.error.issues.map((i) => `${i.path.join('.')} ${i.message}`).join('; ')}.`,
          'The SQL functions (migrations 010–012) and the deployed `search` Edge Function must agree on column names. Check both.',
        );
      }
      return normaliseHit(hit.data);
    });

    return { hits, floorApplied: parsed.data.min_similarity !== undefined };
  }

  async getText(textId: number): Promise<MaterialText | null> {
    // 249: through materials_text, which reads one account (the operator's, for this key), not
    // the table, which the service key reads across every account.
    const raw = await this.#request(MATERIALS_TEXT_PATH, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ p_text_id: textId }),
    });

    const rows = z.array(textRow).safeParse(raw);
    if (!rows.success) {
      throw new ApiError(
        'materials_text returned an unexpected shape.',
        'Check public.materials_text (db/migrations/249_tenancy_bridge_off.sql) against the textRow schema in src/client.ts.',
      );
    }
    const row = rows.data[0];
    if (!row) return null;

    const file = Array.isArray(row.bb_files) ? row.bb_files[0] : row.bb_files;
    if (!file) {
      throw new ApiError(
        `bb_file_text ${textId} has no parent bb_files row.`,
        'Every text unit should reference a file (bb_file_text.file_id is NOT NULL). Inspect the row directly.',
      );
    }

    return {
      textId: row.id,
      unitKind: row.unit_kind,
      unitNo: row.unit_no,
      charCount: row.char_count ?? row.text.length,
      text: row.text,
      file: {
        fileId: file.id,
        fileName: file.file_name,
        courseId: file.course_id ?? UNASSIGNED_COURSE,
        bucket: file.bucket,
        path: file.path,
      },
    };
  }

  async listCourses(): Promise<CourseRow[]> {
    // 249: one account's courses (materials_courses), ordered by id.
    const raw = await this.#request(MATERIALS_COURSES_PATH, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: '{}',
    });
    const rows = z.array(courseRow).safeParse(raw);
    if (!rows.success) {
      throw new ApiError('courses returned an unexpected shape.', 'Check the columns id, title_short, kind on public.courses.');
    }
    return rows.data.map((row) => ({ id: row.id, title: row.title_short ?? row.id, kind: row.kind }));
  }

  async searchWorkspace(request: WorkspaceSearchRequest, timeoutMs?: number): Promise<WorkspaceHit[]> {
    const body: Record<string, unknown> = {
      q: request.q,
      kinds: request.kinds,
      courses: request.courses,
      limit: request.limit,
    };
    if (request.minSimilarity !== null) body['min_similarity'] = request.minSimilarity;
    // 249: the search reads the account of the Workspace request the runner is answering.
    if (request.requestId !== undefined) body['request_id'] = request.requestId;

    const raw = await this.#request(
      WORKSPACE_SEARCH_PATH,
      { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) },
      MISSING_FUNCTION_HINT,
      timeoutMs,
    );
    const parsed = workspaceSearchBodySchema.safeParse(raw);
    if (!parsed.success) {
      throw new ApiError(
        'The workspace search function returned an unexpected shape (no `results` array).',
        'The deployed `workspace-search` Edge Function may be out of sync with supabase/functions/workspace-search. Redeploy it.',
      );
    }
    return parsed.data.results.map((row, index) => {
      const hit = workspaceHitSchema.safeParse(row);
      if (!hit.success) {
        throw new ApiError(
          `Result ${index + 1} from the workspace search has an unexpected shape: ${hit.error.issues.map((i) => `${i.path.join('.')} ${i.message}`).join('; ')}.`,
          'workspace_search (migration 192) and the deployed `workspace-search` function must agree on column names.',
        );
      }
      return hit.data;
    });
  }

  async readAttachment(
    kind: AttachmentKind,
    id: number,
    maxChars: number,
    timeoutMs?: number,
    requestId?: number,
  ): Promise<AttachmentRead> {
    const args: Record<string, unknown> = { p_kind: kind, p_id: id, p_max_chars: maxChars };
    if (requestId !== undefined) args['p_request_id'] = requestId;
    const raw = await this.#request(
      requestId !== undefined ? ATTACHMENT_READ_FOR_REQUEST_PATH : ATTACHMENT_READ_PATH,
      {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(args),
      },
      MISSING_FUNCTION_HINT,
      timeoutMs,
    );
    const parsed = attachmentReadSchema.safeParse(raw);
    if (!parsed.success) {
      throw new ApiError(
        'workspace_attachment_read returned an unexpected shape.',
        'Check db/migrations/192_workspace_search.sql against workspace/test/fixtures/contract24/attachment-read.json.',
      );
    }
    return parsed.data;
  }

  // -------------------------------------------------------------- transport

  async #request(
    path: string,
    init: RequestInit,
    missingFunctionHint = MISSING_FUNCTION_HINT,
    timeoutMs: number = this.#timeoutMs,
  ): Promise<unknown> {
    const url = `${this.#url}${path}`;
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);

    // The timer stays armed until the BODY has been read: a server that sends
    // headers and then stalls the stream would otherwise hang past the timeout.
    let response: Response;
    let text: string;
    try {
      response = await this.#fetch(url, {
        ...init,
        headers: {
          Authorization: `Bearer ${this.#key}`,
          apikey: this.#key,
          Accept: 'application/json',
          ...(init.headers as Record<string, string> | undefined),
        },
        signal: controller.signal,
      });
      text = await response.text();
    } catch (cause) {
      if (isAbort(cause)) {
        throw new ApiError(
          `Request to ${path} timed out after ${timeoutMs} ms.`,
          'The first search after an idle period loads gte-small inside the Edge Function (~1.5 s); anything slower is a network or project problem. Raise BB2DASH_TIMEOUT_MS if the project is merely slow.',
          null,
          { cause },
        );
      }
      throw new ApiError(
        `Request to ${path} failed: ${messageOf(cause)}`,
        'Check SUPABASE_URL and network connectivity to the Supabase project. The host must be reachable over https.',
        null,
        { cause },
      );
    } finally {
      clearTimeout(timer);
    }

    let payload: unknown = null;
    if (text.length > 0) {
      try {
        payload = JSON.parse(text);
      } catch {
        payload = { message: text.slice(0, 300) };
      }
    }

    if (!response.ok) throw errorFor(response.status, path, payload, missingFunctionHint);
    return payload;
  }
}

// ---------------------------------------------------------------- helpers

function normaliseHit(row: z.infer<typeof hitRow>): MaterialHit {
  return {
    fileId: row.file_id,
    textId: row.text_id,
    courseId: row.course_id ?? UNASSIGNED_COURSE,
    bucket: row.bucket,
    fileName: row.file_name,
    unitKind: row.unit_kind,
    unitNo: row.unit_no,
    score: row.score ?? null,
    similarity: row.similarity ?? null,
    rank: row.rank ?? null,
    partNo: row.part_no ?? null,
    snippetSource: toSnippetSource(row.snippet_source),
    excerpt: row.snippet ?? row.text ?? '',
  };
}

/** Narrow the wire value to the known set; anything else reads as absent. */
function toSnippetSource(value: string | null | undefined): SnippetSource | null {
  return SNIPPET_SOURCES.includes(value as SnippetSource) ? (value as SnippetSource) : null;
}

function isAbort(cause: unknown): boolean {
  return (cause as { name?: string } | null)?.name === 'AbortError';
}

function messageOf(cause: unknown): string {
  return cause instanceof Error ? cause.message : String(cause);
}

/** Map an HTTP failure to an ApiError whose hint names the likely fix. */
function errorFor(status: number, path: string, payload: unknown, missingFunctionHint: string): ApiError {
  const body = (payload ?? {}) as { error?: unknown; message?: unknown; msg?: unknown; code?: unknown; hint?: unknown; details?: unknown };
  const detail = [body.error, body.message, body.msg].find((v) => typeof v === 'string' && v.length > 0) as string | undefined;
  const code = typeof body.code === 'string' && body.code.length > 0 ? body.code : null;
  const serverHint = typeof body.hint === 'string' && body.hint.length > 0 ? body.hint : null;

  const summary = `${path} returned HTTP ${status}${detail ? `: ${detail}` : ''}${code ? ` (code ${code})` : ''}`;
  const isFunction = path.startsWith('/functions/');
  const functionName = isFunction ? (path.split('/')[3] ?? 'search') : 'search';

  let hint: string;
  if (code === 'PGRST202' || code === '42883') {
    hint = missingFunctionHint;
  } else if (serverHint) {
    hint = serverHint;
  } else if (status === 401 || status === 403) {
    hint = 'The key was rejected. SUPABASE_SERVICE_ROLE must be the bb2dash sb_secret_… key (or legacy service-role JWT); the publishable key cannot read bb_file_text or call `search` behind verify_jwt.';
  } else if (status === 404) {
    hint = isFunction
      ? `The \`${functionName}\` Edge Function is not deployed on this project. Deploy supabase/functions/${functionName} (e.g. \`supabase functions deploy ${functionName} --project-ref goultdzqcavefcgnifdy\`).`
      : 'The table or relationship is missing. Apply db/migrations 005–012 to this project, and check SUPABASE_URL names bb2dash.';
  } else if (status >= 500) {
    hint = isFunction
      ? 'The search function raised. If the message names hybrid_search_file_text or a missing column, apply db/migrations/012_hybrid_similarity.sql; if it mentions the model or WORKER_RESOURCE_LIMIT, retry — the Edge Runtime was cold.'
      : 'PostgREST failed upstream. Retry once; if it persists, check the project status in the Supabase dashboard.';
  } else {
    hint = 'Inspect the response detail above; the request shape is fixed in src/client.ts.';
  }

  return new ApiError(summary, hint, status);
}
