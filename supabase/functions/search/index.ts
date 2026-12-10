// bb2dash :: edge function `search`
// The hub's retrieval API over the harvested Blackboard corpus.
//
// POST { q: string, course?: string, mode?: 'fts'|'vector'|'hybrid', limit?: number,
//        min_similarity?: number, include_superseded?: boolean }
//   fts     -> rpc search_file_text(q, p_course, p_limit)            [migrations 010, 021, 024]
//   vector  -> embed q with gte-small, rpc match_file_text(...)      [migrations 011, 021]
//   hybrid  -> embed q, rpc hybrid_search_file_text(...)             [migrations 012/013, 021, 024, 025]
// -> { mode, q, course, min_similarity, count, results }
//
// WHAT A ROW HOLDS DEPENDS ON THE MODE. This file computes none of it: the SQL functions build
// the rows and they are passed through untouched (vector mode only filters, collapses and
// trims them). Every mode carries file_id, text_id, course_id, bucket, file_name, unit_kind and
// unit_no; beyond that:
//   fts     `rank` and `snippet`, a plain-text ts_headline over the WHOLE unit. No score,
//           similarity, part_no or snippet_source.
//   vector  `part_no` (the nearest part; the SQL returns one row per embedding part and this
//           file keeps each unit's best one), `similarity` (cosine) and `text`, the unit's full
//           text. No score, snippet or snippet_source.
//   hybrid  `score` (an RRF rank sum, ordering only), `similarity` (real cosine, null for an
//           unembedded unit), `snippet` (the matched passage, plain text), `snippet_source`
//           ('fts_headline' | 'vector_part' | 'unit_head') and `part_no`, THE PART THE SNIPPET
//           WAS CUT FROM. For a keyword hit that is the highest-ts_rank part whose slice
//           satisfies the tsquery (ties: the vector-best part if it covers, then the lower
//           part_no; migration 025); null when no part does (the snippet is then a headline
//           over the whole unit) and null for an unembedded unit.
// A snippet cut after a `[notes]` speaker-note marker starts with "[notes] " so client
// scrubbers still fire (024).
//
// include_superseded (boolean, default false; migration 021). bb_files.superseded_by
// marks a document that a newer version replaced — four IST.466 schedule versions, two rosters.
// By default all three modes hide those rows, so a query gets the one current document instead
// of a rank list of near-identical drafts. Pass true only to search history deliberately.
//
// min_similarity (0..1, optional) is a cosine floor on the VECTOR evidence. Measured on this
// corpus 2026-09-09: relevant hits 0.83-0.92, nonsense English 0.75-0.77, so 0.78 is the
// recommended default for agent callers. It is not applied server-side by default — omit it and
// no floor applies at all — because the Materials cmd-K overlay may prefer "always show
// something". In hybrid mode it is forwarded to the SQL function, which gates only the vector
// arm and still returns literal keyword hits (with their real similarity) below the floor. In
// vector mode there is no keyword arm, so it simply filters the ranked list. fts ignores it.
//
// The query string is embedded RAW — no "{course} {bucket} — {file_name}: " context header.
// That header is a corpus-side construct (see PLAN_EMBEDDING_POC.md, chunking policy); prefixing
// the query with it would push the query vector away from the passage vectors, not toward them.
//
// ONE ACCOUNT (Phase 28, migration 249). The function holds no service key. It forwards the
// caller's own token to `search_files`, which runs the mode's SQL function for one account: the
// signed-in caller's (the web app), or the operator's when the caller holds the service key (the
// materials server in Claude Code and the apply container, the operator's own tools). An anon
// token is refused by the grant (42501, answered 403). Before 249 every mode ran with the service
// role, which row security does not scope.

import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.45.4";

const MODEL = "gte-small";
const MODES = ["fts", "vector", "hybrid"] as const;
const DEFAULT_LIMIT = 10;
const MAX_LIMIT = 100;
// vector mode returns one row per embedded PART; over-fetch so that collapsing
// to one row per unit and applying the floor still leaves `limit` units.
const VECTOR_OVERFETCH = 4;
type Mode = (typeof MODES)[number];

const JSON_HEADERS = {
  "Content-Type": "application/json",
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: JSON_HEADERS });

// One session per isolate — model load is the expensive part, reuse it across requests.
const embedder = new Supabase.ai.Session(MODEL);

/** A client that speaks to the database as the caller: their token, their apikey, nothing of ours. */
function callerClient(req: Request) {
  const authorization = req.headers.get("authorization");
  const apikey = req.headers.get("apikey") ?? Deno.env.get("SUPABASE_ANON_KEY")!;
  return createClient(Deno.env.get("SUPABASE_URL")!, apikey, {
    auth: { persistSession: false, autoRefreshToken: false },
    global: { headers: authorization ? { Authorization: authorization } : {} },
  });
}

async function embed(q: string): Promise<number[]> {
  const v = await embedder.run(q, { mean_pool: true, normalize: true });
  return Array.from(v as number[]);
}

/** Parse the optional floor. Returns null when absent, or an error string when malformed. */
function parseMinSimilarity(raw: unknown): { value: number | null; error?: string } {
  if (raw === undefined || raw === null) return { value: null };
  // typeof, not Number(): `true`, "" and [] would otherwise coerce to a valid floor.
  if (typeof raw !== "number" || !Number.isFinite(raw) || raw < 0 || raw > 1) {
    return { value: null, error: "min_similarity must be a number between 0 and 1" };
  }
  return { value: raw };
}

/** Parse the optional superseded switch. Absent means false; a non-boolean is rejected. */
function parseIncludeSuperseded(raw: unknown): { value: boolean; error?: string } {
  if (raw === undefined || raw === null) return { value: false };
  // typeof, not truthiness: "false" and 0 would otherwise silently mean something.
  if (typeof raw !== "boolean") {
    return { value: false, error: "include_superseded must be a boolean" };
  }
  return { value: raw };
}

/** Parse the optional limit: a finite number, truncated and clamped to 1..MAX_LIMIT. */
function parseLimit(raw: unknown): { value: number; error?: string } {
  if (raw === undefined || raw === null) return { value: DEFAULT_LIMIT };
  if (typeof raw !== "number" || !Number.isFinite(raw)) {
    return { value: DEFAULT_LIMIT, error: "limit must be a number" };
  }
  return { value: Math.min(MAX_LIMIT, Math.max(1, Math.trunc(raw))) };
}

/** Keep the best-ranked row per text unit. Rows arrive sorted by distance. */
function bestPartPerUnit<T extends { text_id: number }>(rows: T[]): T[] {
  const seen = new Set<number>();
  return rows.filter((row) => (seen.has(row.text_id) ? false : (seen.add(row.text_id), true)));
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: JSON_HEADERS });
  if (req.method !== "POST") {
    return json({ error: "method not allowed; POST a JSON body" }, 405);
  }

  let body: Record<string, unknown>;
  try {
    const parsed: unknown = await req.json();
    if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) {
      return json({ error: "request body must be a JSON object" }, 400);
    }
    body = parsed as Record<string, unknown>;
  } catch {
    return json({ error: "request body must be JSON" }, 400);
  }

  const q = typeof body.q === "string" ? body.q.trim() : "";
  if (!q) return json({ error: "missing required field: q (non-empty string)" }, 400);

  const course = typeof body.course === "string" && body.course.trim()
    ? body.course.trim()
    : null;

  const mode = (typeof body.mode === "string" ? body.mode : "hybrid") as Mode;
  if (!MODES.includes(mode)) {
    return json({ error: `invalid mode '${mode}'; expected one of ${MODES.join(", ")}` }, 400);
  }

  const limitParsed = parseLimit(body.limit);
  if (limitParsed.error) return json({ error: limitParsed.error }, 400);
  const limit = limitParsed.value;

  const floor = parseMinSimilarity(body.min_similarity);
  if (floor.error) return json({ error: floor.error }, 400);
  const minSimilarity = floor.value;

  const superseded = parseIncludeSuperseded(body.include_superseded);
  if (superseded.error) return json({ error: superseded.error }, 400);
  const includeSuperseded = superseded.value;

  if (!req.headers.get("authorization")) {
    return json({ error: "sign in first: no Authorization header" }, 401);
  }
  const supabase = callerClient(req);

  try {
    let results: unknown[] = [];

    // One RPC for every mode (249). Its arguments are all named and all defaulted, so an absent
    // floor or superseded switch is simply the SQL default.
    const args: Record<string, unknown> = {
      p_mode: mode,
      p_q: mode === "vector" ? null : q,
      p_query_embedding: mode === "fts" ? null : await embed(q),
      p_model: MODEL,
      p_course: course,
      p_limit: mode === "vector" ? Math.min(MAX_LIMIT * VECTOR_OVERFETCH, limit * VECTOR_OVERFETCH) : limit,
      p_include_superseded: includeSuperseded,
    };
    if (mode === "hybrid" && minSimilarity !== null) args.p_min_similarity = minSimilarity;
    const { data, error } = await supabase.rpc("search_files", args);
    if (error) throw error;

    if (mode === "vector") {
      let rows = (data ?? []) as Array<{ text_id: number; similarity: number }>;
      if (minSimilarity !== null) {
        rows = rows.filter((r) => typeof r.similarity === "number" && r.similarity >= minSimilarity);
      }
      results = bestPartPerUnit(rows).slice(0, limit);
    } else {
      results = data ?? [];
    }

    return json({
      mode,
      q,
      course,
      min_similarity: minSimilarity,
      count: results.length,
      results,
    });
  } catch (err) {
    // Full detail goes to the function log; the caller gets the code and a short
    // message, not SQL signatures, column names or PostgREST's overload hints.
    const e = err as { message?: string; code?: string; details?: string; hint?: string };
    console.error("search failed", {
      mode,
      course,
      message: e?.message ?? String(err),
      code: e?.code ?? null,
      details: e?.details ?? null,
      hint: e?.hint ?? null,
    });
    return json(
      {
        mode,
        q,
        course,
        error: e?.code === "42501" ? "not allowed to search" : "search failed" + (e?.code ? ` (code ${e.code})` : ""),
        code: e?.code ?? null,
      },
      e?.code === "42501" ? 403 : 500,
    );
  }
});
