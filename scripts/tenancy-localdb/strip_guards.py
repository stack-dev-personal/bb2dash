# Local test database only (scripts/tenancy-localdb/up.sh): a migration that fails on an empty database
# because a DO block asserts prod's data is retried with RAISE EXCEPTION inside DO blocks downgraded
# to RAISE NOTICE. Function bodies are untouched.
import re, sys
# Local test DB only: inside DO blocks, turn RAISE EXCEPTION (prod-data assertions) into RAISE NOTICE.
src = open(sys.argv[1]).read()
pat = re.compile(r"(\bdo\s+)(\$[a-z_]*\$)(.*?)\2", re.S | re.I)
def repl(m):
    return m.group(1) + m.group(2) + re.sub(r"raise\s+exception", "raise notice", m.group(3), flags=re.I) + m.group(2)
sys.stdout.write(pat.sub(repl, src))
