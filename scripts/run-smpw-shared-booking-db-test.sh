#!/bin/sh
# Run only on a new disposable local cluster; never contacts Supabase.
set -eu
cd "$(dirname "$0")/.."
PG_BIN="${PG_BIN:-$(pg_config --bindir)}"
root=$(mktemp -d /tmp/cong-smpw-db.XXXXXX)
export PGHOST="$root" PGPORT=54828 PGUSER="$(id -un)" PGDATABASE=postgres
cleanup(){ "$PG_BIN/pg_ctl" -D "$root/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$root"; }
trap cleanup EXIT INT TERM
"$PG_BIN/initdb" -D "$root/data" -A trust -U "$PGUSER" --no-locale --encoding=UTF8 >/dev/null
"$PG_BIN/pg_ctl" -D "$root/data" -l "$root/log" -o "-k $root -p $PGPORT -c listen_addresses=''" -w start >/dev/null
# Reuse the live-policy fixture prelude (through inserts into synthetic auth.sessions).
(cd scripts; sed '/^select set_config(.*test.a/,$d' congregation-program.test.sql | "$PG_BIN/psql" -X -v ON_ERROR_STOP=1 >/dev/null)
"$PG_BIN/psql" -X -v ON_ERROR_STOP=1 -f scripts/smpw-shared-booking.test.sql >/dev/null
P=00000000-0000-0000-0000-000000000201
A=00000000-0000-0000-0000-000000000010
B=00000000-0000-0000-0000-000000000020
U=00000000-0000-0000-0000-000000000003
V=00000000-0000-0000-0000-000000000005
R1=00000000-0000-0000-0000-000000000212
R2=00000000-0000-0000-0000-000000000213
slot=$("$PG_BIN/psql" -XqAt -c "select id from cong_private.smpw_slots where location_id='00000000-0000-0000-0000-000000000202'")
slot2=$("$PG_BIN/psql" -XqAt -c "select id from cong_private.smpw_slots where location_id='00000000-0000-0000-0000-000000000203' and start_hour=6")
slot3=$("$PG_BIN/psql" -XqAt -c "select id from cong_private.smpw_slots where location_id='00000000-0000-0000-0000-000000000203' and start_hour=8")
day=$("$PG_BIN/psql" -XqAt -c "select local_day from cong_private.smpw_slots limit 1")
claim(){ "$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "set role authenticated; select set_config('test.uid','$1',false);select set_config('test.jwt',jsonb_build_object('aal','aal1','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);select public.claim_smpw_seat('$P','$2','$3',$4,'$5')::text;"; }
snapshot(){ "$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "set role authenticated; select set_config('test.uid','$1',false);select set_config('test.jwt',jsonb_build_object('aal','aal1','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);select public.read_smpw_snapshot('$P','$2','$day','$day')::text;"; }
# Cross-congregation simultaneous competition for the final volunteer seat.
claim "$U" "$A" "$slot" 3 "$R1" >"$root/a" & pa=$!
claim "$V" "$B" "$slot" 3 "$R2" >"$root/b" & pb=$!
wait "$pa"; wait "$pb"
tail -1 "$root/a" >"$root/ra"; tail -1 "$root/b" >"$root/rb"
grep -q '"status": "confirmed"' "$root/ra" && { winner="$U"; scope="$A"; req="$R1"; loser="$V"; loser_scope="$B"; other="$root/rb"; receipt="$root/ra"; } || { winner="$V"; scope="$B"; req="$R2"; loser="$U"; loser_scope="$A"; other="$root/ra"; receipt="$root/rb"; }
grep -q '"status": "confirmed"' "$receipt"; grep -q '"status": "full"' "$other"
# Simulate lost successful response by resending the identical payload.
claim "$winner" "$scope" "$slot" 3 "$req" | tail -1 >"$root/retry"
cmp "$receipt" "$root/retry"
snapshot "$winner" "$scope" | tail -1 >"$root/winnersnap"
snapshot "$loser" "$loser_scope" | tail -1 >"$root/losersnap"
python3 - "$root/winnersnap" "$root/losersnap" <<'PY'
import json,sys
a,b=[json.load(open(p)) for p in sys.argv[1:]]
assert len(a['my_bookings'])==1 and a['my_bookings'][0]['status']=='confirmed'
assert b['my_bookings']==[]
assert a['slots']==b['slots']
assert any(s['occupied_seats']==[2,3] for s in a['slots'])
assert len(a['slots'])==3
PY
claim "$winner" "$scope" "$slot2" 2 00000000-0000-0000-0000-000000000214 | tail -1 | grep -q '"status": "conflict"'
claim "$winner" "$scope" "$slot3" 2 00000000-0000-0000-0000-000000000215 | tail -1 | grep -q '"status": "confirmed"'
# A separate large site shares the fourth volunteer seat across congregations.
LARGE=00000000-0000-0000-0000-000000000204
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "insert into cong_private.smpw_locations(programme_id,id,name,enabled,keyman_count,volunteer_count) values('$P','$LARGE','Large capacity race',true,2,4);" >/dev/null
large=$("$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "set role authenticated;select set_config('test.uid','00000000-0000-0000-0000-000000000012',false);select set_config('test.jwt',jsonb_build_object('aal','aal1','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);select public.publish_smpw_slots('$P','$A',jsonb_build_array(jsonb_build_object('location_id','$LARGE','local_day','$day','start_hour',14)))->'slot_ids'->>0;" | tail -1)
claim "$U" "$A" "$large" 6 00000000-0000-0000-0000-000000000220 >"$root/large-a" & pa=$!
claim "$V" "$B" "$large" 6 00000000-0000-0000-0000-000000000221 >"$root/large-b" & pb=$!
wait "$pa"; wait "$pb"
cat "$root/large-a" "$root/large-b" | grep '"status":' > "$root/large-receipts"
python3 - "$root/large-receipts" <<'PY2'
import json,sys
receipts=[json.loads(line) for line in open(sys.argv[1])]
assert sorted(r["status"] for r in receipts)==["confirmed","full"]
assert all(r["seat"]==6 for r in receipts)
PY2
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "select public.assert_true((select count(*)=1 from cong_private.smpw_bookings where slot_id='$large' and seat=6),'one winner in large site race');delete from cong_private.smpw_receipts where slot_id='$large';delete from cong_private.smpw_bookings where slot_id='$large';delete from cong_private.smpw_slots where id='$large';delete from cong_private.smpw_locations where id='$LARGE';" >/dev/null
# Mismatched retry cannot create an additional booking.
if claim "$winner" "$scope" "$slot2" 2 "$req" >"$root/mismatch" 2>&1; then exit 1; fi
grep -q smpw_request_mismatch "$root/mismatch"
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "select public.assert_true((select count(*)=3 from cong_private.smpw_bookings),'two seats in original slot, one touching interval');update cong_private.smpw_congregations set enabled=false where programme_id='$P' and congregation_id='$scope';" >/dev/null
for operation in snapshot retry; do
 if [ "$operation" = snapshot ]; then
  if snapshot "$winner" "$scope" >"$root/denied" 2>&1; then exit 1; fi
 else
  if claim "$winner" "$scope" "$slot" 3 "$req" >"$root/denied" 2>&1; then exit 1; fi
 fi
 grep -q smpw_forbidden "$root/denied"
done
snapshot "$loser" "$loser_scope" | tail -1 | python3 -c 'import json,sys; assert json.load(sys.stdin)["my_bookings"]==[]'
discover(){ "$PG_BIN/psql" -XqAt -v ON_ERROR_STOP=1 -c "set role authenticated;select set_config('test.uid','$1',false);select set_config('test.jwt',jsonb_build_object('aal','aal1','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);select public.list_my_smpw_programmes()::text;"; }
discover "$winner" | tail -1 | python3 -c 'import json,sys; assert json.load(sys.stdin)["programmes"]==[]'
# Current membership is necessary independently from a durable grant.
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "begin;select set_config('app.allow_profile_congregation_update','1',true);update public.profiles set congregation_id='$scope' where id='$loser';commit;" >/dev/null
if snapshot "$loser" "$loser_scope" >"$root/transfer" 2>&1; then exit 1; fi
grep -q smpw_forbidden "$root/transfer"
discover "$loser" | tail -1 | python3 -c 'import json,sys; assert json.load(sys.stdin)["programmes"]==[]'
echo "SMPW shared booking candidate: two-congregation race, exact receipt, overlap, scope, zone and revocation passed."
