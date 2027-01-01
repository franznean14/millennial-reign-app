-- Synthetic disposable PostgreSQL fixture. Never run on a linked/production database.
create role anon;
create role authenticated;
create schema auth;
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('test.uid',true), '')::uuid
$$;
create function auth.jwt() returns jsonb language sql stable as $$
  select coalesce(nullif(current_setting('test.jwt',true),''),'{}')::jsonb
$$;
grant usage on schema auth to authenticated, anon;
create table auth.users (id uuid primary key, email text unique, email_confirmed_at timestamptz, is_anonymous boolean default false);
create type auth.factor_status as enum ('unverified','verified');
create table auth.mfa_factors (id uuid primary key default gen_random_uuid(), user_id uuid not null references auth.users, status auth.factor_status not null);
create table public.admin_users (user_id uuid primary key references auth.users);
create table public.profiles (
  id uuid primary key references auth.users, congregation_id uuid, group_name text,
  is_congregation_guest boolean not null default false, updated_at timestamptz not null default now(),
  privileges text[] not null default '{}', role text not null default 'user',
  first_name text not null default 'Synthetic', last_name text not null default 'Publisher',
  check (role in ('user','admin','superadmin'))
);
create table public.congregations (
  id uuid primary key default gen_random_uuid(), name text unique not null, address text,
  midweek_day smallint not null, midweek_start time not null, weekend_day smallint not null, weekend_start time not null,
  business_witnessing_enabled boolean not null default false,
  lat numeric, lng numeric, meeting_duration_minutes integer not null default 105,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  check (midweek_day between 1 and 5), check (weekend_day in (0,6))
);
-- Live schema metadata verified 2027-01-01: actual admin/elder/own
-- policies and profile assignment trigger, not a permissive stand-in.
alter table public.congregations enable row level security;
alter table public.profiles enable row level security;
alter table public.admin_users enable row level security;
create function public.is_admin(uid uuid) returns boolean language sql stable security definer
set search_path=public as $$ select exists (select 1 from public.admin_users where user_id=uid) $$;
create function public.my_congregation_id() returns uuid language sql stable security definer
set search_path=public as $$ select congregation_id from public.profiles where id=auth.uid() $$;
create policy block_all_client_access on public.admin_users for all to anon, authenticated
using(false) with check(false);
create policy "Profiles: Admin all" on public.profiles for all using(public.is_admin(auth.uid())) with check(public.is_admin(auth.uid()));
create policy "Profiles: Read own" on public.profiles for select using(id=auth.uid());
create policy "Profiles: Read congregation" on public.profiles for select using(congregation_id=public.my_congregation_id());
create policy "Profiles: Update own" on public.profiles for update using(id=auth.uid()) with check(id=auth.uid());
create policy "Congregations: Read own" on public.congregations for select using(
  public.is_admin(auth.uid()) or exists(select 1 from public.profiles me where me.id=auth.uid() and me.congregation_id=congregations.id));
create policy "Congregations: Admin write" on public.congregations for all using(public.is_admin(auth.uid())) with check(public.is_admin(auth.uid()));
create policy "Congregations: Elder update" on public.congregations for update using(
  exists(select 1 from public.profiles me where me.id=auth.uid() and me.privileges @> array['Elder']::text[] and me.congregation_id=congregations.id))
with check(exists(select 1 from public.profiles me where me.id=auth.uid() and me.privileges @> array['Elder']::text[] and me.congregation_id=congregations.id));
grant select,update on public.profiles to authenticated;
grant select,insert,update on public.congregations to authenticated, anon;
-- Exact function in the applied live April migration. Setup must go through
-- its trusted transaction path, not rely on an absent fixture trigger.
\ir ../supabase/migrations/20260402140000_profiles_allow_elder_admin_guest_toggle.sql
create trigger trg_profiles_self_update_bounds before update on public.profiles
for each row execute function public.profiles_enforce_self_update_bounds();
create function public.set_updated_at() returns trigger language plpgsql set search_path=public as $$
begin new.updated_at=now(); return new; end $$;
create trigger trg_profiles_updated_at before update on public.profiles for each row execute function public.set_updated_at();
create trigger trg_congregations_updated_at before update on public.congregations for each row execute function public.set_updated_at();

create function public.assert_true(p boolean, label text) returns void language plpgsql as $$
begin if p is distinct from true then raise exception 'Assertion failed: %', label; end if; end $$;

\ir ../supabase/migrations/20261221095135_verified_congregation_setup.sql
\ir ../supabase/migrations/20270101131005_profile_insert_scope_guard.sql

insert into auth.users (id,email,email_confirmed_at)
select lpad(i::text,32,'0')::uuid, 'p'||i||'@example.test', now() from generate_series(1,7) i;
insert into public.profiles(id) select id from auth.users;
insert into public.admin_users values ('00000000-0000-0000-0000-000000000001');
-- Fixture state only: each trusted update uses statement transaction context.
begin;
select set_config('app.allow_profile_congregation_update','1',true);
update public.profiles set group_name='old group', is_congregation_guest=true, privileges=array['Regular Pioneer']
where id = '00000000-0000-0000-0000-000000000002';
commit;
insert into public.congregations(id,name,address,midweek_day,midweek_start,weekend_day,weekend_start)
values ('00000000-0000-0000-0000-000000000010','Manduriao','Fixture',3,'19:00',0,'10:00');

-- Simulate the existing administrator and recipient enrolling MFA.
insert into auth.mfa_factors(user_id,status) values
 ('00000000-0000-0000-0000-000000000001','verified'),
 ('00000000-0000-0000-0000-000000000002','verified');
begin;
select set_config('app.allow_profile_congregation_update','1',true);
update public.profiles set congregation_id='00000000-0000-0000-0000-000000000010', privileges=array['Elder']
where id='00000000-0000-0000-0000-000000000003';
commit;

set role anon;
do $$ begin
  perform public.list_my_congregation_setup_grants();
  raise exception 'Expected anon denial';
exception when insufficient_privilege then null; end $$;
reset role;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
do $$ begin
  perform public.issue_congregation_setup_grant('p2@example.test','Arevalo','Fixture','Verified fixture',3::smallint,'19:00',0::smallint,'10:00');
  raise exception 'Expected only super-admin can issue';
exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
do $$ begin
  insert into public.congregations(name,midweek_day,midweek_start,weekend_day,weekend_start) values ('Bypass',3,'19:00',0,'10:00');
  raise exception 'Expected direct insert denied';
exception when insufficient_privilege then null; end $$;
-- Enrolled admin with no AAL2 may not issue or list.
do $$ begin
  perform public.issue_congregation_setup_grant('p2@example.test','Arevalo','Fixture','Verified fixture',3::smallint,'19:00',0::smallint,'10:00');
  raise exception 'Expected MFA requirement';
exception when insufficient_privilege then null; end $$;
do $$ begin
  perform public.list_pending_congregation_setup_grants();
  raise exception 'Expected MFA requirement for admin list';
exception when insufficient_privilege then null; end $$;
select set_config('test.jwt','{"aal":"aal2"}',false);
select public.issue_congregation_setup_grant('p2@example.test','Arevalo','Fixture','Verified fixture',3::smallint,'19:00',0::smallint,'10:00') as valid \gset
select public.issue_congregation_setup_grant('p4@example.test','Revoked congregation','Fixture','Verified fixture',3::smallint,'19:00',0::smallint,'10:00') as revoked \gset
select set_config('test.grant', :'revoked', false);
select set_config('test.jwt','{"aal":"aal1"}',false);
do $$ begin
  perform public.revoke_congregation_setup_grant(current_setting('test.grant')::uuid);
  raise exception 'Expected MFA requirement for revoke';
exception when insufficient_privilege then null; end $$;
select set_config('test.jwt','{"aal":"aal2"}',false);
select public.assert_true(public.revoke_congregation_setup_grant(:'revoked'), 'can revoke own pre-activation grant');
select public.issue_congregation_setup_grant('p5@example.test','Expired congregation','Fixture','Verified fixture',3::smallint,'19:00',0::smallint,'10:00') as expired \gset
select public.issue_congregation_setup_grant('p6@example.test','Fault test','Fixture','Verified fixture',3::smallint,'19:00',0::smallint,'10:00') as fault \gset
select public.issue_congregation_setup_grant('p7@example.test','Concurrent congregation','Fixture','Verified fixture',3::smallint,'19:00',0::smallint,'10:00') as concurrent \gset
reset role;
update cong_private.setup_grants set expires_at = now() - interval '1 day' where id = :'expired';
-- Fault injection inside the synthetic DB proves a successful INSERT cannot survive failed assignment.
create function public.fail_setup_assignment() returns trigger language plpgsql as $$
begin
  if new.id = '00000000-0000-0000-0000-000000000006' then raise exception 'fixture_assignment_failed'; end if;
  return new;
end $$;
create trigger fail_setup_assignment before update on public.profiles for each row execute function public.fail_setup_assignment();

set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select public.assert_true((select count(*)=0 from public.list_my_congregation_setup_grants()), 'another account sees no grant');
do $$ begin
  perform public.list_pending_congregation_setup_grants();
  raise exception 'ordinary user unexpectedly read super-admin listing';
exception when insufficient_privilege then null; end $$;
select set_config('test.grant', :'valid', false);
do $$ begin
  perform public.accept_congregation_setup_grant(current_setting('test.grant')::uuid);
  raise exception 'wrong account unexpectedly redeemed';
exception when others then if sqlerrm <> 'congregation_setup_unavailable' then raise; end if; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000004',false);
select set_config('test.grant', :'revoked', false);
do $$ begin
  perform public.accept_congregation_setup_grant(current_setting('test.grant')::uuid);
  raise exception 'revoked unexpectedly redeemed';
exception when others then if sqlerrm <> 'congregation_setup_unavailable' then raise; end if; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000005',false);
select set_config('test.grant', :'expired', false);
do $$ begin
  perform public.accept_congregation_setup_grant(current_setting('test.grant')::uuid);
  raise exception 'expired unexpectedly redeemed';
exception when others then if sqlerrm <> 'congregation_setup_unavailable' then raise; end if; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000006',false);
select set_config('test.grant', :'fault', false);
do $$ begin
  perform public.accept_congregation_setup_grant(current_setting('test.grant')::uuid);
  raise exception 'fault injection did not run';
exception when others then if sqlerrm <> 'fixture_assignment_failed' then raise; end if; end $$;
reset role;
select public.assert_true(not exists (select 1 from public.congregations where name='Fault test'), 'assignment failure rolled back congregation');
select public.assert_true((select redeemed_at is null from cong_private.setup_grants where id=:'fault'), 'assignment failure leaves grant unconsumed');

set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
select set_config('test.jwt','{"aal":"aal1"}',false);
select public.assert_true((select count(*)=0 from public.list_my_congregation_setup_grants()), 'enrolled recipient must complete MFA');
select set_config('test.grant', :'valid', false);
do $$ begin
  perform public.accept_congregation_setup_grant(current_setting('test.grant')::uuid);
  raise exception 'Expected recipient MFA requirement';
exception when insufficient_privilege then null; end $$;
select set_config('test.jwt','{"aal":"aal2"}',false);
select public.assert_true((select count(*)=1 from public.list_my_congregation_setup_grants()), 'only intended account sees correct grant');
select public.accept_congregation_setup_grant(:'valid') as workspace \gset
select public.assert_true(public.accept_congregation_setup_grant(:'valid') = :'workspace', 'retry returns same workspace');
select public.assert_true(public.can_manage_my_congregation_setup(:'workspace'), 'creator manages only assigned new workspace');
select public.assert_true((select count(*)=1 and min(name)='Arevalo' from public.congregations), 'new member cannot read Manduriao');
do $$ begin
  update public.profiles set congregation_id='00000000-0000-0000-0000-000000000010' where id=auth.uid();
  raise exception 'Expected direct profile reassignment denial';
exception when others then if sqlerrm <> 'congregation assignment cannot be changed from profile' then raise; end if; end $$;
do $$ begin
  update public.profiles set privileges=array['Elder'] where id=auth.uid();
  raise exception 'Expected elevation denial';
exception when others then if sqlerrm <> 'Only elders may change congregation privileges' then raise; end if; end $$;
select set_config('test.jwt','{"aal":"aal1"}',false);
select public.assert_true(not public.can_manage_my_congregation_setup(:'workspace'), 'setup manager requires completed enrolled MFA');
update public.congregations set address='MFA bypass' where id=:'workspace';
select set_config('test.jwt','{"aal":"aal2"}',false);
select public.assert_true((select address='Fixture' from public.congregations where id=:'workspace'), 'AAL1 did not change meeting details');
update public.congregations set address='Updated venue' where id=:'workspace';
update public.congregations set address='Must not write' where id='00000000-0000-0000-0000-000000000010';
select set_config('test.workspace', :'workspace', false);
do $$ begin
  update public.congregations set business_witnessing_enabled=true where id=current_setting('test.workspace')::uuid;
  raise exception 'manager unexpectedly changed BWI settings';
exception when others then if sqlerrm <> 'congregation_setup_meeting_details_only' then raise; end if; end $$;
do $$ begin
  update public.congregations set name='Replacement name' where id=current_setting('test.workspace')::uuid;
  raise exception 'manager unexpectedly changed verified name';
exception when others then if sqlerrm <> 'congregation_setup_verified_name' then raise; end if; end $$;
reset role;
select public.assert_true((select address='Updated venue' from public.congregations where id=:'workspace'), 'can edit own verified workspace');
select public.assert_true((select address='Fixture' from public.congregations where name='Manduriao'), 'Manduriao stayed unchanged');
select public.assert_true((select congregation_id=:'workspace' and group_name is null and not is_congregation_guest and privileges=array['Regular Pioneer'] from public.profiles where id='00000000-0000-0000-0000-000000000002'), 'new membership has no old group, guest or elder rights');

-- The pre-cutover web tab's original direct insert must fail; an existing
-- congregation elder's legitimate edit still works under its old policy.
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select set_config('test.jwt','{"aal":"aal1"}',false);
do $$ begin
  insert into public.congregations(name,midweek_day,midweek_start,weekend_day,weekend_start)
  values ('Old web tab bypass',3,'19:00',0,'10:00');
  raise exception 'Expected stale web tab direct insert denial';
exception when insufficient_privilege then null; end $$;
update public.congregations set address='Existing elder updated venue' where id='00000000-0000-0000-0000-000000000010';
reset role;
select public.assert_true((select address='Existing elder updated venue' from public.congregations where name='Manduriao'), 'legacy member meeting edit preserved');
select public.assert_true(not exists (select 1 from public.congregations where name='Old web tab bypass'), 'stale direct create never succeeded');

-- Stage 2A. No production UUID or data: an empty local owner registry must
-- fail closed; seed the one synthetic owner only inside this disposable DB.
\ir ../supabase/migrations/20270101110622_additional_congregation_setup.sql
select public.assert_true((select count(*)=0 from cong_private.creation_owner), 'no implicit owner in synthetic environment');
insert into cong_private.creation_owner(user_id) values ('00000000-0000-0000-0000-000000000001');
insert into public.admin_users values ('00000000-0000-0000-0000-000000000003');
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select set_config('test.jwt','{"aal":"aal2"}',false);
do $$ begin
  perform public.issue_additional_congregation_setup_grant('p2@example.test','Other admin bypass','Fixture','Verified fixture',3::smallint,'19:00',0::smallint,'10:00');
  raise exception 'Expected non-owner admin denial';
exception when insufficient_privilege then null; end $$;
do $$ begin
  perform public.issue_congregation_setup_grant('p2@example.test','Other admin first bypass','Fixture','Verified fixture',3::smallint,'19:00',0::smallint,'10:00');
  raise exception 'Expected non-owner admin denial for first creation';
exception when insufficient_privilege then null; end $$;

select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
select public.issue_additional_congregation_setup_grant('p2@example.test','Second verified unit','Fixture','Verified fixture',3::smallint,'19:00',0::smallint,'10:00') as additional \gset
select set_config('test.grant', :'additional',false);
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
do $$ begin
  perform public.accept_additional_congregation_setup_grant(current_setting('test.grant')::uuid);
  raise exception 'Expected wrong-recipient denial';
exception when others then if sqlerrm <> 'congregation_setup_unavailable' then raise; end if; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
select set_config('test.jwt','{"aal":"aal1"}',false);
select public.assert_true((select count(*)=0 from public.list_my_additional_congregation_setup_grants()), 'enrolled recipient AAL1 cannot read additional permit');
do $$ begin
  perform public.accept_additional_congregation_setup_grant(current_setting('test.grant')::uuid);
  raise exception 'Expected MFA denial';
exception when insufficient_privilege then null; end $$;
select set_config('test.jwt','{"aal":"aal2"}',false);
select public.assert_true((select count(*)=1 from public.list_my_additional_congregation_setup_grants()), 'recipient sees one additional permission');
select public.assert_true((select count(*)=0 from public.list_my_congregation_setup_grants()), 'additional permit not exposed to old first-creation reader');
do $$ begin
  perform public.accept_congregation_setup_grant(current_setting('test.grant')::uuid);
  raise exception 'Expected first-unit route refused for additional permit';
exception when others then if sqlerrm <> 'congregation_setup_unavailable' then raise; end if; end $$;
select public.accept_additional_congregation_setup_grant(:'additional') as additional_id \gset
select public.assert_true(public.accept_additional_congregation_setup_grant(:'additional')=:'additional_id','one-time additional redemption retry same receipt');
select public.assert_true((select congregation_id=:'workspace' from public.profiles where id=auth.uid()),'primary congregation never changed');
select public.assert_true((select count(*)=1 and min(congregation_name)='Second verified unit' from public.list_my_additional_congregations()),'additional membership isolated and visible via exact own RPC');
select public.assert_true((select count(*)=0 from public.congregations where id=:'additional_id'),'ordinary workspace read stays denied before switching cutover');
select public.assert_true(not public.can_manage_my_congregation_setup(:'additional_id'),'legacy active-workspace manager scope stays denied');
reset role;
select public.assert_true((select count(*)=1 from cong_private.additional_memberships where congregation_id=:'additional_id'),'one distinct additional membership');
select public.assert_true((select privileges=array['Regular Pioneer'] from public.profiles where id='00000000-0000-0000-0000-000000000002'),'no role propagation');

-- Owner can authorize their own exact verified unit without transferring
-- themselves. Two concurrent accepts run from the shell after this fixture.
begin;
select set_config('app.allow_profile_congregation_update','1',true);
update public.profiles set congregation_id='00000000-0000-0000-0000-000000000010' where id='00000000-0000-0000-0000-000000000001';
commit;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
select set_config('test.jwt','{"aal":"aal2"}',false);
select public.issue_additional_congregation_setup_grant('p1@example.test','Concurrent additional congregation','Fixture','Verified fixture',3::smallint,'19:00',0::smallint,'10:00');
reset role;

-- A guest conversion can preserve the primary pointer. It must still
-- withdraw the *setup manager* capability, independently of any separately
-- verified platform-admin or elder privileges under legacy policies.
\ir ../supabase/migrations/20270101133800_setup_manager_non_guest.sql
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
select set_config('test.jwt','{"aal":"aal2"}',false);
select public.assert_true(public.can_manage_my_congregation_setup(:'workspace'),'non-guest first creator retains scoped setup capability');
update public.congregations set address='Setup manager active venue' where id=:'workspace';
select public.assert_true((select address='Setup manager active venue' from public.congregations where id=:'workspace'),'active non-guest creator edits meeting venue');
reset role;
begin;
select set_config('app.allow_profile_congregation_update','1',true);
update public.profiles set is_congregation_guest=true where id='00000000-0000-0000-0000-000000000002';
commit;
set role authenticated;
select public.assert_true(not public.can_manage_my_congregation_setup(:'workspace'),'guest with unchanged primary loses setup capability');
update public.congregations set address='Guest must not edit' where id=:'workspace';
select public.assert_true((select address='Setup manager active venue' from public.congregations where id=:'workspace'),'guest setup manager cannot edit meeting venue');
reset role;
begin;
select set_config('app.allow_profile_congregation_update','1',true);
update public.profiles set congregation_id='00000000-0000-0000-0000-000000000010',is_congregation_guest=false
  where id='00000000-0000-0000-0000-000000000002';
commit;
set role authenticated;
select public.assert_true(not public.can_manage_my_congregation_setup(:'workspace'),'transfer cannot retain setup authority in original unit');
select public.assert_true(not public.can_manage_my_congregation_setup('00000000-0000-0000-0000-000000000010'),'transfer cannot inherit setup authority in unrelated unit');
update public.congregations set address='Former setup manager must not edit' where id=:'workspace';
reset role;
select public.assert_true((select address='Setup manager active venue' from public.congregations where id=:'workspace'),'transferred setup manager cannot edit old venue');
-- Restore the synthetic fixture's original membership. This scoped helper
-- does not introduce historical revocation semantics (separate rollout gate).
begin;
select set_config('app.allow_profile_congregation_update','1',true);
update public.profiles set congregation_id=:'workspace',is_congregation_guest=false
  where id='00000000-0000-0000-0000-000000000002';
commit;
