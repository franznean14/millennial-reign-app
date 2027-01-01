#!/bin/sh
# Disposable local socket only: never touches linked or production database.
set -eu
cd "$(dirname "$0")/.."
PG_BIN="${PG_BIN:-$(pg_config --bindir)}"
root=$(mktemp -d /tmp/cong-duties-db-test.XXXXXX)
export PGHOST="$root" PGPORT=54816 PGUSER="$(id -un)" PGDATABASE=postgres
cleanup() { "$PG_BIN/pg_ctl" -D "$root/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$root"; }
trap cleanup EXIT INT TERM
"$PG_BIN/initdb" -D "$root/data" -A trust -U "$PGUSER" --no-locale --encoding=UTF8 >/dev/null
"$PG_BIN/pg_ctl" -D "$root/data" -l "$root/log" -o "-k $root -p $PGPORT -c listen_addresses=''" -w start >/dev/null
"$PG_BIN/psql" -X -v ON_ERROR_STOP=1 -f scripts/congregation-duties.test.sql >"$root/results"
meeting=$("$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "select id from cong_private.duty_occurrences where week_start=(date_trunc('week',now() at time zone 'Asia/Manila')::date+14) and meeting_type='midweek'")
prefix="set role authenticated; select set_config('test.uid','00000000-0000-0000-0000-000000000002',false); select set_config('test.jwt',jsonb_build_object('aal','aal2','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);"
assign="select public.assign_primary_duty('00000000-0000-0000-0000-000000000010','$meeting',1,'00000000-0000-0000-0000-000000000100',1,"
a=0; b=0
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$prefix $assign'00000000-0000-0000-0000-000000000002');" >"$root/a" 2>"$root/a.err" & pa=$!
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$prefix $assign'00000000-0000-0000-0000-000000000003');" >"$root/b" 2>"$root/b.err" & pb=$!
wait "$pa" || a=$?
wait "$pb" || b=$?
if [ "$a" = 0 ]; then [ "$b" != 0 ]; grep -q duty_revision_conflict "$root/b.err"; else [ "$b" = 0 ]; grep -q duty_revision_conflict "$root/a.err"; fi
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "select public.assert_true((select revision=2 from cong_private.duty_occurrences where id='$meeting'),'exactly one CAS winner'),public.assert_true((select count(*)=1 from cong_private.duty_events where occurrence_id='$meeting' and action='assign'),'single ledger event');" >/dev/null
echo "Weekly duty DB regression and concurrent assignment checks passed."
