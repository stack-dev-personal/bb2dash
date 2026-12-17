#!/usr/bin/env bash
# bb2dash :: scripts/tenancy-localdb/test.sh  (Phase 28)
# Run db/tests units against the local db from up.sh, as supabase_admin (so units may SET ROLE to the
# runner roles), with the loader map of scripts/db-test.mjs. One line per unit: PASS or FAIL and the
# first error. With no arguments, every unit. Units that assert prod's data fail here by design; compare
# a run before your migrations (UPTO=...) with a run after, not against zero.
set -uo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; T="$(cd "$HERE/../../db/tests" && pwd)"; PORT="${PORT:-54322}"
export PGPASSWORD=postgres
# supabase_admin's own search_path has auth on it, which renders auth.uid() as uid() in pg_policies and
# breaks the units that read policy text; use the path the other roles have.
export PGOPTIONS="-c search_path=\"\$user\",public,extensions"
declare -A LOADER=( [phase10a_stage_attempts.sql]=phase10a_load_fixtures.sql
                    [phase10a_stage_gradebook.sql]=phase10a_load_fixtures.sql
                    [phase12b_085_stage_attempts_v4.sql]=phase12b_load_fixture.sql )
units=("$@"); [ ${#units[@]} -eq 0 ] && mapfile -t units < <(ls "$T"/*.sql | xargs -n1 basename | sort)
for f in "${units[@]}"; do
  f="$(basename "$f")"
  case $f in phase10a_load_fixtures.sql|phase12b_load_fixture.sql) continue;; esac
  if [ -n "${LOADER[$f]:-}" ]; then cat "$T/${LOADER[$f]}" "$T/$f" > /tmp/bb2dash-unit.sql; else cp "$T/$f" /tmp/bb2dash-unit.sql; fi
  # a unit with no top-level begin runs in one transaction, so nothing it writes survives
  if grep -qi '^begin;' /tmp/bb2dash-unit.sql; then one=(); else one=(-1); fi
  out=$(timeout 120 psql -h 127.0.0.1 -p "$PORT" -U supabase_admin -d postgres -v ON_ERROR_STOP=1 -q "${one[@]}" -c "select set_config('bb2dash.acting_owner', coalesce(public.app_owner()::text, ''), false)" -f /tmp/bb2dash-unit.sql 2>&1)
  if grep -q ': PASS' <<<"$out" && ! grep -q 'ERROR:' <<<"$out"; then echo "PASS $f"
  else echo "FAIL $f $(grep -m1 'ERROR:' <<<"$out" | sed 's/^psql:[^ ]* //' | cut -c1-200)"; fi
done
