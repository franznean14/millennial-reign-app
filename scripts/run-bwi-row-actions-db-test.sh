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
