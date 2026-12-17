#!/usr/bin/env bash
# bb2dash :: scripts/tenancy-localdb/up.sh  (Phase 28)
# A throwaway local copy of the bb2dash schema for proving tenancy work without touching prod:
# supabase/postgres 17 in Docker (auth, storage, vault, pgvector, pg_net, pg_cron), the repo's seed
# files, and every migration in db/migrations replayed in order, one transaction each.
#
#   scripts/tenancy-localdb/up.sh            # fresh container on 127.0.0.1:54322, all migrations
#   UPTO=223 scripts/tenancy-localdb/up.sh   # stop after the named prefix (a "before" baseline)
#   EXTRA="/path/230_x.sql /path/250_y.sql" scripts/tenancy-localdb/up.sh   # then these, in order
#   scripts/tenancy-localdb/test.sh [unit.sql ...]   # db/tests units, PASS/FAIL per unit
#
# LOCAL ONLY. Prod's migrations assert prod's data in DO blocks (e.g. 022 "expected the 4 documented
# supersession links"); on an empty database those guards cannot pass, so a migration that fails is
# retried once with RAISE EXCEPTION inside its DO blocks turned into RAISE NOTICE (strip_guards.py),
# and the run says "patched <file>". Function bodies are never touched. A migration that still fails
# is retried after each later one (prod applied a few out of numeric order, e.g. 094 after 100).
# Two stubs prod has and the image lacks are added first: storage.buckets/objects columns that
# storage-api's own migrations add, and realtime.messages. The owner account emstacho@syr.edu is
# created with a fixed uid so app_owner() resolves.
# Password "postgres", user postgres (migrations) or supabase_admin (superuser, to SET ROLE runners).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; REPO="$(cd "$HERE/../.." && pwd)"
IMAGE="${IMAGE:-supabase/postgres:17.6.1.054}"; NAME="${NAME:-bb2dash-localdb}"; PORT="${PORT:-54322}"
export PGPASSWORD=postgres
psqlx() { psql -h 127.0.0.1 -p "$PORT" -U "${PGU:-postgres}" -d postgres -v ON_ERROR_STOP=1 -q "$@"; }

docker rm -f "$NAME" >/dev/null 2>&1 || true
docker run -d --name "$NAME" -e POSTGRES_PASSWORD=postgres -p "$PORT:5432" "$IMAGE" >/dev/null
for _ in $(seq 1 90); do psqlx -Atc 'select 1' >/dev/null 2>&1 && break; sleep 1; done
sleep 3
PGU=supabase_admin psqlx <<'SQL'
alter table storage.buckets add column if not exists public boolean default false,
  add column if not exists file_size_limit bigint, add column if not exists allowed_mime_types text[],
  add column if not exists owner_id text;
alter table storage.objects
  add column if not exists path_tokens text[] generated always as (string_to_array(name, '/')) stored,
  add column if not exists version text, add column if not exists owner_id text,
  add column if not exists user_metadata jsonb;
create table if not exists realtime.messages (topic text, extension text, payload jsonb, event text,
  private boolean, inserted_at timestamptz default now(), id uuid default gen_random_uuid());
alter table realtime.messages enable row level security;
create or replace function realtime.topic() returns text language sql stable
  as $f$ select current_setting('realtime.topic', true) $f$;
-- The image ships an old auth.uid() that reads only request.jwt.claim.sub; GoTrue's current one (what
-- prod runs) also reads the sub out of request.jwt.claims.
create or replace function auth.uid() returns uuid language sql stable as $f$
  select coalesce(nullif(current_setting('request.jwt.claim.sub', true), ''),
                  (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'))::uuid
$f$;
insert into auth.users (id, email, aud, role)
values ('00000000-0000-0000-0000-0000000000a1', 'emstacho@syr.edu', 'authenticated', 'authenticated');
SQL

REPO="$REPO" PORT="$PORT" UPTO="${UPTO:-}" python3 - <<'PY'
import os, subprocess, sys
repo, port, upto = os.environ["REPO"], os.environ["PORT"], os.environ["UPTO"]
mig = os.path.join(repo, "db", "migrations")
here = os.path.join(repo, "scripts", "tenancy-localdb")
files = sorted(f for f in os.listdir(mig) if f.endswith(".sql") and (not upto or f[:len(upto)] <= upto))
env = dict(os.environ, PGPASSWORD="postgres")
def run(path):
    p = subprocess.run(["psql", "-h", "127.0.0.1", "-p", port, "-U", "postgres", "-d", "postgres",
                        "-v", "ON_ERROR_STOP=1", "-q", "-1", "-f", path], capture_output=True, text=True, env=env)
    return p.returncode == 0, "\n".join(l for l in (p.stdout + p.stderr).splitlines() if "NOTICE" not in l)[-500:]
def apply(f):
    ok, err = run(os.path.join(mig, f))
    if ok: return True, ""
    tmp = f"/tmp/bb2dash-localdb-{f}"
    with open(tmp, "w") as fh:
        fh.write(subprocess.run(["python3", os.path.join(here, "strip_guards.py"), os.path.join(mig, f)],
                                capture_output=True, text=True, check=True).stdout)
    ok2, err2 = run(tmp)
    if ok2: print("patched", f); return True, ""
    return False, err + "\n-- after guards:\n" + err2
deferred = {}
for f in files:
    ok, err = apply(f)
    if ok and f.startswith("001_"):
        for s in sorted(os.listdir(os.path.join(repo, "db", "seed"))):
            oks, errs = run(os.path.join(repo, "db", "seed", s))
            print("seed", s, "ok" if oks else "FAILED\n" + errs)
    if not ok: deferred[f] = err; continue
    for g in list(deferred):
        ok2, err2 = apply(g)
        if ok2: print("late", g); del deferred[g]
        else: deferred[g] = err2
for g, e in deferred.items(): print("FAILED", g); print(e)
sys.exit(1 if deferred else 0)
PY
for x in ${EXTRA:-}; do echo "extra $x"; psqlx -1 -f "$x" 2>&1 | grep -v NOTICE || true; done
echo "bb2dash local db up on 127.0.0.1:$PORT (user postgres / supabase_admin, password postgres)"
