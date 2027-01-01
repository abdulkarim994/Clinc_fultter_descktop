#!/usr/bin/env bash
# See README.md. Needs a throwaway PostgreSQL 17 cluster and superuser rights.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; sb="$here/../.."
work="$(mktemp -d)"; chmod 755 "$work"; trap 'rm -rf "$work"' EXIT
A=20261231080000_clinic_member_read_speed.sql
B=20261231081000_booking_alert_receipts.sql
OLD=clinic_accounts_before NEW=clinic_accounts_after
roles="1 2 3 4 5 6 7 8 11 12"
q() { psql -X -q -v ON_ERROR_STOP=1 "$@"; }
[ "$(q -d postgres -Atc 'show server_version_num')" -ge 170000 ] || { echo "PostgreSQL 17 needed"; exit 1; }
copy() { q -d postgres -c "drop database if exists $2" -c "create database $2 template $1" -c "alter database $2 set search_path='\$user',public,extensions" 2>/dev/null; }
defs() { q -d "$1" -Atc "select p.oid::regprocedure, md5(pg_get_functiondef(p.oid)||coalesce(p.proacl::text,'')) from pg_proc p where p.prokind='f' and pronamespace::regnamespace::text in ('public','app_private','clinic_rpc_v5')" ; q -d "$1" -Atc "select c.oid::regclass,c.relacl,md5(coalesce(pg_get_viewdef(c.oid),'')) from pg_class c where relkind in ('v','r') and relnamespace::regnamespace::text in ('public','app_private')"; }

echo "1. build the schema up to the last migration before these two"
q -d postgres -c "drop database if exists $OLD" -c "create database $OLD" 2>/dev/null
q -d "$OLD" -f "$here/base.sql"
q -d "$OLD" -c "alter database $OLD set search_path='\$user',public,extensions"
python3 - "$sb/migrations" "$work" "$A" <<'P'
import glob, os, re, sys
src, out, first = sys.argv[1:]
names = sorted(os.path.basename(p) for p in glob.glob(src + "/*.sql"))
names = [n for n in names if n < first]
names = [n for n in names if not n.startswith("2026")] + [n for n in names if n.startswith("2026")]
for i, n in enumerate(names):
    s = open(f"{src}/{n}").read()
    # Some objects these files touch exist only on the live server, so each
    # statement stands alone instead of failing its whole file.
    s = re.sub(r"(?im)^(begin|commit);\s*$", "", s)
    s = re.sub(r"(?im)^(\s*)set local ", r"\1set ", s)
    if n.endswith("_phase5_rpc.sql"):
        s = s.replace("  ] loop\n", "  ] loop\n    if to_regprocedure('public.'||sig) is null then continue; end if;\n", 1)
        s = s.replace("raise exception 'Unexpected RPC contract %',sig;", "continue;")
    open(f"{out}/{i:03d}_{n}", "w").write(s)
P
for f in "$work"/*.sql; do psql -X -q -d "$OLD" -f "$f" >>"$work/build.log" 2>&1 || true; done
q -d "$OLD" -v np=1200 -v na=900 -v nr=900 -f "$here/seed.sql" >/dev/null

echo "2. (A): same answers for every account"
copy $OLD $NEW; q -d $NEW -1 -f "$sb/migrations/$A"
norm() { sed -E 's/^psql:[^ ]+ //'; }
for u in $roles; do
  psql -X -q -At -d $OLD -v u=$u -f "$here/reads.sql" 2>&1 | norm >"$work/$u.before" &
  psql -X -q -At -d $NEW -v u=$u -f "$here/reads.sql" 2>&1 | norm >"$work/$u.after" & wait
  cmp "$work/$u.before" "$work/$u.after" || { diff "$work/$u.before" "$work/$u.after" | head; exit 1; }
  echo "   account $u: $(wc -l <"$work/$u.after") lines identical"
done

echo "3. isolation with (A) alone, then with (B)"
q -d $NEW -f "$here/isolation.test.sql" 2>&1 | grep -c 'NOTICE:  ok'
q -d $NEW -1 -f "$sb/migrations/$B"
q -d $NEW -f "$here/isolation.test.sql" 2>&1 | grep -c 'NOTICE:  ok'
echo "4. alerts"
q -d $NEW -f "$here/alerts.test.sql" 2>&1 | sed 's/.*NOTICE:  /   /'
echo "5. rollbacks restore every definition and grant"
q -d $NEW -1 -f "$sb/rollback/$B"; q -d $NEW -1 -f "$sb/rollback/$A"
diff <(defs $OLD | sort) <(defs $NEW | sort) || { echo "rollback left a difference"; exit 1; }
echo "   identical to before"
if [ -n "${TIMING:-}" ]; then
  echo "6. timing, 180k-row tenant"
  q -d postgres -c "drop database if exists $NEW" 2>/dev/null; copy $OLD $NEW
  q -d $NEW -c "truncate public.sync_rows, app_private.patient_directory, auth.users cascade"
  q -d $NEW -v np=90000 -v na=36000 -v nr=30000 -f "$here/seed.sql" >/dev/null
  q -d $NEW -1 -f "$sb/migrations/$A"
  for u in 2 3 1; do echo "account $u"; psql -X -q -At -d $NEW -v u=$u -f "$here/timing.sql"; done
fi
echo "ALL PASSED"
