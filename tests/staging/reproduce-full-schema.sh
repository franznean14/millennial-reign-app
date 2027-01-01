#!/bin/bash
# Synthetic only. Creates a fresh private local cluster; never accept a DSN.
set -euo pipefail
cd "$(dirname "$0")/../.."
qa=$(mktemp -d /tmp/cong-field-full-schema.XXXXXX)
mkdir "$qa/socket"
initdb -D "$qa/db" -A trust --no-locale -E UTF8 > "$qa/init.log"
pg_ctl -D "$qa/db" -l "$qa/server.log" -o "-p 59372 -k $qa/socket -c listen_addresses=127.0.0.1" start
export PGHOST="$qa/socket" PGPORT=59372
psql -X -v ON_ERROR_STOP=1 -d postgres -f tests/staging/platform-synthetic.sql
run(){ psql -X -v ON_ERROR_STOP=1 --single-transaction -d postgres -f "$1" > "$qa/$(basename "$1").log" 2>&1; echo "PASS $(basename "$1")"; }
# Checked-in legacy migrations depend on the later complete baseline and
# early push policy fixes depend on the October push table. Reorder only
# these prerequisites for a new synthetic empty database.
run supabase/migrations/20250903194547_restore_complete_schema.sql
run supabase/migrations/20251018151018_add_push_subscriptions.sql
for f in supabase/migrations/202501*.sql; do run "$f"; done
for f in supabase/migrations/202509*.sql supabase/migrations/202510*.sql supabase/migrations/2026*.sql supabase/migrations/2027*.sql; do
 case "$f" in *restore_complete_schema.sql|*add_admin_user.sql|*20251018151018_add_push_subscriptions.sql|*field_service_version_contract.sql) continue;; esac
 run "$f"
done
run supabase/migrations/20270101134630_field_service_version_contract.sql
psql -X -v ON_ERROR_STOP=1 -d postgres -f tests/staging/seed-synthetic.sql
echo "Synthetic cluster: $qa"
echo "Stop with pg_ctl -D \"$qa/db\" -m fast stop"
