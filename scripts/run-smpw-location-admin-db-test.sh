#!/bin/sh
# Disposable local Postgres only; no production access.
set -eu
cd "$(dirname "$0")/.."
PG_BIN="${PG_BIN:-$(pg_config --bindir)}"
root=$(mktemp -d /tmp/cong-smpw-location-db.XXXXXX)
export PGHOST="$root" PGPORT=54839 PGUSER="$(id -un)" PGDATABASE=postgres
cleanup(){ "$PG_BIN/pg_ctl" -D "$root/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$root"; }
trap cleanup EXIT INT TERM
"$PG_BIN/initdb" -D "$root/data" -A trust -U "$PGUSER" --no-locale --encoding=UTF8 >/dev/null
"$PG_BIN/pg_ctl" -D "$root/data" -l "$root/log" -o "-k $root -p $PGPORT -c listen_addresses=''" -w start >/dev/null
(cd scripts; sed '/^select set_config(.*test.a/,$d' congregation-program.test.sql | "$PG_BIN/psql" -X -v ON_ERROR_STOP=1 >/dev/null)
"$PG_BIN/psql" -X -v ON_ERROR_STOP=1 -f scripts/smpw-shared-booking.test.sql -f scripts/smpw-location-admin.test.sql >/dev/null
# Two independently granted managers within the same programme contend on an
# exact current revision. The programme lock serializes their write; stale
# compare-and-swap cannot overwrite the winner.
P=00000000-0000-0000-0000-000000000201
A=00000000-0000-0000-0000-000000000010
L=00000000-0000-0000-0000-000000000302
U=00000000-0000-0000-0000-000000000003
V=00000000-0000-0000-0000-000000000012
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "update cong_private.smpw_grants set may_manage_locations=true where programme_id='$P' and account_id in ('$U','$V');" >/dev/null
save(){ "$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "set role authenticated; select set_config('test.uid','$1',false); select set_config('test.jwt',jsonb_build_object('aal','aal1','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false); select public.save_smpw_location('$P','$A','$L',2,'$2',true,1,2)::text;"; }
set +e
save "$U" "Revision race A" >"$root/a" 2>&1 & pa=$!
save "$V" "Revision race B" >"$root/b" 2>&1 & pb=$!
wait "$pa"; ac=$?; wait "$pb"; bc=$?
set -e
test $((ac+bc)) -ne 0 && test $((ac*bc)) -eq 0
cat "$root/a" "$root/b" | grep -q smpw_location_changed
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "select public.assert_true((select revision=3 and name in ('Revision race A','Revision race B') from cong_private.smpw_locations where programme_id='$P' and id='$L'),'one revision winner');" >/dev/null
echo 'SMPW location admin candidate: exact scope, explicit manager, revisions, preserved publication, disabled-site safety revocation and concurrent revision race passed.'
