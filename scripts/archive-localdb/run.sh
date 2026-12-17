#!/usr/bin/env bash
# bb2dash :: scripts/archive-localdb/run.sh  (Phase 32)
# Prove migration 280 and its unit on a throwaway plain Postgres, with no Docker.
#
#   scripts/archive-localdb/run.sh            # stub schema, then 280, then the unit; PASS or FAIL
#   KEEP=1 scripts/archive-localdb/run.sh     # leave the cluster up on 127.0.0.1:$PORT afterwards
#
# WHY A STUB. The full chain (001 to 249) needs supabase/postgres (auth, storage, vault, pgvector,
# pg_net), which scripts/tenancy-localdb/up.sh runs in Docker. A cloud session cannot always pull that
# image. This script needs only the Postgres server binaries (16 or newer): it loads
# db/tests/stubs/phase32_after_249.sql, a cut-down copy of the schema after 249, applies 280 as a
# non-superuser `postgres` (as on Supabase), and runs db/tests/phase32_280_term_archive.sql.
# It proves 280's own logic and privileges; it does NOT prove 280 against the real chain. Do that
# with EXTRA=db/migrations/280_term_archive.sql scripts/tenancy-localdb/up.sh where Docker can pull.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; REPO="$(cd "$HERE/../.." && pwd)"
PORT="${PORT:-54332}"
BIN="${PGBIN:-$(ls -d /usr/lib/postgresql/*/bin 2>/dev/null | sort -V | tail -1)}"
[ -x "$BIN/initdb" ] || { echo "no Postgres server binaries found; set PGBIN" >&2; exit 2; }
DIR="$(mktemp -d /tmp/bb2dash-archive-db.XXXXXX)"
AS=(); if [ "$(id -u)" = 0 ]; then chown postgres "$DIR"; AS=(runuser -u postgres --); fi
stop() { "${AS[@]}" "$BIN/pg_ctl" -D "$DIR/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$DIR"; }
[ -n "${KEEP:-}" ] || trap stop EXIT

"${AS[@]}" "$BIN/initdb" -D "$DIR/data" -U supabase_admin -A trust -E UTF8 >/dev/null
"${AS[@]}" "$BIN/pg_ctl" -D "$DIR/data" -o "-p $PORT -c listen_addresses=127.0.0.1 -c unix_socket_directories=$DIR" \
  -l "$DIR/log" -w start >/dev/null
q() { psql -h 127.0.0.1 -p "$PORT" -d bb2dash -v ON_ERROR_STOP=1 -q "$@"; }
psql -h 127.0.0.1 -p "$PORT" -U supabase_admin -d postgres -q -c 'create database bb2dash'

q -U supabase_admin -v DBNAME=bb2dash -1 -f "$REPO/db/tests/stubs/phase32_after_249.sql"
echo "stub schema loaded (as after 249)"
PGOPTIONS='-c client_min_messages=warning' q -U postgres -1 -f "$REPO/db/migrations/280_term_archive.sql"
echo "280 applied as postgres (not a superuser)"
PGOPTIONS='-c client_min_messages=warning' q -U postgres -1 -f "$REPO/db/migrations/280_term_archive.sql"
echo "280 applied a second time (it is re-runnable)"
# The unit runs as the superuser, as scripts/tenancy-localdb/test.sh runs every unit: it creates
# accounts and sets role to authenticated, anon, sync_runner and tenant_job itself.
OUT="$(PGOPTIONS='-c search_path="$user",public' q -U supabase_admin -At -f "$REPO/db/tests/phase32_280_term_archive.sql" 2>&1)" || { echo "$OUT"; echo "FAIL"; exit 1; }
echo "$OUT" | tail -3
case "$(echo "$OUT" | tail -1)" in *": PASS") exit 0 ;; *) echo "FAIL: the unit did not end with its PASS row"; exit 1 ;; esac
