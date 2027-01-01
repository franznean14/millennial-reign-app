#!/bin/sh
# Runs with a fresh private local Postgres cluster; ignores all app database connections.
set -eu
cd "$(dirname "$0")/.."
PG_BIN="${PG_BIN:-$(pg_config --bindir)}"
root=$(mktemp -d /tmp/cong-db-test.XXXXXX)
export PGHOST="$root" PGPORT=54813 PGUSER="$(id -un)" PGDATABASE=postgres
cleanup() {
  "$PG_BIN/pg_ctl" -D "$root/data" -m immediate stop >/dev/null 2>&1 || true
  rm -rf "$root"
}
trap cleanup EXIT INT TERM
"$PG_BIN/initdb" -D "$root/data" -A trust -U "$PGUSER" --no-locale >/dev/null
"$PG_BIN/pg_ctl" -D "$root/data" -l "$root/log" -o "-k $root -p $PGPORT -c listen_addresses=''" -w start >/dev/null
"$PG_BIN/psql" -X -v ON_ERROR_STOP=1 -f scripts/congregation-setup.test.sql >"$root/results"
grant=$("$PG_BIN/psql" -XAt -c "select id from cong_private.setup_grants where congregation_name='Concurrent congregation'")
call="set role authenticated; select set_config('test.uid','00000000-0000-0000-0000-000000000007',false); select public.accept_congregation_setup_grant('$grant');"
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$call" >"$root/a" &
pid_a=$!
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$call" >"$root/b" &
pid_b=$!
wait "$pid_a"
wait "$pid_b"
cmp "$root/a" "$root/b"
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "select public.assert_true((select count(*)=1 from public.congregations where name='Concurrent congregation'),'concurrent confirms provision exactly one congregation')" >/dev/null
additional=$("$PG_BIN/psql" -XAt -c "select id from cong_private.setup_grants where congregation_name='Concurrent additional congregation'")
call="set role authenticated; select set_config('test.uid','00000000-0000-0000-0000-000000000001',false); select set_config('test.jwt','{\"aal\":\"aal2\"}',false); select public.accept_additional_congregation_setup_grant('$additional');"
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$call" >"$root/a2" &
pid_a=$!
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$call" >"$root/b2" &
pid_b=$!
wait "$pid_a"
wait "$pid_b"
cmp "$root/a2" "$root/b2"
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "select public.assert_true((select count(*)=1 from public.congregations where name='Concurrent additional congregation'),'concurrent confirms exactly one additional congregation'), public.assert_true((select congregation_id='00000000-0000-0000-0000-000000000010' from public.profiles where id='00000000-0000-0000-0000-000000000001'),'owner primary remains unchanged')" >/dev/null
echo "Congregation setup DB checks passed (including first and additional concurrent redemption)."
