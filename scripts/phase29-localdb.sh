#!/usr/bin/env bash
# bb2dash :: scripts/phase29-localdb.sh  (Phase 29)
# Proves Phase 29's migrations (250-254) on Phase 28's full local chain: every migration in order on a
# local supabase/postgres 17 container (Phase 28's scripts/tenancy-localdb/up.sh), then Phase 30's 260,
# then 250-254, then the three Phase 29 suites through Phase 28's unit runner. LOCAL ONLY; nothing here
# can reach Supabase.
#
#   scripts/phase29-localdb.sh            # chain + 260 + 250-254 + suites; leaves the db on 127.0.0.1:54322
#   then, for the worker's end-to-end test:
#   (cd connect && PHASE29_TEST_DB_URL=postgresql://supabase_admin:postgres@127.0.0.1:54322/postgres npx vitest run)
#
# Needs Docker (in a cloud session: `dockerd` started, the image supabase/postgres:17.6.1.054 pulled).
# Until PRs #148 (230), #150 (240-249) and #152 (260) merge, their files come from their branches:
#   PHASE28_REF (default origin/claude/project-thread-frxd8d)   up.sh, test.sh and 240-249
#   PHASE27_REF (default origin/claude/project-thread-u8p1ai)   230_term_lifecycle.sql
#   PHASE30_REF (default origin/claude/project-thread-lhc2n1)   260_user_secrets.sql
# Once a file is on this checkout's own db/migrations, that copy is used.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
P28="${PHASE28_REF:-origin/claude/project-thread-frxd8d}"
P27="${PHASE27_REF:-origin/claude/project-thread-u8p1ai}"
P30="${PHASE30_REF:-origin/claude/project-thread-lhc2n1}"
WT="${PHASE29_CHAIN_DIR:-/tmp/bb2dash-phase29-chain}"

git -C "$REPO" fetch -q origin
rm -rf "$WT"; git -C "$REPO" worktree prune
if [ -f "$REPO/scripts/tenancy-localdb/up.sh" ] && [ -f "$REPO/db/migrations/249_tenancy_bridge_off.sql" ]; then
  git -C "$REPO" worktree add -q --detach "$WT" HEAD
else
  git -C "$REPO" worktree add -q --detach "$WT" "$P28"
fi
[ -f "$WT/db/migrations/230_term_lifecycle.sql" ] || git -C "$REPO" show "$P27:db/migrations/230_term_lifecycle.sql" > "$WT/db/migrations/230_term_lifecycle.sql"
if [ -f "$REPO/db/migrations/260_user_secrets.sql" ]; then cp "$REPO/db/migrations/260_user_secrets.sql" /tmp/phase29-260.sql
else git -C "$REPO" show "$P30:db/migrations/260_user_secrets.sql" > /tmp/phase29-260.sql; fi
# Phase 29's own files always come from this checkout, applied after the chain (and kept out of the replay).
rm -f "$WT"/db/migrations/25[0-9]_*.sql "$WT"/db/migrations/26[0-9]_*.sql
M="$REPO/db/migrations"
EXTRA="/tmp/phase29-260.sql $M/250_bb_connections.sql $M/251_bb_login_jobs.sql $M/252_bb_connect_sweep.sql $M/253_calendar_feeds.sql $M/254_connect_ingest.sql"
out=$(EXTRA="$EXTRA" bash "$WT/scripts/tenancy-localdb/up.sh" 2>&1) || { echo "$out" | tail -20; exit 1; }
if grep -q 'ERROR' <<<"$out"; then echo "$out" | grep -B2 -A2 ERROR; exit 1; fi
echo "$out" | grep -E '^(extra|bb2dash local db up)'
cp "$REPO"/db/tests/phase29_*.sql "$WT/db/tests/"
res=$(bash "$WT/scripts/tenancy-localdb/test.sh" phase29_connect.sql phase29_calendar.sql phase29_ingest.sql)
echo "$res"
if grep -q '^FAIL' <<<"$res"; then exit 1; fi
echo "phase29-localdb: all green (db left up on 127.0.0.1:54322)"
