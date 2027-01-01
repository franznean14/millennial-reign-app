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
\ir ../supabase/migrations/20270101110622_additional_congregation_setup.sql
create policy "Profiles: Insert own" on public.profiles for insert with check(id=auth.uid());
grant insert on public.profiles to authenticated,anon;
\ir ../supabase/migrations/20270101131005_profile_insert_scope_guard.sql
\ir ../supabase/migrations/20270101131800_geographic_territories_primary.sql

insert into auth.users(id,email,email_confirmed_at,is_anonymous)
select lpad(i::text,32,'0')::uuid,'p'||i||'@example.test',case when i=8 then null else now() end,i=9
from generate_series(1,9) i;
insert into public.profiles(id,first_name,last_name) select id,'Synthetic','Member '||right(id::text,1) from auth.users;
insert into public.congregations(id,name,address,midweek_day,midweek_start,weekend_day,weekend_start)
values ('00000000-0000-0000-0000-000000000010','Primary A','Fixture',3,'19:00',0,'10:00'),
 ('00000000-0000-0000-0000-000000000020','Primary B','Fixture',3,'19:00',0,'10:00');
begin;
select set_config('app.allow_profile_congregation_update','1',true);
update public.profiles set congregation_id='00000000-0000-0000-0000-000000000010', group_name='Group A' where id not in ('00000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-000000000006');
update public.profiles set congregation_id='00000000-0000-0000-0000-000000000020', group_name='Group B', privileges=array['Elder'] where id='00000000-0000-0000-0000-000000000005';
update public.profiles set privileges=array['Elder'] where id='00000000-0000-0000-0000-000000000001';
update public.profiles set privileges=array['Ministerial Servant'] where id='00000000-0000-0000-0000-000000000002';
update public.profiles set privileges=array['Elder'],is_congregation_guest=true where id='00000000-0000-0000-0000-000000000004';
update public.profiles set role='superadmin' where id='00000000-0000-0000-0000-000000000007';
commit;
insert into public.admin_users values ('00000000-0000-0000-0000-000000000007');
insert into auth.mfa_factors(user_id,status) values ('00000000-0000-0000-0000-000000000001','verified');
-- Synthetic additional membership in B does not authorize ordinary B records.
insert into cong_private.setup_grants(id,recipient,issued_by,congregation_name,congregation_address,verification_reference,midweek_day,midweek_start,weekend_day,weekend_start,retained_workspace_id,redeemed_at,congregation_id)
values ('00000000-0000-0000-0000-000000000030','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000007','Primary B','Fixture','Synthetic verification',3,'19:00',0,'10:00','00000000-0000-0000-0000-000000000010',now(),'00000000-0000-0000-0000-000000000020');
insert into cong_private.additional_memberships(account_id,congregation_id,setup_grant_id)
values ('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000020','00000000-0000-0000-0000-000000000030');

select set_config('test.a','00000000-0000-0000-0000-000000000010',false);
select set_config('test.b','00000000-0000-0000-0000-000000000020',false);
select set_config('test.t','00000000-0000-0000-0000-000000000100',false);
select set_config('test.poly','[{"latitude":10.69,"longitude":122.55},{"latitude":10.70,"longitude":122.55},{"latitude":10.70,"longitude":122.56},{"latitude":10.69,"longitude":122.56}]',false);
select public.assert_true(cong_private.valid_territory_boundary(current_setting('test.poly')::jsonb),'valid square');
select public.assert_true(not cong_private.valid_territory_boundary('[{"latitude":10.69,"longitude":122.55},{"latitude":10.70,"longitude":122.56},{"latitude":10.70,"longitude":122.55},{"latitude":10.69,"longitude":122.56}]'),'bow tie');
select public.assert_true(not cong_private.valid_territory_boundary('[{"latitude":0,"longitude":0},{"latitude":1,"longitude":0},{"latitude":1,"longitude":1},{"latitude":0,"longitude":0}]'),'repeated closing vertex');
select public.assert_true(not cong_private.valid_territory_boundary('[{"latitude":90,"longitude":0},{"latitude":88,"longitude":0},{"latitude":88,"longitude":1}]'),'pole');
select public.assert_true(not cong_private.valid_territory_boundary('[{"latitude":0,"longitude":179},{"latitude":1,"longitude":179},{"latitude":1,"longitude":-179}]'),'dateline');
select public.assert_true(not cong_private.valid_territory_boundary('[{"latitude":0,"longitude":0},{"latitude":1,"longitude":0},{"latitude":0.5,"longitude":0},{"latitude":1,"longitude":1}]'),'fold');
select public.assert_true(not cong_private.valid_territory_boundary('[{"latitude":0,"longitude":0},{"latitude":1,"longitude":0},{"latitude":2,"longitude":0}]'),'zero area');
select public.assert_true(not cong_private.valid_territory_boundary('[{"latitude":"0","longitude":0},{"latitude":1,"longitude":0},{"latitude":1,"longitude":1}]'),'not numeric');
select public.assert_true(not cong_private.valid_territory_boundary('[{"latitude":0,"longitude":0,"extra":1},{"latitude":1,"longitude":0},{"latitude":1,"longitude":1}]'),'extra field');
select public.assert_true(not cong_private.valid_territory_boundary((select jsonb_agg(jsonb_build_object('latitude',i,'longitude',i)) from generate_series(1,251) i)),'over 250');

-- Malformed display labels must disappear from choices, rather than
-- blocking other territory reads. Unicode control and whitespace fixtures.
select public.assert_true(cong_private.safe_territory_label(U&'\00A0Group A\2003',120)='Group A','Unicode outer whitespace normalized');
select public.assert_true(cong_private.safe_territory_label('A'||chr(10)||'B',250) is null,'embedded line break rejected');
select public.assert_true(cong_private.safe_territory_label('A'||chr(8238)||'B',250) is null,'bidi format control rejected');
select public.assert_true(cong_private.safe_territory_label(repeat('x',251),250) is null,'oversized name rejected');
insert into auth.users(id,email,email_confirmed_at,is_anonymous)
values ('00000000-0000-0000-0000-000000000011','malformed@example.test',now(),false);
insert into public.profiles(id,first_name,last_name,congregation_id,group_name)
values ('00000000-0000-0000-0000-000000000011',repeat('x',251),'Bad','00000000-0000-0000-0000-000000000010','Group'||chr(8238)||'Bad');

set role anon;
do $$ begin perform public.list_my_territories(current_setting('test.a')::uuid); raise exception 'anon listed'; exception when insufficient_privilege then null; end $$;
reset role;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
select set_config('test.jwt','{"aal":"aal1"}',false);
do $$ begin perform public.list_my_territories(current_setting('test.a')::uuid); raise exception 'MFA bypass'; exception when insufficient_privilege then null; end $$;
select set_config('test.jwt','{"aal":"aal2"}',false);
select public.assert_true((public.list_my_territories(current_setting('test.a')::uuid)->>'can_manage')::boolean,'elder manager');
select public.assert_true(jsonb_array_length(public.list_my_territories(current_setting('test.a')::uuid)->'assignment_options')=5,'options only verified non-guests with safe display labels in primary: four members and group');
do $$ begin perform public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.t')::uuid,0,'Forbidden',current_setting('test.poly')::jsonb,'00000000-0000-0000-0000-000000000011',null); raise exception 'unsafe assignment label'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.list_my_territories(current_setting('test.b')::uuid); raise exception 'secondary bypass'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.save_my_territory(current_setting('test.b')::uuid,current_setting('test.t')::uuid,0,'Forbidden',current_setting('test.poly')::jsonb,null,null); raise exception 'secondary save'; exception when insufficient_privilege then null; end $$;
do $$ begin perform 1 from cong_private.geographic_territories; raise exception 'private table exposed'; exception when insufficient_privilege then null; end $$;
do $$ begin perform 1 from cong_private.geographic_territory_revisions; raise exception 'history exposed'; exception when insufficient_privilege then null; end $$;
do $$ begin perform cong_private.territory_assignment_options(current_setting('test.b')::uuid); raise exception 'private helper exposed'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.t')::uuid,0,'Forbidden',current_setting('test.poly')::jsonb,'00000000-0000-0000-0000-000000000005',null); raise exception 'cross member'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.t')::uuid,0,'Forbidden',current_setting('test.poly')::jsonb,null,'Group B'); raise exception 'cross group'; exception when invalid_parameter_value then null; end $$;
select public.assert_true((public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.t')::uuid,0,'Territory 1',current_setting('test.poly')::jsonb,'00000000-0000-0000-0000-000000000003',null)->>'revision')::int=1,'create at revision 1');
select public.assert_true(public.list_my_territories(current_setting('test.a')::uuid)#>>'{territories,0,assignment}'='Synthetic Member 3','member label');
do $$ begin perform public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.t')::uuid,0,'Duplicate',current_setting('test.poly')::jsonb,null,null); raise exception 'stale create'; exception when serialization_failure then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
select set_config('test.jwt','{"aal":"aal1"}',false);
select public.assert_true((public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.t')::uuid,1,'Territory 1',current_setting('test.poly')::jsonb,null,'Group A')->>'revision')::int=2,'ministerial servant edits with CAS');
select public.assert_true(public.list_my_territories(current_setting('test.a')::uuid)#>>'{territories,0,assignment}'='Group A','group label');
do $$ begin perform public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.t')::uuid,1,'Stale',current_setting('test.poly')::jsonb,null,null); raise exception 'stale update'; exception when serialization_failure then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select public.assert_true(not (public.list_my_territories(current_setting('test.a')::uuid)->>'can_manage')::bool,'publisher read');
select public.assert_true(jsonb_array_length(public.list_my_territories(current_setting('test.a')::uuid)->'assignment_options')=0,'publisher cannot enumerate assignment options');
do $$ begin perform public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.t')::uuid,2,'Not allowed',current_setting('test.poly')::jsonb,null,null); raise exception 'publisher wrote'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000004',false);
do $$ begin perform public.list_my_territories(current_setting('test.a')::uuid); raise exception 'guest read'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000005',false);
select public.assert_true(jsonb_array_length(public.list_my_territories(current_setting('test.b')::uuid)->'territories')=0,'other scope empty');
do $$ begin perform public.save_my_territory(current_setting('test.b')::uuid,current_setting('test.t')::uuid,2,'Cross scope',current_setting('test.poly')::jsonb,null,null); raise exception 'cross edit'; exception when serialization_failure then null; end $$;
-- A supplied UUID may deliberately collide with another congregation's ID;
-- the separate scoped key neither reveals nor modifies that other row.
select public.assert_true((public.save_my_territory(current_setting('test.b')::uuid,current_setting('test.t')::uuid,0,'Other territory',current_setting('test.poly')::jsonb,null,null)->>'revision')::int=1,'same UUID independent in other congregation');
select set_config('test.uid','00000000-0000-0000-0000-000000000006',false);
do $$ begin perform public.list_my_territories(current_setting('test.a')::uuid); raise exception 'unassigned read'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000007',false);
select public.assert_true(not (public.list_my_territories(current_setting('test.a')::uuid)->>'can_manage')::bool,'global admin alone cannot manage territories');
do $$ begin perform public.list_my_territories(current_setting('test.b')::uuid); raise exception 'global admin cross read'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000008',false);
do $$ begin perform public.list_my_territories(current_setting('test.a')::uuid); raise exception 'unconfirmed read'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000009',false);
do $$ begin perform public.list_my_territories(current_setting('test.a')::uuid); raise exception 'anonymous auth read'; exception when insufficient_privilege then null; end $$;
reset role;
select public.assert_true((select count(*)=2 from cong_private.geographic_territory_revisions where congregation_id=current_setting('test.a')::uuid),'exact immutable revisions');
-- Transfer assignee after assigning member, then check stale assignment is hidden, without rewriting geometry/revision.
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
select public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.t')::uuid,2,'Territory 1',current_setting('test.poly')::jsonb,'00000000-0000-0000-0000-000000000003',null);
reset role;
begin;
select set_config('app.allow_profile_congregation_update','1',true);
update public.profiles set congregation_id='00000000-0000-0000-0000-000000000020' where id='00000000-0000-0000-0000-000000000003';
commit;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
select public.assert_true(public.list_my_territories(current_setting('test.a')::uuid)#>'{territories,0,assignment_member_id}'='null'::jsonb,'departed assignee hidden');
select public.assert_true((public.list_my_territories(current_setting('test.a')::uuid)#>>'{territories,0,revision}')::int=3,'transfer does not rewrite revision');
reset role;
select public.assert_true((select count(*)=3 from cong_private.geographic_territory_revisions where congregation_id=current_setting('test.a')::uuid),'history unchanged after transfer');
