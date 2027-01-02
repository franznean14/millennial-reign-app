#!/bin/sh
# Disposable local Postgres only; no production access.
set -eu
cd "$(dirname "$0")/.."
PG_BIN="${PG_BIN:-$(pg_config --bindir)}"
root=$(mktemp -d /tmp/cong-smpw-overseer-db.XXXXXX)
export PGHOST="$root" PGPORT=54841 PGUSER="$(id -un)" PGDATABASE=postgres
cleanup(){ "$PG_BIN/pg_ctl" -D "$root/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$root"; }
trap cleanup EXIT INT TERM
"$PG_BIN/initdb" -D "$root/data" -A trust -U "$PGUSER" --no-locale --encoding=UTF8 >/dev/null
"$PG_BIN/pg_ctl" -D "$root/data" -l "$root/log" -o "-k $root -p $PGPORT -c listen_addresses=''" -w start >/dev/null
(cd scripts; sed '/^select set_config(.*test.a/,$d' congregation-program.test.sql | "$PG_BIN/psql" -X -v ON_ERROR_STOP=1 >/dev/null)
"$PG_BIN/psql" -X -v ON_ERROR_STOP=1 -f scripts/smpw-shared-booking.test.sql -f scripts/smpw-location-admin.test.sql -f scripts/smpw-overseer-access.test.sql >/dev/null
# Two same-revision grant edits contend on the programme row lock.
P=00000000-0000-0000-0000-000000000401
A=00000000-0000-0000-0000-000000000010
B=00000000-0000-0000-0000-000000000020
U=00000000-0000-0000-0000-000000000012
V=00000000-0000-0000-0000-000000000005
W=00000000-0000-0000-0000-000000000016
R=$("$PG_BIN/psql" -XqAt -c "select access_revision from cong_private.smpw_programmes where id='$P'")
authsql(){ printf "set role authenticated; select set_config('test.uid','%s',false); select set_config('test.jwt',jsonb_build_object('aal','aal1','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);" "$1"; }
save(){ "$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$(authsql "$U") select public.save_smpw_publisher_access('$P','$A','$B','$1',$R,true,true);"; }
set +e
save "$V" >"$root/a" 2>&1 & pa=$!
save "$W" >"$root/b" 2>&1 & pb=$!
wait "$pa"; ac=$?; wait "$pb"; bc=$?
set -e
test $((ac+bc)) -ne 0
test $((ac*bc)) -eq 0
cat "$root/a" "$root/b" | grep -q smpw_access_changed
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "select public.assert_true((select count(*)=1 from cong_private.smpw_grants where programme_id='$P' and congregation_id='$B' and enabled and may_keyman),'only one revision winner');" >/dev/null
# A revoke that holds the programme lock must win against a subsequent claim.
R=$("$PG_BIN/psql" -XqAt -c "select access_revision from cong_private.smpw_programmes where id='$P'")
S=$("$PG_BIN/psql" -XqAt -c "select id from cong_private.smpw_slots where programme_id='$P' limit 1")
# W was enabled in either CAS result; revoke W first, keep transaction open
# until the concurrent claim reaches and waits on the programme row.
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 >"$root/revoke" 2>&1 <<SQL &
begin;
$(authsql "$U")
select public.save_smpw_publisher_access('$P','$A','$B','$W',$R,false,false);
\! touch "$root/revoke-locked"
select pg_sleep(1.5);
commit;
SQL
rev=$!
i=0; while [ ! -f "$root/revoke-locked" ]; do i=$((i+1)); test "$i" -lt 100 || { cat "$root/revoke"; exit 1; }; sleep .05; done
set +e
"$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "$(authsql "$W") select public.claim_smpw_seat('$P','$B','$S',3,gen_random_uuid());" >"$root/claim" 2>&1
cl=$?
wait "$rev"; rc=$?
set -e
test "$rc" = 0
test "$cl" != 0
grep -q smpw_forbidden "$root/claim"
echo 'SMPW overseer access: exact owner, scoped directory, explicit grants, non-revival, transfer epoch, revocation, CAS and concurrent claim denial passed.'
