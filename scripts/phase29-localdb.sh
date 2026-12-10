#!/usr/bin/env bash
# Proves Phase 29's migrations on a throwaway local Postgres: the stand-in, Phase 30's 260, then 250-253
# and the test file. Usage: scripts/phase29-localdb.sh <path to 260_user_secrets.sql>
# Needs a running local Postgres reachable as PGHOST/PGPORT/PGUSER (a superuser); it creates and drops
# the database bb2dash_phase29. Never point it at Supabase.
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
m260="${1:?path to 260_user_secrets.sql}"
db=bb2dash_phase29
case "${PGHOST:-}" in *supabase*) echo "refusing: PGHOST looks like Supabase" >&2; exit 2;; esac
psql -q -v ON_ERROR_STOP=1 -d postgres -c "drop database if exists $db" -c "create database $db"
run() { psql -q -X -v ON_ERROR_STOP=1 -d "$db" -f "$1"; }
run "$here/db/tests/local/phase29_standin.sql"
run "$m260"
for f in 250_bb_connections 251_bb_login_jobs 252_bb_connect_sweep 253_calendar_feeds; do run "$here/db/migrations/$f.sql"; done
run "$here/db/tests/phase29_connect.sql"
run "$here/db/tests/phase29_calendar.sql"
echo "phase29-localdb: all green"
