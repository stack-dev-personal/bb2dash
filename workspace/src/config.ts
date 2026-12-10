/**
 * The runner's constants (brief 102, Contract, "The runner" and "Heartbeat, health and shutdown").
 * Every number the loop, the provider and the healthcheck share is named here, with the start-up
 * guards: the key guard, the runner DSN's checks, the pinned CA and the per-answer budget.
 */

import fs from 'node:fs';

/** The one CLI version the image pins and the fixtures are recorded on; the init-line check compares against it. */
export const CLAUDE_CODE_VERSION = '2.1.289';

/** The CLI, found on PATH and spawned as an argv array, never through a shell. */
export const CLAUDE_BIN = 'claude';

/** In-image paths: the seam with the image (pinned by test/mcp-config.test.ts). */
export const PATHS = Object.freeze({
  /** The runner's own directory: created by the entrypoint, 0700, owned by `node`. */
  runDir: '/run/workspace',
  /** An MCP config with no server, written at start (mode 0600): the planning, summary and rolling turns start with it. */
  mcpNone: '/run/workspace/mcp-none.json',
  /** The materials package's batch entry: the runner's search, one JSON object in and one out. */
  batchEntry: '/app/mcp-materials/dist/batch.js',
  /** Touched after every successful heartbeat; the healthcheck reads its age. */
  aliveFile: '/run/workspace/alive',
  settings: '/app/workspace/claude/settings.json',
  /** The planner tool server (Phase 25b): credential-free, started by the CLI for an answering turn. */
  plannerServer: '/app/workspace/dist/propose/planner-server.js',
  systemPrompt: '/app/workspace/prompts/system.md',
  /** The folder of the prompt files: system, the two format rules, plan, summary and rolling. */
  promptsDir: '/app/workspace/prompts',
  /** The CLI's working directory: empty, so no project settings or memory files load. */
  turnCwd: '/app/turn',
  runnerDbUrlSecret: '/run/secrets/workspace_runner_db_url',
  oauthTokenSecret: '/run/secrets/claude_oauth_token',
  /** Phase 30, optional: the app's own Anthropic API key, for owners in app_key mode. */
  anthropicAppKeySecret: '/run/secrets/anthropic_app_api_key',
  /** Phase 30, optional: the runner's sealed-box key pairs by key_id, JSON (`secrets/keys.ts`). */
  aiBoxKeysSecret: '/run/secrets/workspace_ai_box_keys',
  /** The CA the pooler's certificate is verified against, unless DB_CA_FILE_ENV names another file. */
  dbCaFile: '/app/certs/prod-ca.crt',
});

/** The two values the materials server and the batch entry are started with; the key is named by file, never held. */
export const MATERIALS_ENV = Object.freeze({
  SUPABASE_URL: 'https://goultdzqcavefcgnifdy.supabase.co',
  SUPABASE_SERVICE_ROLE_FILE: '/run/secrets/bb2dash_mcp_service_key',
});

/**
 * The proxy settings a child that fetches must carry (Phase 25a): compose sets them on the service,
 * the firewall refuses tcp/443 to every address, and the egress proxy is the only way out. A child
 * started with an env of its own (the search batch, an MCP server) gets these copied from the
 * parent's; without them its fetch would go direct and be refused.
 */
export const PROXY_ENV_NAMES = Object.freeze(['HTTPS_PROXY', 'NO_PROXY', 'NODE_USE_ENV_PROXY'] as const);

/** The parent's proxy settings that are set and not empty, by name; nothing else. */
export function proxyEnv(env: Readonly<Record<string, string | undefined>>): Record<string, string> {
  const carried: Record<string, string> = {};
  for (const name of PROXY_ENV_NAMES) {
    const value = env[name];
    if (value !== undefined && value !== '') carried[name] = value;
  }
  return carried;
}

/** Names the file that holds the pinned CA (PEM); PATHS.dbCaFile when it is not set. */
export const DB_CA_FILE_ENV = 'WORKSPACE_DB_CA_FILE';

/** How often the runner asks for the next queued request. */
export const POLL_INTERVAL_MS = 2000;
/** One turn at a time per runner: the plan's limits are shared with the owner's own sessions. */
export const TURN_CONCURRENCY = 1;
/**
 * At most this many requests are claimed at once ACROSS runners (Phase 25b, Stack's answer 5: two
 * answers at once, cap 2): `workspace_claim_v3`'s p_max_open (migration 202). Each runner still
 * answers one turn at a time (TURN_CONCURRENCY), so two runners give two answers at once.
 */
export const MAX_OPEN_CLAIMS = 2;
/**
 * Names the runner (Phase 25b): compose sets it per service as `<project>-<service>`
 * (`bb2dash-workspace`, `bb2dash-workspace-2` live), so the name survives a recreated container,
 * whose hostname is new, and a test project's runner never shares a live one (review R2-2). The
 * database closes a request still claimed under the caller's own name as its dead turn, so each
 * runner's name must be its own and stable. Unset or empty: the hostname, as before.
 */
export const RUNNER_NAME_ENV = 'WORKSPACE_RUNNER_NAME';
/** Answer text is sent to the page in flushes this far apart. */
export const STREAM_FLUSH_MS = 250;
/** With no text flushed for this long, the runner asks whether the request is still claimed. */
export const CANCEL_POLL_MS = 2000;
/** A turn is killed here, under the database's 10-minute stale-claim sweep. */
export const TURN_TIMEOUT_MS = 8 * 60 * 1000;
/** After its `result` line the CLI gets this long to exit; then it is killed and the result is kept. */
export const RESULT_EXIT_GRACE_MS = 10_000;
/** The heartbeat's own timer, during turns too. */
export const HEARTBEAT_MS = 30_000;
/** With no heartbeat success for this long the runner exits non-zero, so the container restarts. */
export const DB_WATCHDOG_MS = 180_000;
/** The healthcheck passes while the alive file is younger than this. */
export const HEALTH_MAX_AGE_MS = 90_000;

/**
 * `workspace_finish()`, and `workspace_begin()` before it, are tried again for this long when the
 * database fails them, so a finished answer outlives a short outage. A turn is killed at
 * TURN_TIMEOUT_MS from its start and the last finish try is made at most this much later, so the
 * runner closes the request inside the database's 10-minute claim (ruling X1). Under
 * DB_WATCHDOG_MS; the watchdog does not end the process while a finish is inside this window.
 */
export const FINISH_RETRY_MS = 110_000;
/** The wait before the second try; each later wait is twice the one before it. */
export const FINISH_BACKOFF_FIRST_MS = 1000;
/** No wait between two tries is longer than this. */
export const FINISH_BACKOFF_MAX_MS = 15_000;

/** The kernel's limit on one argument; the assembled prompt stays under it (target 128,000 bytes). */
export const ARG_MAX_BYTES = 131_072;

/** `workspace_stream()` refuses a delta longer than this; the runner splits first. */
export const STREAM_DELTA_MAX_CHARS = 16_000;
/** `workspace_finish()` stores at most this much content; the runner cuts first and logs. */
export const CONTENT_MAX_CHARS = 100_000;
/** Only the first calls of a turn are stored, in call order. */
export const TOOL_CALLS_MAX = 20;
/** A stored tool call's `query` is cut here. */
export const TOOL_QUERY_MAX_CHARS = 200;
/** The character the database cannot store in text, and that no secret saved as text holds. */
export const NUL = '\u0000';

/** The per-answer cost cap (`WORKSPACE_TURN_BUDGET_USD`): its default and the range it is refused outside. */
export const TURN_BUDGET_DEFAULT_USD = 1.0;
export const TURN_BUDGET_MIN_USD = 0.01;
export const TURN_BUDGET_MAX_USD = 1.0;
export const TURN_BUDGET_ENV = 'WORKSPACE_TURN_BUDGET_USD';

/** The planning turn: its own cap, its time, and the smallest budget under which it still runs (brief 109, Cost and time). */
export const PLAN_BUDGET_USD = 0.05;
export const PLAN_TIMEOUT_MS = 20_000;
export const PLAN_MIN_TURN_BUDGET_USD = 0.1;
/** A summary or rolling turn in the background: outside any answer's cap. */
export const BACKGROUND_TURN_BUDGET_USD = 0.05;
/** The planning model is the cheap tier's. */
export const PLAN_MODEL = 'haiku';
/**
 * `WORKSPACE_AI_ROUTER` (Phase 30): `on` routes every request and job by its owner's AI mode
 * (migration 263 must be applied); anything else, or unset, keeps the operator's CLI path for every turn,
 * as before Phase 30. Off by default so an image built from this code changes nothing until the cut-over.
 */
export const AI_ROUTER_ENV = 'WORKSPACE_AI_ROUTER';
/** `WORKSPACE_MEMORY_JOBS`: `on` asks for memory jobs too; anything else, or unset, is off. */
export const MEMORY_JOBS_ENV = 'WORKSPACE_MEMORY_JOBS';

/**
 * The O-2 switch. True: the budget recording (`test/fixtures/claude-stream-budget-stop.jsonl`)
 * showed the CLI stopping a turn at `--max-budget-usd`. It is set false only if a recording ends
 * `success` with two or more turns and a cost above the cap; the runner then appends
 * NO_CAP_SENTENCE as the stored answer's last line.
 */
export const BUDGET_CAP_HOLDS = true;
export const NO_CAP_SENTENCE = 'No per-answer cost limit applies to this answer.';

/**
 * Variables the runner refuses to start with. An API key, an auth token and the provider switches
 * outrank the OAuth token, so a turn would be billed elsewhere; a base URL would send the token to
 * another host; simple mode never reads the token.
 */
export const REFUSED_ENV_NAMES = ['ANTHROPIC_API_KEY', 'ANTHROPIC_AUTH_TOKEN', 'ANTHROPIC_BASE_URL', 'CLAUDE_CODE_SIMPLE'] as const;
export const REFUSED_ENV_PREFIX = 'CLAUDE_CODE_USE_';

const TRANSACTION_POOLER_PORT = '6543';
/** Port 0 as a URL spells it. The driver reads it as no port and takes `PGPORT` or its own default. */
const NO_PORT = '0';
/**
 * The sslmodes a DSN may carry. None of them decides how the connection is made: the runner
 * verifies the pooler's certificate against the pinned CA whatever the DSN says (`db.ts`). A mode
 * that asks for less (`no-verify` among them) is refused, so the stored secret never reads as if
 * less were in force.
 */
const SSLMODE_ALLOWED = new Set(['require', 'verify-ca', 'verify-full']);
const PEM_CERTIFICATE_HEADER = '-----BEGIN CERTIFICATE-----';
/** The byte-order mark an editor may put in front of a file's text, by its code point. */
const BYTE_ORDER_MARK = String.fromCharCode(0xfeff);
const withoutMark = (text: string): string => (text.startsWith(BYTE_ORDER_MARK) ? text.slice(BYTE_ORDER_MARK.length) : text);
/** Dollars with at most two decimals: the flag is written with two, so a third would reach the CLI rounded. */
const BUDGET_SHAPE = /^\d+(\.\d{1,2})?$/;
const RUNNER_NAME_PREFIX = 'workspace@';
/**
 * A runner name: 1 to 63 lowercase letters, digits and hyphens, a letter or digit at each end (a DNS
 * label's shape). Compose gives `<project>-<service>` (review R2-2): `bb2dash-workspace` live, the test
 * project's own name first in a test project, so a test runner never claims under a live name.
 */
const RUNNER_NAME_SHAPE = /^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/;
const DSN_SECRET_NAME = 'workspace_runner_db_url';
const TOKEN_SECRET_NAME = 'claude_oauth_token';

/** A start-up refusal. Its message names a variable or a file, never a value. */
export class ConfigError extends Error {
  constructor(message: string) {
    super(message);
    this.name = 'ConfigError';
  }
}

export type Env = Readonly<Record<string, string | undefined>>;
/** A file's text, or null when it does not exist. */
export type ReadFile = (file: string) => string | null;

/** The one file reader for secrets: the text, or null when the file does not exist. Any other failure names the path, never the contents. */
export function readTextOrNull(file: string): string | null {
  try {
    return fs.readFileSync(file, 'utf8');
  } catch (error) {
    const code = (error as { code?: unknown })?.code;
    if (code === 'ENOENT') return null;
    throw new ConfigError(`cannot read ${file}: ${typeof code === 'string' ? code : 'unreadable'}`);
  }
}

/** The refused variables that are set, an empty value included, in the environment's own order. */
export function refusedEnvNames(env: Env): string[] {
  return Object.keys(env).filter(
    (name) => env[name] !== undefined && ((REFUSED_ENV_NAMES as readonly string[]).includes(name) || name.startsWith(REFUSED_ENV_PREFIX)),
  );
}

/** The key guard: the runner answers on the subscription token or not at all. */
export function assertSubscriptionEnv(env: Env): void {
  const refused = refusedEnvNames(env);
  if (refused.length > 0) {
    throw new ConfigError(`refusing to start with ${refused.join(', ')} set: the Workspace runs on the subscription token only`);
  }
}

/**
 * A secret file's value without the byte-order mark and line ends an editor may have added.
 *
 * A value that holds a NUL character is refused (ruling Z1): a file saved as UTF-16 reads that way,
 * and node quotes a value with a NUL in the error it throws when a child is started with it.
 * `source` names the secret and its file in the refusal; nothing of the value is in it.
 */
export function cleanSecret(raw: string, source: string): string {
  if (raw.includes(NUL)) {
    throw new ConfigError(`${source} holds a NUL character: save the file as plain UTF-8 text (a file saved as UTF-16 reads this way)`);
  }
  return raw.replace(/^\uFEFF/, '').replace(/[\r\n]/g, '').trim();
}

/**
 * `WORKSPACE_TURN_BUDGET_USD` in dollars: 1.00 when unset, refused outside 0.01 to 1.00 and with a
 * third decimal, so `--max-budget-usd` receives the amount as it was written.
 */
export function parseTurnBudget(raw: string | undefined): number {
  const value = (raw ?? '').trim();
  if (value === '') return TURN_BUDGET_DEFAULT_USD;
  const dollars = BUDGET_SHAPE.test(value) ? Number(value) : Number.NaN;
  if (!Number.isFinite(dollars) || dollars < TURN_BUDGET_MIN_USD || dollars > TURN_BUDGET_MAX_USD) {
    const range = `${TURN_BUDGET_MIN_USD.toFixed(2)} to ${TURN_BUDGET_MAX_USD.toFixed(2)}`;
    throw new ConfigError(`${TURN_BUDGET_ENV} must be an amount from ${range} with at most two decimals`);
  }
  return dollars;
}

/**
 * `WORKSPACE_RUNNER_NAME`, trimmed: refused unless it has a runner name's shape. The message names
 * the variable and the rule, never the value.
 */
export function parseRunnerName(raw: string): string {
  const name = raw.trim();
  if (!RUNNER_NAME_SHAPE.test(name)) {
    throw new ConfigError(`${RUNNER_NAME_ENV} must be 1 to 63 lowercase letters, digits and hyphens, with a letter or digit at each end`);
  }
  return name;
}

/** The name the runner claims and beats under: WORKSPACE_RUNNER_NAME when it is set and not empty, else the hostname. */
function runnerNameOf(env: Env, hostname: string): string {
  const raw = env[RUNNER_NAME_ENV] ?? '';
  return `${RUNNER_NAME_PREFIX}${raw.trim() === '' ? hostname : parseRunnerName(raw)}`;
}

/**
 * The session pooler (never the transaction pooler on 6543, never port 0) with an sslmode that asks
 * for an encrypted, verified connection, and with every part `db.ts` connects from there and
 * readable. The check reads what the secret says; what is enforced is in `db.ts`, which verifies
 * against the pinned CA whatever the DSN says.
 */
export function assertRunnerDsn(dsn: string): string {
  let url: URL;
  try {
    url = new URL(dsn);
  } catch {
    throw new ConfigError(`${DSN_SECRET_NAME} is not a postgresql:// URL`);
  }
  if (url.port === TRANSACTION_POOLER_PORT) {
    throw new ConfigError(`${DSN_SECRET_NAME} points at port 6543, the transaction pooler; use the session pooler on 5432`);
  }
  if (url.port === NO_PORT) {
    throw new ConfigError(`${DSN_SECRET_NAME} points at port 0, which is no port; use the session pooler on 5432`);
  }
  // The connection is made from these parts alone, so each must be there (`db.ts`, `dsnParts`).
  const parts = { host: url.hostname, user: url.username, password: url.password, database: url.pathname.replace(/^\//, '') };
  for (const name of ['host', 'user', 'password', 'database'] as const) {
    if (parts[name] === '') throw new ConfigError(`${DSN_SECRET_NAME} names no ${name}`);
  }
  // `dsnParts` percent-decodes these three on every connect: what it could not read is refused here, once, at start.
  try {
    for (const name of ['user', 'password', 'database'] as const) decodeURIComponent(parts[name]);
  } catch {
    throw new ConfigError(`${DSN_SECRET_NAME} holds a part that is not percent-encoded text`);
  }
  const sslmode = url.searchParams.get('sslmode')?.trim().toLowerCase() ?? null;
  if (sslmode === null) throw new ConfigError(`${DSN_SECRET_NAME} names no sslmode; append ?sslmode=verify-full`);
  if (!SSLMODE_ALLOWED.has(sslmode)) {
    throw new ConfigError(`${DSN_SECRET_NAME} sets an sslmode that asks for less than an encrypted, verified connection; use sslmode=verify-full`);
  }
  return dsn;
}

/**
 * The pinned CA, read at start (ruling V1, SR-1): the PEM text of the file DB_CA_FILE_ENV names, or
 * of PATHS.dbCaFile. A file that is missing, empty or holds no certificate stops the start: the
 * runner never connects without it. The message names the file and the variable, never the text.
 */
export function readDbCa(env: Env, readFile: ReadFile): string {
  const named = (env[DB_CA_FILE_ENV] ?? '').trim();
  const file = named === '' ? PATHS.dbCaFile : named;
  const text = withoutMark(readFile(file) ?? '');
  if (text.trim() === '') {
    throw new ConfigError(`the CA file ${file} (${DB_CA_FILE_ENV}) is missing or empty: the database connection is not made without it`);
  }
  if (!text.includes(PEM_CERTIFICATE_HEADER)) {
    throw new ConfigError(`the CA file ${file} (${DB_CA_FILE_ENV}) holds no PEM certificate: the database connection is not made without it`);
  }
  return text;
}

function requireSecret(file: string, name: string, readFile: ReadFile): string {
  const value = cleanSecret(readFile(file) ?? '', `the secret ${name} (read at ${file})`);
  if (value === '') throw new ConfigError(`the secret ${name} is missing or empty (read at ${file})`);
  return value;
}

/** The subscription token, read from its file immediately before each CLI start. */
export function readOauthToken(readFile: ReadFile): string {
  return requireSecret(PATHS.oauthTokenSecret, TOKEN_SECRET_NAME, readFile);
}

export interface RunnerConfig {
  /** The `workspace_runner` session-pooler DSN. Never logged. */
  readonly dbUrl: string;
  /** The pinned CA's certificate, PEM: the only authority the pooler's certificate is verified against. */
  readonly dbCa: string;
  readonly budgetUsd: number;
  /** The name the runner claims and sends heartbeats under. */
  readonly runnerName: string;
}

export interface ConfigSource {
  readonly env: Env;
  readonly readFile: ReadFile;
  readonly hostname: string;
}

/** Everything the runner needs to start. The environment is checked before any secret is read. */
export function loadConfig(source: ConfigSource): RunnerConfig {
  assertSubscriptionEnv(source.env);
  const budgetUsd = parseTurnBudget(source.env[TURN_BUDGET_ENV]);
  const runnerName = runnerNameOf(source.env, source.hostname);
  const dbUrl = assertRunnerDsn(requireSecret(PATHS.runnerDbUrlSecret, DSN_SECRET_NAME, source.readFile));
  const dbCa = readDbCa(source.env, source.readFile);
  return { dbUrl, dbCa, budgetUsd, runnerName };
}
