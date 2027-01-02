#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
PG_BIN="${PG_BIN:-$(pg_config --bindir)}"
root=$(mktemp -d /tmp/cong-bwi-row-actions-db.XXXXXX)
export PGHOST="$root" PGPORT=54848 PGUSER="$(id -un)" PGDATABASE=postgres
cleanup(){ "$PG_BIN/pg_ctl" -D "$root/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$root"; }
trap cleanup EXIT INT TERM
"$PG_BIN/initdb" -D "$root/data" -A trust -U "$PGUSER" --no-locale --encoding=UTF8 >/dev/null
"$PG_BIN/pg_ctl" -D "$root/data" -l "$root/log" -o "-k $root -p $PGPORT -c listen_addresses=''" -w start >/dev/null
sed -n '/^CREATE FUNCTION cong_field_private.verify_owner(p_workspace uuid)/,/^REVOKE ALL ON FUNCTION cong_field_private.verify_owner(uuid)/p' supabase/migrations/20270101134630_field_service_version_contract.sql > "$root/verify_owner.sql"
test -s "$root/verify_owner.sql"
"$PG_BIN/psql" -X -v ON_ERROR_STOP=1 -v verify_owner_fixture="$root/verify_owner.sql" -f scripts/bwi-row-actions.test.sql
# Independent transactions with one baseline; only one commits.
owner=00000000-0000-0000-0000-000000000001
ws=00000000-0000-0000-0000-000000000010
est=00000000-0000-0000-0000-000000000101
opA=00000000-0000-0000-0000-000000000301
opB=00000000-0000-0000-0000-000000000302
change(){ "$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 <<SQL
set role authenticated;
select public.actor('$owner');
select public.apply_bwi_row_action('$ws','establishment','$est','$1','$est',NULL,'{"name":"New Name","area":"Mall","floor":"2","description":"Description","note":"note","statuses":["for_follow_up","personal_territory"]}',jsonb_build_object('name','$2','area','Mall','floor','2','description','Description','note','note','statuses',array['for_follow_up','personal_territory']));
SQL
}
set +e
change "$opA" 'Winner A' >"$root/a" 2>&1 & a=$!
change "$opB" 'Winner B' >"$root/b" 2>&1 & b=$!
wait "$a"; ra=$?; wait "$b"; rb=$?
set -e
test $((ra+rb)) -ne 0
test $((ra*rb)) -eq 0
cat "$root/a" "$root/b" | grep -q bwi_record_changed
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "select public.assert_true((select count(*)=6 from cong_bwi_private.receipts),'one CAS winner')"
if test "$ra" -eq 0; then change "$opA" "Winner A" >/dev/null; else change "$opB" "Winner B" >/dev/null; fi
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "select public.assert_true((select count(*)=6 from cong_bwi_private.receipts),'same exact retry no duplicate')"
echo 'Concurrent same-baseline edit yields one CAS winner; exact retry retains one receipt.'
