#!/bin/sh
# Fresh private cluster, ignores all application/linked database connections.
set -eu
cd "$(dirname "$0")/.."
PG_BIN="${PG_BIN:-$(pg_config --bindir)}"
root=$(mktemp -d /tmp/cong-territory-db-test.XXXXXX)
export PGHOST="$root" PGPORT=54814 PGUSER="$(id -un)" PGDATABASE=postgres
cleanup() { "$PG_BIN/pg_ctl" -D "$root/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$root"; }
trap cleanup EXIT INT TERM
"$PG_BIN/initdb" -D "$root/data" -A trust -U "$PGUSER" --no-locale --encoding=UTF8 >/dev/null
"$PG_BIN/pg_ctl" -D "$root/data" -l "$root/log" -o "-k $root -p $PGPORT -c listen_addresses=''" -w start >/dev/null
"$PG_BIN/psql" -X -v ON_ERROR_STOP=1 -f scripts/congregation-territories.test.sql >"$root/results"
call="set role authenticated; select set_config('test.uid','00000000-0000-0000-0000-000000000002',false); select public.save_my_territory('00000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-000000000100',3,'Territory 1','[{\"latitude\":10.69,\"longitude\":122.55},{\"latitude\":10.70,\"longitude\":122.55},{\"latitude\":10.70,\"longitude\":122.56}]',null,null);"
# Both clients hold the same expected revision. One wins; the other conflicts.
status_a=0; status_b=0
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$call" >"$root/a" 2>"$root/a.err" &
pid_a=$!
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$call" >"$root/b" 2>"$root/b.err" &
pid_b=$!
wait "$pid_a" || status_a=$?
wait "$pid_b" || status_b=$?
if [ "$status_a" = 0 ]; then [ "$status_b" != 0 ]; grep -q territory_revision_conflict "$root/b.err";
else [ "$status_b" = 0 ]; grep -q territory_revision_conflict "$root/a.err"; fi
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "select public.assert_true((select revision=4 from cong_private.geographic_territories where congregation_id='00000000-0000-0000-0000-000000000010' and id='00000000-0000-0000-0000-000000000100'),'only one revision wins'), public.assert_true((select count(*)=4 from cong_private.geographic_territory_revisions where congregation_id='00000000-0000-0000-0000-000000000010'),'only one revision ledger insert');" >/dev/null
echo "Geographic territory DB checks passed (including concurrent expected-revision update)."
"$PG_BIN/psql" -X -v ON_ERROR_STOP=1 -f scripts/congregation-territory-assignment-cycles.test.sql >>"$root/results"
# Two managers race explicit Return and replacement against same group revision.
call_return="set role authenticated; select set_config('test.uid','00000000-0000-0000-0000-000000000002',false); select public.return_my_territory_v2('00000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-000000000100',5);"
call_reassign="set role authenticated; select set_config('test.uid','00000000-0000-0000-0000-000000000001',false); select set_config('test.jwt','{\"aal\":\"aal2\"}',false); select public.save_my_territory_v2('00000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-000000000100',5,'Territory 1','[{\"latitude\":10.69,\"longitude\":122.55},{\"latitude\":10.70,\"longitude\":122.55},{\"latitude\":10.70,\"longitude\":122.56}]',array['00000000-0000-0000-0000-000000000001'::uuid,'00000000-0000-0000-0000-000000000002'::uuid],null);"
status_a=0; status_b=0
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$call_return" >"$root/c" 2>"$root/c.err" & pid_a=$!
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$call_reassign" >"$root/d" 2>"$root/d.err" & pid_b=$!
wait "$pid_a" || status_a=$?
wait "$pid_b" || status_b=$?
if [ "$status_a" = 0 ]; then [ "$status_b" != 0 ]; grep -q territory_revision_conflict "$root/d.err";
else [ "$status_b" = 0 ]; grep -q territory_revision_conflict "$root/c.err"; fi
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "select public.assert_true((select revision=6 from cong_private.geographic_territories where congregation_id='00000000-0000-0000-0000-000000000010' and id='00000000-0000-0000-0000-000000000100'),'only one v2 mutation wins'),public.assert_true((select count(*)=6 from cong_private.geographic_territory_revisions where congregation_id='00000000-0000-0000-0000-000000000010' and territory_id='00000000-0000-0000-0000-000000000100'),'one immutable v2 event');" >/dev/null
echo "V2 group/personal assignment cycles, compatibility, audit, and concurrent return passed."
