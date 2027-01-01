#!/bin/sh
# Conditional legacy grant/policy rehearsal. Fresh local-only database.
set -eu
cd "$(dirname "$0")/.."
PG_BIN="${PG_BIN:-$(pg_config --bindir)}"
root=$(mktemp -d /tmp/cong-profile-insert-guard.XXXXXX)
export PGHOST="$root" PGPORT=54816 PGUSER="$(id -un)" PGDATABASE=postgres
cleanup() { "$PG_BIN/pg_ctl" -D "$root/data" -m immediate stop >/dev/null 2>&1 || true; rm -rf "$root"; }
trap cleanup EXIT INT TERM
"$PG_BIN/initdb" -D "$root/data" -A trust -U "$PGUSER" --no-locale --encoding=UTF8 >/dev/null
"$PG_BIN/pg_ctl" -D "$root/data" -l "$root/log" -o "-k $root -p $PGPORT -c listen_addresses=''" -w start >/dev/null
sed -n '/^CREATE OR REPLACE FUNCTION public.handle_new_user()/,/^  FOR EACH ROW EXECUTE FUNCTION public.handle_new_user();/p' \
  supabase/migrations/20250903194547_restore_complete_schema.sql >"$root/handle_new_user.sql"
[ -s "$root/handle_new_user.sql" ]
"$PG_BIN/psql" -X -v ON_ERROR_STOP=1 -v handle_new_user_sql="$root/handle_new_user.sql" -f scripts/profile-insert-scope-guard.test.sql >"$root/results"
# Hold a trusted deletion in flight while an existing-user upsert attempts
# to recreate the disappearing profile with unauthorized role+scope.
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 <<SQL >/dev/null &
begin;
delete from public.profiles where id='00000000-0000-0000-0000-000000000009';
select pg_advisory_lock(818181);
select pg_sleep(1.0);
commit;
select pg_advisory_unlock(818181);
SQL
delete_pid=$!
# Poll lock held by deleter (not elapsed-time assumption) before rival insert.
i=0
until "$PG_BIN/psql" -XAt -c "select exists(select 1 from pg_locks where locktype='advisory' and objid=818181 and granted)" | grep -qx t; do
  i=$((i+1)); [ "$i" -lt 100 ] || exit 1; sleep 0.01
done
status=0
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "set role authenticated; select set_config('test.uid','00000000-0000-0000-0000-000000000009',false); insert into public.profiles(id,congregation_id,privileges,role) values(auth.uid(),'00000000-0000-0000-0000-000000000020',array['Elder'],'admin') on conflict(id) do update set congregation_id=excluded.congregation_id,privileges=excluded.privileges,role=excluded.role;" >"$root/rival" 2>"$root/rival.err" || status=$?
wait "$delete_pid"
[ "$status" != 0 ]
grep -q profile_insert_scope_forbidden "$root/rival.err"
"$PG_BIN/psql" -Xq -v ON_ERROR_STOP=1 -c "select public.assert_true(not exists(select 1 from public.profiles where id='00000000-0000-0000-0000-000000000009'),'concurrent deletion cannot be re-minted with authority');" >/dev/null
echo "Conditional orphan profile insert regression, legacy upsert, signup and concurrent deletion checks passed."
