// docker/connect/image.test.mjs — what the connect image and its compose service must keep true (Phase 29).
// Text checks on the committed files; no Docker is run.
//
//   node --test docker/connect/image.test.mjs
//
// The worker holds every student's Blackboard session and, during a sign-in job, opens their sealed
// password. So it shares no network and no volume with `sync` (Stack's login) or with a Claude process,
// publishes no port, mounts exactly its three secrets, and its image carries no secret and nothing of
// the repo beyond the worker and the crawler.

import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const REPO = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', '..');
const read = (relative) => fs.readFileSync(path.join(REPO, relative), 'utf8').replace(/\r\n/g, '\n');

const compose = read('compose.yaml');
const dockerfile = read('docker/connect/Dockerfile');
const ignore = read('docker/connect/Dockerfile.dockerignore');

/** One service's block of compose.yaml: from its key to the next key at the same depth. */
function service(name) {
  const start = compose.indexOf(`\n  ${name}:\n`);
  assert.notEqual(start, -1, `compose.yaml has no ${name} service`);
  const rest = compose.slice(start + 1);
  const next = rest.slice(1).search(/\n {2}[a-z][a-z0-9-]*:\n|\n[a-z]+:\n/);
  return next === -1 ? rest : rest.slice(0, next + 1);
}
const code = (block) => block.split('\n').filter((line) => !line.trim().startsWith('#')).join('\n');
function listOf(block, key) {
  const match = new RegExp(`\\n    ${key}:\\n((?:      - .*\\n)+)`).exec(code(block));
  return match ? match[1].trim().split('\n').map((line) => line.trim().replace(/^- /, '')) : [];
}

const connect = service('connect');

test('connect sits behind its own profile and publishes no port', () => {
  assert.match(code(connect), /\n {4}profiles: \[connect\]\n/);
  assert.doesNotMatch(code(connect), /\n {4}ports:/);
  assert.match(code(connect), /\n {4}user: pwuser\n/);
});

test('exactly its three secrets: its login, its key file, the publishable key', () => {
  assert.deepEqual(listOf(connect, 'secrets').sort(), ['bb_cred_private_key', 'connect_runner_db_url', 'supabase_publishable_key']);
  assert.doesNotMatch(code(connect), /service_key|claude_oauth_token|novnc|sync_runner_db_url/);
});

test('it shares no network and no volume with sync or a Claude process', () => {
  assert.deepEqual(listOf(connect, 'networks'), ['connect-net']);
  assert.deepEqual(listOf(connect, 'volumes'), ['connect-profiles:/home/pwuser/connect-profiles']);
  for (const other of ['sync', 'workspace', 'apply', 'workspace-ingest']) {
    const block = code(service(other));
    assert.doesNotMatch(block, /connect-net|connect-profiles/, `${other} must not reach connect's network or volume`);
  }
});

test('the image copies only the worker and the crawler, and no secret', () => {
  const copies = dockerfile.split('\n').filter((l) => /^COPY /.test(l));
  for (const line of copies) {
    assert.match(line, /^COPY (--from=build \/app\/connect\/|connect\/|ingest\/bb_crawler\.js )/, line);
  }
  assert.doesNotMatch(dockerfile, /^(ARG|ENV)\s.*(KEY|SECRET|TOKEN|PASSWORD|DB_URL)/im);
  assert.match(dockerfile, /^USER pwuser$/m);
  assert.equal(ignore.split('\n').find((l) => l && !l.startsWith('#')), '*', 'the ignore file is an allow-list');
  for (const out of ['**/node_modules', '**/dist', '**/.env', '**/.env.*']) assert.ok(ignore.includes(`\n${out}\n`), out);
});
