#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
PG_BIN="${PG_BIN:-$(pg_config --bindir)}"
root=$(mktemp -d /tmp/cong-program-db-test.XXXXXX)
export PGHOST="$root" PGPORT=54817 PGUSER="$(id -un)" PGDATABASE=postgres
cleanup() { "$PG_BIN/pg_ctl" -D "$root/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$root"; }
trap cleanup EXIT INT TERM
"$PG_BIN/initdb" -D "$root/data" -A trust -U "$PGUSER" --no-locale --encoding=UTF8 >/dev/null
"$PG_BIN/pg_ctl" -D "$root/data" -l "$root/log" -o "-k $root -p $PGPORT -c listen_addresses=''" -w start >/dev/null
"$PG_BIN/psql" -X -v ON_ERROR_STOP=1 -f scripts/congregation-program.test.sql >"$root/results"
meeting=$("$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "select id from cong_private.duty_occurrences where week_start=(date_trunc('week',now() at time zone 'Asia/Manila')::date+14) and meeting_type='weekend'")
prefix="set role authenticated; select set_config('test.uid','00000000-0000-0000-0000-000000000013',false); select set_config('test.jwt',jsonb_build_object('aal','aal2','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);"
a=0; b=0
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$prefix select public.assign_primary_duty('00000000-0000-0000-0000-000000000010','$meeting',3,'00000000-0000-0000-0000-000000000100',1,'00000000-0000-0000-0000-000000000014');" >"$root/a" 2>"$root/a.err" & pa=$!
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$prefix select public.assign_primary_program_slot('00000000-0000-0000-0000-000000000010','$meeting',3,'role:chairman','00000000-0000-0000-0000-000000000001',false,'manual_override');" >"$root/b" 2>"$root/b.err" & pb=$!
wait "$pa" || a=$?
wait "$pb" || b=$?
if [ "$a" = 0 ]; then [ "$b" != 0 ]; grep -q duty_revision_conflict "$root/b.err"; else [ "$b" = 0 ]; grep -q duty_revision_conflict "$root/a.err"; fi
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "select public.assert_true((select revision=4 from cong_private.duty_occurrences where id='$meeting'),'one mixed CAS winner'), public.assert_true(((select count(*) from cong_private.duty_events where occurrence_id='$meeting' and action='assign')+(select count(*) from cong_private.program_events where occurrence_id='$meeting' and action='assign'))=1,'one mixed ledger event');" >/dev/null
# Two simultaneous automatic openings must prepare one identical week,
# not duplicate occurrences or activation audit events.
auto_week=$("$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "select (date_trunc('week',now() at time zone 'Asia/Manila')::date+35)::text")
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$prefix select public.ensure_primary_program_week('00000000-0000-0000-0000-000000000010','$auto_week');" >"$root/auto-a" 2>"$root/auto-a.err" & pa=$!
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$prefix select public.ensure_primary_program_week('00000000-0000-0000-0000-000000000010','$auto_week');" >"$root/auto-b" 2>"$root/auto-b.err" & pb=$!
wait "$pa"; wait "$pb"
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "select public.assert_true((select count(*)=2 and bool_and(revision=2 and stage='draft') from cong_private.duty_occurrences where congregation_id='00000000-0000-0000-0000-000000000010' and week_start='$auto_week'),'concurrent automatic week exact two drafts'),public.assert_true((select count(*)=2 from cong_private.program_events e join cong_private.duty_occurrences o on o.congregation_id=e.congregation_id and o.id=e.occurrence_id where o.week_start='$auto_week' and e.action='activate'),'concurrent automatic week activation once');" >/dev/null
echo "Shared meeting program database checks passed (mixed CAS and concurrent weekly auto-prepare)."
