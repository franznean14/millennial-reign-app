-- Synthetic disposable PostgreSQL fixture. Never run on a linked/production database.
create role anon;
create role authenticated;
create schema auth;
create function auth.uid() returns uuid language sql stable as $$
  select nullif(current_setting('test.uid',true), '')::uuid
$$;
create function auth.jwt() returns jsonb language sql stable as $$
  select jsonb_build_object('role','authenticated','session_id',nullif(current_setting('test.uid',true),'')) || coalesce(nullif(current_setting('test.jwt',true),''),'{}')::jsonb
$$;
grant usage on schema auth to authenticated, anon;
create table auth.users (id uuid primary key, email text unique, email_confirmed_at timestamptz, is_anonymous boolean default false);
create table auth.sessions (id uuid primary key, user_id uuid not null references auth.users);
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
\ir ../supabase/migrations/20270101133800_setup_manager_non_guest.sql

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

\ir ../supabase/migrations/20270101141000_primary_weekly_duties.sql
insert into auth.users(id,email,email_confirmed_at,is_anonymous) values ('00000000-0000-0000-0000-000000000012','p12@example.test',now(),false);
insert into public.profiles(id,congregation_id,first_name,last_name) values ('00000000-0000-0000-0000-000000000012','00000000-0000-0000-0000-000000000010','Synthetic','Replacement');
insert into auth.mfa_factors(user_id,status) values ('00000000-0000-0000-0000-000000000002','verified'),('00000000-0000-0000-0000-000000000004','verified'),
 ('00000000-0000-0000-0000-000000000005','verified'),('00000000-0000-0000-0000-000000000007','verified');
insert into auth.sessions select id,id from auth.users;
select set_config('test.a','00000000-0000-0000-0000-000000000010',false);
select set_config('test.b','00000000-0000-0000-0000-000000000020',false);
select set_config('test.t','00000000-0000-0000-0000-000000000100',false);
select set_config('test.t2','00000000-0000-0000-0000-000000000101',false);
select set_config('test.w',(date_trunc('week',now() at time zone 'Asia/Manila')::date+7)::text,false);
select set_config('test.jwt', jsonb_build_object('aal','aal2','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);
select set_config('test.goodjwt',current_setting('test.jwt'),false);
-- Default off even for a genuine current verified AAL2 Elder; no implicit activation.
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
do $$ begin perform public.list_primary_duty_admin(current_setting('test.a')::uuid); raise exception 'disabled default admin read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.configure_primary_duty_timezone(current_setting('test.a')::uuid,'Asia/Manila'); raise exception 'disabled default write'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date); raise exception 'disabled default owner read'; exception when insufficient_privilege then null; end $$;
do $$ begin insert into cong_private.planner_rollout values(current_setting('test.a')::uuid,true,now()); raise exception 'client activated planner'; exception when insufficient_privilege then null; end $$;
reset role;
insert into cong_private.planner_rollout(congregation_id,enabled) values(current_setting('test.a')::uuid,true);

set role anon;
do $$ begin perform public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date); raise exception 'anon read'; exception when insufficient_privilege then null; end $$;
reset role;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
do $$ begin perform public.list_primary_duty_admin(current_setting('test.a')::uuid); raise exception 'publisher admin'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.generate_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.w')::date,'midweek'); raise exception 'publisher generate'; exception when insufficient_privilege then null; end $$;
do $$ begin perform 1 from cong_private.duty_events; raise exception 'direct audit read'; exception when insufficient_privilege then null; end $$;
do $$ begin insert into cong_private.duty_settings values(current_setting('test.a')::uuid,'Asia/Manila'); raise exception 'direct table write'; exception when insufficient_privilege then null; end $$;
select public.assert_true(jsonb_array_length(public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments')=0,'publisher sees only own published');
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
do $$ begin perform public.list_primary_duty_meetings(current_setting('test.a')::uuid,current_setting('test.w')::date); raise exception 'MS implicit coordinator'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000007',false);
do $$ begin perform public.list_primary_duty_admin(current_setting('test.a')::uuid); raise exception 'platform admin implicit coordinator'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000004',false);
do $$ begin perform public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date); raise exception 'guest read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.configure_primary_duty_timezone(current_setting('test.a')::uuid,'Asia/Manila'); raise exception 'guest elder managed'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
do $$ begin perform public.configure_primary_duty_timezone(current_setting('test.b')::uuid,'Asia/Manila'); raise exception 'secondary setup membership managed'; exception when insufficient_privilege then null; end $$;
select set_config('test.jwt',jsonb_build_object('aal','aal2','iat',extract(epoch from now()-interval '20 minutes')::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);
do $$ begin perform public.configure_primary_duty_timezone(current_setting('test.a')::uuid,'Asia/Manila'); raise exception 'stale elevated auth'; exception when insufficient_privilege then null; end $$;
select set_config('test.jwt',(current_setting('test.goodjwt')::jsonb||'{"aal":"aal1"}'::jsonb)::text,false);
do $$ begin perform public.configure_primary_duty_timezone(current_setting('test.a')::uuid,'Asia/Manila'); raise exception 'AAL1 managed'; exception when insufficient_privilege then null; end $$;
select set_config('test.jwt',jsonb_build_object('aal','aal2','iat',extract(epoch from now()-interval '2 minutes')::bigint,'exp',extract(epoch from now()-interval '1 minute')::bigint)::text,false);
do $$ begin perform public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date); raise exception 'expired token read'; exception when insufficient_privilege then null; end $$;
select set_config('test.jwt',current_setting('test.goodjwt'),false);
-- Revoked and wrong-subject signed-session claims must fail both read and write.
reset role;
delete from auth.sessions where id='00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$ begin perform public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date); raise exception 'revoked session read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.configure_primary_duty_timezone(current_setting('test.a')::uuid,'Asia/Manila'); raise exception 'revoked session write'; exception when insufficient_privilege then null; end $$;
reset role;
insert into auth.sessions values('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001');
set role authenticated;
select set_config('test.jwt',(current_setting('test.goodjwt')::jsonb||'{"session_id":"00000000-0000-0000-0000-000000000002"}'::jsonb)::text,false);
do $$ begin perform public.list_primary_duty_admin(current_setting('test.a')::uuid); raise exception 'wrong session owner'; exception when insufficient_privilege then null; end $$;
select set_config('test.jwt',(current_setting('test.goodjwt')::jsonb||'{"session_id":null}'::jsonb)::text,false);
do $$ begin perform public.list_primary_duty_admin(current_setting('test.a')::uuid); raise exception 'missing session'; exception when insufficient_privilege then null; end $$;
select set_config('test.jwt',current_setting('test.goodjwt'),false);
select public.assert_true(public.configure_primary_duty_timezone(current_setting('test.a')::uuid,'Asia/Manila')='Asia/Manila','explicit IANA timezone');
select public.assert_true(public.save_primary_duty_template(current_setting('test.a')::uuid,current_setting('test.t')::uuid,0,current_setting('test.w')::date,'Mic rover','both',2,true)=1,'custom two-slot recurring template');
select public.assert_true(public.save_primary_duty_template(current_setting('test.a')::uuid,current_setting('test.t2')::uuid,0,(current_setting('test.w')::date+7),'Outside attendant','weekend',1,true)=1,'second future template');
select public.assert_true(public.set_primary_duty_coordinator(current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000002',0,true)=1,'explicit elder delegation');
select public.assert_true(public.set_primary_duty_eligibility(current_setting('test.a')::uuid,current_setting('test.t')::uuid,'00000000-0000-0000-0000-000000000002',0,true)=1,'elder-approved first target');
select public.assert_true(public.set_primary_duty_eligibility(current_setting('test.a')::uuid,current_setting('test.t')::uuid,'00000000-0000-0000-0000-000000000003',0,true)=1,'elder-approved second target');
select public.assert_true(public.set_primary_duty_eligibility(current_setting('test.a')::uuid,current_setting('test.t')::uuid,'00000000-0000-0000-0000-000000000012',0,true)=1,'elder-approved replacement');
do $$ begin perform public.set_primary_duty_eligibility(current_setting('test.a')::uuid,current_setting('test.t')::uuid,'00000000-0000-0000-0000-000000000005',0,true); raise exception 'cross primary eligibility'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.set_primary_duty_eligibility(current_setting('test.a')::uuid,current_setting('test.t')::uuid,'00000000-0000-0000-0000-000000000004',0,true); raise exception 'guest eligibility'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.set_primary_duty_eligibility(current_setting('test.a')::uuid,current_setting('test.t')::uuid,'00000000-0000-0000-0000-000000000008',0,true); raise exception 'unconfirmed eligibility'; exception when invalid_parameter_value then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
do $$ begin perform public.set_primary_duty_eligibility(current_setting('test.a')::uuid,current_setting('test.t')::uuid,'00000000-0000-0000-0000-000000000007',0,true); raise exception 'coordinator grants eligibility'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.set_primary_duty_coordinator(current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000003',0,true); raise exception 'coordinator delegates'; exception when insufficient_privilege then null; end $$;
select public.assert_true(jsonb_array_length(public.list_primary_duty_eligible(current_setting('test.a')::uuid,current_setting('test.t')::uuid))=3,'approved pool only');
select set_config('test.m',public.generate_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.w')::date,'midweek')::text,false);
select set_config('test.e',public.generate_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.w')::date,'weekend')::text,false);
select public.assert_true(current_setting('test.m')::uuid<>current_setting('test.e')::uuid,'distinct midweek and weekend');
select public.assert_true(public.generate_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.w')::date,'midweek')::text=current_setting('test.m'),'idempotent generation');
select public.assert_true(jsonb_array_length(public.list_primary_duty_meetings(current_setting('test.a')::uuid,current_setting('test.w')::date)->'meetings')=2,'two occurrences');
select public.assert_true(public.assign_primary_duty(current_setting('test.a')::uuid,current_setting('test.m')::uuid,1,current_setting('test.t')::uuid,1,'00000000-0000-0000-0000-000000000003')=2,'assign draft');
do $$ begin perform public.assign_primary_duty(current_setting('test.a')::uuid,current_setting('test.m')::uuid,1,current_setting('test.t')::uuid,2,'00000000-0000-0000-0000-000000000002'); raise exception 'stale assignment'; exception when serialization_failure then null; end $$;
do $$ begin perform public.assign_primary_duty(current_setting('test.a')::uuid,current_setting('test.m')::uuid,2,current_setting('test.t')::uuid,2,'00000000-0000-0000-0000-000000000007'); raise exception 'unapproved assignment'; exception when invalid_parameter_value then null; end $$;
select public.assign_primary_duty(current_setting('test.a')::uuid,current_setting('test.m')::uuid,2,current_setting('test.t')::uuid,2,'00000000-0000-0000-0000-000000000003');
select public.assert_true((public.list_primary_duty_meetings(current_setting('test.a')::uuid,current_setting('test.w')::date)->'meetings'->0->'slots'->0->>'warning')='overlap','overlap warning');
do $$ begin perform public.transition_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,3,'review'); raise exception 'overlap reviewed'; exception when invalid_parameter_value then null; end $$;
select public.assign_primary_duty(current_setting('test.a')::uuid,current_setting('test.m')::uuid,3,current_setting('test.t')::uuid,2,'00000000-0000-0000-0000-000000000002');
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select public.assert_true(jsonb_array_length(public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments')=0,'draft hidden');
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
do $$ begin perform public.transition_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,4,'published'); raise exception 'publish before review'; exception when invalid_parameter_value then null; end $$;
select public.assert_true(public.transition_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,4,'review')=5,'review');
select public.assert_true(public.transition_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,5,'published')=6,'publish CAS');
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select public.assert_true(jsonb_array_length(public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments')=1,'own published slot only');
do $$ begin perform public.list_primary_duty_history(current_setting('test.a')::uuid,current_setting('test.m')::uuid,0); raise exception 'publisher history leak'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
select public.assert_true(public.assign_primary_duty(current_setting('test.a')::uuid,current_setting('test.m')::uuid,6,current_setting('test.t')::uuid,1,'00000000-0000-0000-0000-000000000012')=7,'amend published schedule into draft');
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select public.assert_true(jsonb_array_length(public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments')=1,'old published schedule survives draft amendment');
select set_config('test.uid','00000000-0000-0000-0000-000000000012',false);
select public.assert_true(jsonb_array_length(public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments')=0,'replacement draft hidden');
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
select public.transition_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,7,'review');
select public.transition_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,8,'published');
select public.assert_true(exists(select 1 from jsonb_array_elements(public.list_primary_duty_history(current_setting('test.a')::uuid,current_setting('test.m')::uuid,6)) e where e->>'action'='published_assignment' and e->>'old_assignee_id'='00000000-0000-0000-0000-000000000003' and e->>'new_assignee_id'='00000000-0000-0000-0000-000000000012' and e->>'revision'='9'),'immutable old/new publication audit');
select set_config('test.uid','00000000-0000-0000-0000-000000000012',false);
select public.assert_true(jsonb_array_length(public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments')=1,'replacement visible after re-review and publication');
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select public.assert_true(jsonb_array_length(public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments')=0,'outgoing assignment removed after publication');
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
-- On-demand template added after generation and publication. Explicit reconcile
-- never silently overwrites the published snapshot; it creates a new draft.
select set_config('test.t3','00000000-0000-0000-0000-000000000102',false);
select public.save_primary_duty_template(current_setting('test.a')::uuid,current_setting('test.t3')::uuid,0,current_setting('test.w')::date,'AV','midweek',1,true);
select public.set_primary_duty_eligibility(current_setting('test.a')::uuid,current_setting('test.t3')::uuid,'00000000-0000-0000-0000-000000000003',0,true);
select public.assert_true(jsonb_array_length(public.list_primary_duty_meetings(current_setting('test.a')::uuid,current_setting('test.w')::date)->'meetings'->0->'slots')=2,'new template not silently injected');
select public.assert_true(public.reconcile_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,9)=10,'explicit future reconcile');
select public.assert_true(public.reconcile_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,10)=10,'no-op reconcile idempotent');
select public.assert_true(jsonb_array_length(public.list_primary_duty_meetings(current_setting('test.a')::uuid,current_setting('test.w')::date)->'meetings'->0->'slots')=3,'new template slot added');
do $$ begin perform public.transition_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,10,'review'); raise exception 'unfilled new slot reviewed'; exception when invalid_parameter_value then null; end $$;
select public.assign_primary_duty(current_setting('test.a')::uuid,current_setting('test.m')::uuid,10,current_setting('test.t3')::uuid,1,'00000000-0000-0000-0000-000000000003');
select public.transition_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,11,'review');
select public.transition_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,12,'published');
select public.save_primary_duty_template(current_setting('test.a')::uuid,current_setting('test.t3')::uuid,1,current_setting('test.w')::date,'Audio and video','midweek',1,true);
select public.assert_true(public.reconcile_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,13)=14,'changed role requires explicit reassignment');
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select public.assert_true((public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments'->0->>'role')='AV','published old role label survives draft rename');
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
select public.assign_primary_duty(current_setting('test.a')::uuid,current_setting('test.m')::uuid,14,current_setting('test.t3')::uuid,1,'00000000-0000-0000-0000-000000000003');
select public.transition_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,15,'review');
select public.transition_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,16,'published');
select public.assert_true(exists(select 1 from jsonb_array_elements(public.list_primary_duty_history(current_setting('test.a')::uuid,current_setting('test.m')::uuid,13)) e where e->>'action'='published_assignment' and e->>'old_label'='AV' and e->>'new_label'='Audio and video'),'label change audited');
select public.save_primary_duty_template(current_setting('test.a')::uuid,current_setting('test.t3')::uuid,2,current_setting('test.w')::date,'Audio and video','midweek',1,false);
select public.assert_true(public.reconcile_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,17)=18,'explicit removal of future role');
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select public.assert_true((public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments'->0->>'role')='Audio and video','removed role remains visible until publication');
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
select public.transition_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,18,'review');
select public.transition_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,19,'published');
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select public.assert_true(jsonb_array_length(public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments')=0,'removed role hidden only after reviewed publication');
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
select public.save_primary_duty_template(current_setting('test.a')::uuid,current_setting('test.t')::uuid,1,(current_setting('test.w')::date+7),'Microphone team','both',1,true);
select public.assert_true(jsonb_array_length(public.list_primary_duty_meetings(current_setting('test.a')::uuid,current_setting('test.w')::date)->'meetings'->0->'slots')=2,'snapshot retains previous template slots');
select set_config('test.next',public.generate_primary_duty_meeting(current_setting('test.a')::uuid,(current_setting('test.w')::date+7),'midweek')::text,false);
select public.assert_true(jsonb_array_length(public.list_primary_duty_meetings(current_setting('test.a')::uuid,(current_setting('test.w')::date+7))->'meetings'->0->'slots')=1,'future template revised');
select set_config('test.start',(public.list_primary_duty_meetings(current_setting('test.a')::uuid,current_setting('test.w')::date)->'meetings'->0->>'meeting_at'),false);
select public.set_primary_duty_exception(current_setting('test.a')::uuid,current_setting('test.e')::uuid,1,'manual',current_setting('test.start')::timestamptz,false);
select public.assign_primary_duty(current_setting('test.a')::uuid,current_setting('test.e')::uuid,2,current_setting('test.t')::uuid,1,'00000000-0000-0000-0000-000000000002');
select public.assert_true(exists(select 1 from jsonb_array_elements(public.list_primary_duty_meetings(current_setting('test.a')::uuid,current_setting('test.w')::date)->'meetings') m cross join lateral jsonb_array_elements(m->'slots') s where m->>'id'=current_setting('test.e') and s->>'warning'='overlap'),'overlap across manual schedule');
select public.set_primary_duty_exception(current_setting('test.a')::uuid,current_setting('test.e')::uuid,3,'assembly',null,true);
do $$ begin perform public.assign_primary_duty(current_setting('test.a')::uuid,current_setting('test.e')::uuid,4,current_setting('test.t')::uuid,2,'00000000-0000-0000-0000-000000000003'); raise exception 'cancelled meeting editable'; exception when invalid_parameter_value then null; end $$;
reset role;
-- Tenant/profile transition invalidates approval and delegation permanently.
begin;
select set_config('app.allow_profile_congregation_update','1',true);
update public.profiles set is_congregation_guest=true where id='00000000-0000-0000-0000-000000000002';
update public.profiles set is_congregation_guest=false where id='00000000-0000-0000-0000-000000000002';
commit;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
do $$ begin perform public.list_primary_duty_meetings(current_setting('test.a')::uuid,current_setting('test.w')::date); raise exception 'returning guest retained coordinator'; exception when insufficient_privilege then null; end $$;
select public.assert_true(jsonb_array_length(public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments')=0,'returning guest retained no eligibility');
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
select public.assert_true(public.set_primary_duty_coordinator(current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000002',2,true)=3,'explicit reapproval coordinator');
select public.assert_true(public.set_primary_duty_eligibility(current_setting('test.a')::uuid,current_setting('test.t')::uuid,'00000000-0000-0000-0000-000000000002',2,true)=3,'explicit reapproval eligibility');
reset role;
-- Simulate current verified admin making a lawful membership transfer and rejoin
begin;
select set_config('app.allow_profile_congregation_update','1',true);
update public.profiles set congregation_id='00000000-0000-0000-0000-000000000020' where id='00000000-0000-0000-0000-000000000012';
commit;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
select public.assert_true(not (public.list_primary_duty_history(current_setting('test.a')::uuid,current_setting('test.m')::uuid,6)::text like '%00000000-0000-0000-0000-000000000012%'),'departed member masked from history response');
reset role;
begin;
select set_config('app.allow_profile_congregation_update','1',true);
update public.profiles set congregation_id='00000000-0000-0000-0000-000000000010' where id='00000000-0000-0000-0000-000000000012';
commit;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000012',false);
select public.assert_true(jsonb_array_length(public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments')=0,'returning transferred member retained no approval');
reset role;
-- concurrency runner uses future date/occurrence initially revision 1.
select public.assert_true((select revision=1 from cong_private.duty_occurrences where id=current_setting('test.next')::uuid),'future fixture revision');

update cong_private.duty_occurrences set meeting_at=now()-interval '2 hours',end_at=now()-interval '1 hour' where id=current_setting('test.m')::uuid;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
do $$ begin perform public.reconcile_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,20); raise exception 'past meeting reconciled'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.assign_primary_duty(current_setting('test.a')::uuid,current_setting('test.m')::uuid,20,current_setting('test.t')::uuid,1,'00000000-0000-0000-0000-000000000003'); raise exception 'past assignment edited'; exception when invalid_parameter_value then null; end $$;
reset role;

-- Existing published/assignment data is retained but hidden when release disables access.
reset role;
update cong_private.planner_rollout set enabled=false,changed_at=now() where congregation_id=current_setting('test.a')::uuid;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
do $$ begin perform public.list_primary_duty_meetings(current_setting('test.a')::uuid,current_setting('test.w')::date); raise exception 'disabled scoped admin read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date); raise exception 'disabled scoped owner read'; exception when insufficient_privilege then null; end $$;
reset role;
select public.assert_true((select count(*)>0 from cong_private.duty_occurrences where congregation_id=current_setting('test.a')::uuid),'disabling preserves occurrences');
update cong_private.planner_rollout set enabled=true,changed_at=now() where congregation_id=current_setting('test.a')::uuid;
