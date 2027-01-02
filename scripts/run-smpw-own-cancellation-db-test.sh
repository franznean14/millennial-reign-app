#!/bin/sh
# Disposable local Postgres only; no production access.
set -eu
cd "$(dirname "$0")/.."
PG_BIN="${PG_BIN:-$(pg_config --bindir)}"
root=$(mktemp -d /tmp/cong-smpw-cancel-db.XXXXXX)
export PGHOST="$root" PGPORT=54985 PGUSER="$(id -un)" PGDATABASE=postgres
cleanup(){ "$PG_BIN/pg_ctl" -D "$root/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$root"; }
trap cleanup EXIT INT TERM
"$PG_BIN/initdb" -D "$root/data" -A trust -U "$PGUSER" --no-locale --encoding=UTF8 >/dev/null
"$PG_BIN/pg_ctl" -D "$root/data" -l "$root/log" -o "-k $root -p $PGPORT -c listen_addresses=''" -w start >/dev/null
(cd scripts; sed '/^select set_config(.*test.a/,$d' congregation-program.test.sql | "$PG_BIN/psql" -X -v ON_ERROR_STOP=1 >/dev/null)
"$PG_BIN/psql" -X -v ON_ERROR_STOP=1 -f scripts/smpw-shared-booking.test.sql -f scripts/smpw-location-admin.test.sql -f scripts/smpw-overseer-access.test.sql -f scripts/smpw-own-cancellation.test.sql >/dev/null
echo "SMPW own-cancellation: exact owner, two-hour protection, history, seat reuse, old receipt safety and privacy passed."
