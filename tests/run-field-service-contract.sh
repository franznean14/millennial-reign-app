#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
qa=$(mktemp -d /tmp/cong-field-pg.XXXXXX)
mkdir "$qa/socket"
initdb -D "$qa/db" -A trust --no-locale > "$qa/init.log"
pg_ctl -D "$qa/db" -l "$qa/server.log" -o "-p 59371 -k $qa/socket -c listen_addresses=''" start >/dev/null
trap 'pg_ctl -D "$qa/db" -m fast stop >/dev/null' EXIT
psql_args=(-X -h "$qa/socket" -p 59371 -d postgres -v ON_ERROR_STOP=1)
psql "${psql_args[@]}" -f tests/field-service-contract.sql
# Set up committed fixture on this exact new cluster for independent sessions.
sed '/^SET LOCAL ROLE authenticated;/,$d' tests/field-service-contract.sql | sed "s@\\\\ir ../supabase/migrations/@\\\\i $(pwd)/supabase/migrations/@" > "$qa/setup.sql"
cat >> "$qa/setup.sql" <<'SQL'
INSERT INTO cong_field_private.enabled_owners VALUES('11111111-1111-4111-8111-111111111111');
UPDATE cong_field_private.config SET writes_enabled=true;
COMMIT;
SQL
psql "${psql_args[@]}" -f "$qa/setup.sql" > "$qa/setup.log"
for i in 1 2; do
  psql "${psql_args[@]}" -At > "$qa/write$i.log" <<SQL &
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('test.uid','11111111-1111-4111-8111-111111111111',true);
SELECT set_config('test.claims','{"role":"authenticated","aal":"aal1","session_id":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"}',true);
SELECT public.write_field_service_day('2026-12-30','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','0',gen_random_uuid(),$i,ARRAY['test'],'writer $i')->>'outcome';
SELECT pg_sleep(0.4);
COMMIT;
SQL
done
wait
results=$(cat "$qa"/write*.log | grep -E '^(saved|conflict)$' | sort | tr '\n' ' ')
test "$results" = "conflict saved "
psql "${psql_args[@]}" -Atc "SELECT CASE WHEN count(*)=1 AND min(hours) IN(1,2) THEN 'PASS: exactly one committed absent-day write' ELSE 'FAIL' END FROM public.daily_records WHERE date='2026-12-30'" | grep '^PASS'
echo 'PASS: independent concurrent sessions on same absent day produced one save, one conflict'
