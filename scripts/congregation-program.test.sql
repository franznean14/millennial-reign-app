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
\ir ../supabase/migrations/20270101141100_primary_meeting_program.sql
\ir ../supabase/migrations/20270101161700_owner_meeting_pilot.sql
\ir ../supabase/migrations/20270101163300_automatic_program_week.sql
\ir ../supabase/migrations/20270101164231_recurring_meeting_schedule.sql
\ir ../supabase/migrations/20270101175115_read_saved_workbook_metadata.sql
\ir ../supabase/migrations/20270102154445_meeting_program_part_editor.sql
\ir ../supabase/migrations/20270102163913_read_primary_planner_window.sql
insert into auth.users(id,email,email_confirmed_at,is_anonymous)
select lpad(i::text,32,'0')::uuid,'p'||i||'@example.test',now(),false from generate_series(12,15) i;
insert into public.profiles(id,congregation_id,first_name,last_name,privileges)
select id,'00000000-0000-0000-0000-000000000010','Program','Synthetic',case when id='00000000-0000-0000-0000-000000000013' then array['Elder']::text[] else '{}'::text[] end
from auth.users where id in ('00000000-0000-0000-0000-000000000012','00000000-0000-0000-0000-000000000013','00000000-0000-0000-0000-000000000014','00000000-0000-0000-0000-000000000015');
insert into auth.mfa_factors(user_id,status) values ('00000000-0000-0000-0000-000000000002','verified'),('00000000-0000-0000-0000-000000000013','verified');
insert into auth.sessions select id,id from auth.users;
select set_config('test.a','00000000-0000-0000-0000-000000000010',false);
select set_config('test.b','00000000-0000-0000-0000-000000000020',false);
select set_config('test.t','00000000-0000-0000-0000-000000000100',false);
select set_config('test.w',(date_trunc('week',now() at time zone 'Asia/Manila')::date+7)::text,false);
select set_config('test.jwt', jsonb_build_object('aal','aal2','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
do $$ begin perform public.list_primary_program_authorities(current_setting('test.a')::uuid); raise exception 'disabled default authority read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.set_primary_program_authority(current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000013','overseer',0,true); raise exception 'disabled default program write'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.list_my_primary_program_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date); raise exception 'disabled default program owner read'; exception when insufficient_privilege then null; end $$;
reset role;
insert into cong_private.planner_rollout(congregation_id,enabled) values(current_setting('test.a')::uuid,true);

-- Synthetic document in the exact parser Codable shape; factual standard role
-- labels only, no real workbook body or any real profile data.
create function public.program_fixture(fingerprint text,changed_title text)
returns jsonb language sql stable as $$
with issue as (select date_trunc('month',current_setting('test.w')::date)::date as issue_day),
 weeks as (select d::date as week_day from issue cross join lateral generate_series(issue.issue_day,(issue.issue_day+interval '2 months'-interval '1 day')::date,'1 day'::interval) d where extract(isodow from d)=1),
 parts as (select jsonb_agg(jsonb_build_object('number',n,'section',section,'title',title,'durationMinutes',minutes,'kind',kind,'format',format,
     'references','[]'::jsonb,'slots',cong_private.program_part_rules(kind)) order by n) data
  from (values (1,'treasures','Invented teaching theme',10,'treasuresTalk','talk'),
     (2,'treasures','Spiritual Gems',10,'spiritualGems','questionAndAnswer'),
     (3,'treasures','Bible Reading',4,'bibleReading','reading'),
     (4,'fieldMinistry',changed_title,5,'startingConversation','demonstration'),
     (5,'living','Local Needs',15,'localNeeds','other'),
     (6,'living','Congregation Bible Study',30,'congregationBibleStudy','study')) p(n,section,title,minutes,kind,format))
select jsonb_build_object('sourceFingerprint',fingerprint,
  'issue',jsonb_build_object('startYear',extract(year from issue.issue_day),'startMonth',extract(month from issue.issue_day),
    'expectedWeekStarts',(select jsonb_agg(jsonb_build_object('year',extract(year from w.week_day),'month',extract(month from w.week_day),'day',extract(day from w.week_day)) order by w.week_day) from weeks w)),
  'weeks',(select jsonb_agg(jsonb_build_object('start',jsonb_build_object('year',extract(year from w.week_day),'month',extract(month from w.week_day),'day',extract(day from w.week_day)),
    'end',jsonb_build_object('year',extract(year from w.week_day+6),'month',extract(month from w.week_day+6),'day',extract(day from w.week_day+6)),
    'parts',parts.data,'possibleExceptions','[]'::jsonb) order by w.week_day) from weeks w cross join parts),
  'reviewIssues','[]'::jsonb) from issue
$$;
select set_config('test.doc',public.program_fixture(repeat('a',64),'Starting a Conversation')::text,false);
select set_config('test.changed',public.program_fixture(repeat('b',64),'Starting a Conversation: Reviewed change')::text,false);
select public.assert_true(cong_private.program_validate_import(current_setting('test.doc')::jsonb) is not null,'synthetic exact import payload valid');
select public.assert_true(cong_private.program_validate_import(jsonb_set(current_setting('test.doc')::jsonb,'{weeks,0,parts,3,slots,0,qualification}','"elder"')) is null,'tampered typed role rejected');
select public.assert_true(cong_private.program_validate_import(jsonb_set(current_setting('test.doc')::jsonb,'{weeks,0,parts,3,number}','3')) is null,'duplicate part rejected');
select public.assert_true(cong_private.program_validate_import(jsonb_set(current_setting('test.doc')::jsonb,'{reviewIssues}','[{"code":"unclearPartType"}]')) is null,'unresolved parser diagnostic rejected');
select public.assert_true(cong_private.program_validate_import(current_setting('test.doc')::jsonb #- '{weeks,0}') is null,'missing reviewed index week rejected');
select public.assert_true(cong_private.program_validate_import(jsonb_set(current_setting('test.doc')::jsonb,'{weeks,0,possibleExceptions}','["memorialWeek"]')) is null,'unreviewed calendar exception rejected');
set role anon;
do $$ begin perform public.list_my_primary_program_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date); raise exception 'anon program read'; exception when insufficient_privilege then null; end $$;
reset role;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000007',false);
do $$ begin perform public.list_primary_program_authorities(current_setting('test.a')::uuid); raise exception 'global admin program authority'; exception when insufficient_privilege then null;end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000004',false);
do $$ begin perform public.list_my_primary_program_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date); raise exception 'guest program own projection'; exception when insufficient_privilege then null;end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
do $$ begin perform public.list_primary_program_authorities(current_setting('test.b')::uuid); raise exception 'secondary metadata membership program authority'; exception when insufficient_privilege then null;end $$;
do $$ begin perform 1 from cong_private.program_imports; raise exception 'direct private import read'; exception when insufficient_privilege then null;end $$;
select public.configure_primary_duty_timezone(current_setting('test.a')::uuid,'Asia/Manila');
select public.save_primary_duty_template(current_setting('test.a')::uuid,current_setting('test.t')::uuid,0,current_setting('test.w')::date,'Microphone','weekend',1,true);
select public.set_primary_duty_eligibility(current_setting('test.a')::uuid,current_setting('test.t')::uuid,'00000000-0000-0000-0000-000000000014',0,true);
select set_config('test.m',public.generate_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.w')::date,'midweek')::text,false);
select set_config('test.e',public.generate_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.w')::date,'weekend')::text,false);
do $$ begin perform public.activate_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.m')::uuid,1); raise exception 'elder not appointed program activated'; exception when insufficient_privilege then null; end $$;
select public.assert_true(public.set_primary_program_authority(current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000013','overseer',0,true)=1,'explicit overseer appointment');
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
reset role;
delete from auth.sessions where id='00000000-0000-0000-0000-000000000013';
set role authenticated;
do $$ begin perform public.list_primary_program_week(current_setting('test.a')::uuid,current_setting('test.w')::date); raise exception 'revoked program session read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.set_primary_regular_conductor(current_setting('test.a')::uuid,null,0); raise exception 'revoked program session write'; exception when insufficient_privilege then null; end $$;
reset role;
insert into auth.sessions values('00000000-0000-0000-0000-000000000013','00000000-0000-0000-0000-000000000013');
set role authenticated;
select public.set_primary_program_authority(current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000002','student_helper',0,true);
select set_config('test.i',public.register_primary_program_import(current_setting('test.a')::uuid,'english-s38-2026-08-v2',current_setting('test.doc')::jsonb)::text,false);
select public.assert_true(public.register_primary_program_import(current_setting('test.a')::uuid,'english-s38-2026-08-v2',current_setting('test.doc')::jsonb)::text=current_setting('test.i'),'idempotent fingerprint');
do $$ begin perform public.register_primary_program_import(current_setting('test.a')::uuid,'english-s38-2026-08-v2',jsonb_set(current_setting('test.changed')::jsonb,'{sourceFingerprint}',to_jsonb(repeat('a',64)))); raise exception 'fingerprint collision accepted'; exception when invalid_parameter_value then null; end $$;
select set_config('test.j',public.register_primary_program_import(current_setting('test.a')::uuid,'english-s38-2026-08-v2',current_setting('test.changed')::jsonb)::text,false);
-- Reviewed workbook can be browsed even before any occurrence is activated.
select set_config('test.saved_read',public.read_primary_program_import(current_setting('test.a')::uuid,current_setting('test.i')::uuid)::text,false);
select public.assert_true(current_setting('test.saved_read')::jsonb->'metadata'=current_setting('test.doc')::jsonb,'exact registered metadata independent of meeting');
select public.assert_true(current_setting('test.saved_read')::jsonb->>'account_id'=current_setting('test.uid') and current_setting('test.saved_read')::jsonb->>'congregation_id'=current_setting('test.a') and current_setting('test.saved_read')::jsonb->>'id'=current_setting('test.i') and not(current_setting('test.saved_read')::jsonb?'registered_by'),'explicit scope/id and no registrar identity');
select public.assert_true(public.read_primary_program_import(current_setting('test.a')::uuid,current_setting('test.j')::uuid)->'metadata'=current_setting('test.changed')::jsonb,'distinct version remains independent');
do $$ begin perform public.read_primary_program_import(current_setting('test.b')::uuid,current_setting('test.i')::uuid); raise exception 'cross-congregation read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.read_primary_program_import(current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000999999'); raise exception 'unknown workbook read'; exception when invalid_parameter_value then null; end $$;
select public.assert_true(not has_function_privilege('anon','public.read_primary_program_import(uuid,uuid)','EXECUTE') and not has_function_privilege('anon','cong_private.read_primary_program_import(uuid,uuid)','EXECUTE'),'no anonymous workbook read');
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
do $$ begin perform public.read_primary_program_import(current_setting('test.a')::uuid,current_setting('test.i')::uuid); raise exception 'helper full workbook read'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);

select public.activate_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.m')::uuid,1);
select public.assert_true(jsonb_array_length(public.preview_primary_program_import(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.i')::uuid)->'diff')=8,'initial workbook slot diff');
select public.apply_primary_program_import(current_setting('test.a')::uuid,current_setting('test.m')::uuid,2,null,current_setting('test.i')::uuid);
select public.assert_true(public.apply_primary_program_import(current_setting('test.a')::uuid,current_setting('test.m')::uuid,3,current_setting('test.i')::uuid,current_setting('test.i')::uuid)=3,'identical reimport no-op');
do $$ begin perform public.transition_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,3,'review'); raise exception 'duty-only review bypass'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,3,'review'); raise exception 'unassigned combined reviewed'; exception when invalid_parameter_value then null; end $$;
-- Select candidate per role from exact scoped approved pool only, via explicit
-- approver RPC. Fixture does not imply automated human assignment.
do $$ declare k text; def integer; target uuid; rev integer:=3;
begin
  for k,def in select s->>'slot_key',(s->>'definition_revision')::integer from jsonb_array_elements(public.list_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.m')::uuid)->'slots') s loop
    target:=case when k='part:4:assistant' or k='part:6:reader' then '00000000-0000-0000-0000-000000000012'::uuid
      when k like 'part:3:%' or k like 'part:4:%' then '00000000-0000-0000-0000-000000000003'::uuid
      else '00000000-0000-0000-0000-000000000001'::uuid end;
    rev:=public.set_primary_program_eligibility(current_setting('test.a')::uuid,current_setting('test.m')::uuid,rev,k,def,target,0,true);
  end loop;
  perform set_config('test.r',rev::text,false);
end $$;
select set_config('test.window', public.read_primary_planner_window(current_setting('test.a')::uuid,array[current_setting('test.w')::date,current_setting('test.w')::date+7])::text,false);
select public.assert_true(jsonb_array_length(current_setting('test.window')::jsonb)=2,'window returns both exact weeks');
select public.assert_true(current_setting('test.window')::jsonb->0->'week'=public.list_primary_program_week(current_setting('test.a')::uuid,current_setting('test.w')::date),'window preserves verified week');
select public.assert_true(current_setting('test.window')::jsonb->0->'programs'->0->'program'=public.list_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.m')::uuid),'window preserves full authorized program');
select public.assert_true(jsonb_array_length(current_setting('test.window')::jsonb->0->'programs'->0->'eligible')>0,'window caches scoped eligible role candidates');
select public.assert_true(current_setting('test.window')::jsonb->0->'duties'=public.list_primary_duty_meetings(current_setting('test.a')::uuid,current_setting('test.w')::date),'window preserves scoped duties');
select public.assert_true(not has_function_privilege('anon','public.read_primary_planner_window(uuid,date[])','EXECUTE'),'no public or anon window');
do $$ begin perform public.read_primary_planner_window(current_setting('test.b')::uuid,array[current_setting('test.w')::date]); raise exception 'foreign window admitted'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.read_primary_planner_window(current_setting('test.a')::uuid,array[current_setting('test.w')::date,current_setting('test.w')::date]); raise exception 'duplicate week accepted'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.read_primary_planner_window(current_setting('test.a')::uuid,array[current_setting('test.w')::date+1]); raise exception 'non Monday accepted'; exception when invalid_parameter_value then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
select set_config('test.helper_window',public.read_primary_planner_window(current_setting('test.a')::uuid,array[current_setting('test.w')::date])::text,false);
select public.assert_true(current_setting('test.helper_window')::jsonb->0->'duties'='null'::jsonb AND jsonb_array_length(current_setting('test.helper_window')::jsonb->0->'duty_names')=0,'helper no operational duties');
select public.assert_true(jsonb_array_length(current_setting('test.helper_window')::jsonb->0->'programs'->0->'program'->'slots')=3,'helper only allowed student program roles');
select public.assert_true(NOT EXISTS(select 1 from jsonb_array_elements(current_setting('test.helper_window')::jsonb->0->'programs'->0->'eligible') x where x->>'slot_key' not in ('part:3:student','part:4:student','part:4:assistant')),'helper only exact allowed eligibility');
select public.assert_true(jsonb_array_length(public.list_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.m')::uuid)->'slots')=3,'student helper sees only three student/assistant roles');
select public.assert_true(jsonb_array_length(public.list_primary_program_week(current_setting('test.a')::uuid,current_setting('test.w')::date)->'meetings')=1,'student helper discovers only activated program meeting');
do $$ begin perform public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'part:1:presenter','00000000-0000-0000-0000-000000000001',false,'manual_override'); raise exception 'helper nonstudent assigned'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.set_primary_program_eligibility(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'part:3:student',1,'00000000-0000-0000-0000-000000000014',0,true); raise exception 'helper approved eligibility'; exception when insufficient_privilege then null; end $$;
select set_config('test.r',public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'part:3:student','00000000-0000-0000-0000-000000000003',false,'manual_override')::text,false);
select set_config('test.r',public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'part:4:student','00000000-0000-0000-0000-000000000003',false,'manual_override')::text,false);
select set_config('test.r',public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'part:4:assistant','00000000-0000-0000-0000-000000000012',false,'manual_override')::text,false);
do $$ begin perform public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'review'); raise exception 'helper combined reviewed'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
do $$ declare k text; target uuid; rev integer:=current_setting('test.r')::integer;
begin
  for k in select s->>'slot_key' from jsonb_array_elements(public.list_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.m')::uuid)->'slots') s
    where s#>>'{definition,student}'='false' loop
    target:=case when k='part:6:reader' then '00000000-0000-0000-0000-000000000012'::uuid else '00000000-0000-0000-0000-000000000001'::uuid end;
    rev:=public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.m')::uuid,rev,k,target,false,'manual_override');
  end loop;
  perform set_config('test.r',rev::text,false);
end $$;
do $$ begin perform public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'review'); raise exception 'unconfirmed pair reviewed'; exception when invalid_parameter_value then null; end $$;
select set_config('test.r',public.review_primary_program_pair(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,4,2,2)::text,false);
select set_config('test.r',public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'review')::text,false);
select set_config('test.r',public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'published')::text,false);
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select public.assert_true(jsonb_array_length(public.list_my_primary_program_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments')=2,'only own two published student parts');
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
select public.assert_true(jsonb_array_length(public.preview_primary_program_import(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.j')::uuid)->'diff')=2,'only changed student/assistant metadata diff');
select set_config('test.r',public.apply_primary_program_import(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,current_setting('test.i')::uuid,current_setting('test.j')::uuid)::text,false);
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select public.assert_true(jsonb_array_length(public.list_my_primary_program_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments')=2,'previous publication retained during reimport');
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
select public.assert_true(exists(select 1 from jsonb_array_elements(public.list_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.m')::uuid)->'slots') s where s->>'slot_key'='part:4:student' and s->>'member_id' is null and s->>'published_member_id'='00000000-0000-0000-0000-000000000003'),'changed metadata cleared only draft');
do $$ begin perform public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'part:4:student','00000000-0000-0000-0000-000000000003',false,'manual_override'); raise exception 'old approval reused after changed role'; exception when invalid_parameter_value then null; end $$;
-- Explicit workbook override: chairman talk links to the same weekly role,
-- service overseer is a separately approved nonstudent presenter. Existing
-- publication stays visible until revised program is reviewed and published.
reset role;
with candidate as (select current_setting('test.changed')::jsonb doc), chosen as (
  select (ord-1)::text idx from candidate cross join lateral jsonb_array_elements(doc->'weeks') with ordinality w(v,ord)
  where cong_private.program_day(v->'start')=current_setting('test.w')::date
), patched as (
  select jsonb_set(jsonb_set(jsonb_set(doc,'{sourceFingerprint}',to_jsonb(repeat('c',64))),
    array['weeks',idx,'parts','3'],jsonb_build_object('number',4,'section','fieldMinistry','title','Making Disciples','durationMinutes',2,'kind','chairmanTalk','format','talk','references','[]'::jsonb,
      'slots',cong_private.program_part_rules('chairmanTalk'))),
    array['weeks',idx,'parts','4'],jsonb_build_object('number',5,'section','living','title','Service overseer topic','durationMinutes',15,'kind','serviceOverseerTalk','format','talk','references','[]'::jsonb,
      'slots',cong_private.program_part_rules('serviceOverseerTalk'))) doc from candidate,chosen)
select set_config('test.explicit',doc::text,false) from patched;
select public.assert_true(cong_private.program_validate_import(current_setting('test.explicit')::jsonb) is not null,'explicit workbook overrides accepted');
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
select set_config('test.k',public.register_primary_program_import(current_setting('test.a')::uuid,'english-s38-2026-08-v2',current_setting('test.explicit')::jsonb)::text,false);
select set_config('test.r',public.apply_primary_program_import(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,current_setting('test.j')::uuid,current_setting('test.k')::uuid)::text,false);
select public.assert_true(exists(select 1 from jsonb_array_elements(public.list_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.m')::uuid)->'slots') s
  where s->>'slot_key'='part:4:chairman' and s#>>'{definition,linked_weekly_role}'='role:chairman' and s->>'member_id'='00000000-0000-0000-0000-000000000001'),'chairman talk follows actual weekly chair');
do $$ begin perform public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'part:4:chairman','00000000-0000-0000-0000-000000000013',false,'manual_override'); raise exception 'independent chairman talk assignment'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.set_primary_program_eligibility(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'part:4:chairman',1,'00000000-0000-0000-0000-000000000013',0,true); raise exception 'independent chairman talk approval'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.set_primary_program_eligibility(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'part:5:presenter',2,'00000000-0000-0000-0000-000000000003',0,true); raise exception 'service overseer unqualified nonelder'; exception when invalid_parameter_value then null; end $$;
select set_config('test.r',public.set_primary_program_eligibility(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'part:5:presenter',2,'00000000-0000-0000-0000-000000000001',0,true)::text,false);
select set_config('test.r',public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'part:5:presenter','00000000-0000-0000-0000-000000000001',false,'manual_override')::text,false);
select set_config('test.r',public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'review')::text,false);
select set_config('test.r',public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.r')::integer,'published')::text,false);
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
select public.assert_true(exists(select 1 from jsonb_array_elements(public.list_my_primary_program_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments') s
  where s->>'part_number'='4' and s->>'role'='chairman'),'linked chairman talk appears on own published program');
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
-- Weekend program and operational role share the same occurrence.
select public.activate_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.e')::uuid,1);
select public.set_primary_regular_conductor(current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000001',0);
select public.assert_true(jsonb_array_length(public.list_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.e')::uuid)->'slots')=6,'six weekend roles');
select set_config('test.r2','2',false);
do $$ declare k text;rev integer:=2;
begin
  for k in select s->>'slot_key' from jsonb_array_elements(public.list_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.e')::uuid)->'slots') s loop
    rev:=public.set_primary_program_eligibility(current_setting('test.a')::uuid,current_setting('test.e')::uuid,rev,k,1,'00000000-0000-0000-0000-000000000001',0,true);
  end loop;perform set_config('test.r2',rev::text,false);
end $$;
select set_config('test.r2',public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'role:chairman','00000000-0000-0000-0000-000000000001',false,'manual_override')::text,false);
select public.assert_true(exists(select 1 from jsonb_array_elements(public.list_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.e')::uuid)->'slots') s where s->>'slot_key'='role:opening_prayer' and s#>>'{suggestion,candidate}'='00000000-0000-0000-0000-000000000001' and s->>'member_id' is null),'suggestion derived without auto assignment');
select set_config('test.r2',public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'role:opening_prayer','00000000-0000-0000-0000-000000000001',false,'accepted_suggestion',2)::text,false);
select set_config('test.r2',public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'role:public_talk_speaker',null,true,'manual_override')::text,false);
select public.assert_true(exists(select 1 from jsonb_array_elements(public.list_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.e')::uuid)->'slots') s where s->>'slot_key'='role:public_talk_speaker' and s->>'warning'='visitor_verification_required'),'visitor placeholder blocks review');
do $$ begin perform public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'review'); raise exception 'visitor published'; exception when invalid_parameter_value then null; end $$;
select set_config('test.r2',public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'role:public_talk_speaker','00000000-0000-0000-0000-000000000001',false,'manual_override')::text,false);
select set_config('test.r2',public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'role:closing_prayer','00000000-0000-0000-0000-000000000001',false,'accepted_suggestion',3)::text,false);
select set_config('test.r2',public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'role:watchtower_reader','00000000-0000-0000-0000-000000000001',false,'manual_override')::text,false);
select set_config('test.r2',public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'role:watchtower_conductor','00000000-0000-0000-0000-000000000001',false,'accepted_suggestion',1)::text,false);
select public.set_primary_duty_eligibility(current_setting('test.a')::uuid,current_setting('test.t')::uuid,'00000000-0000-0000-0000-000000000001',0,true);
select set_config('test.r2',public.assign_primary_duty(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,current_setting('test.t')::uuid,1,'00000000-0000-0000-0000-000000000001')::text,false);
do $$ begin perform public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'review'); raise exception 'cross-track overlap reviewed'; exception when invalid_parameter_value then null;end $$;
select set_config('test.r2',public.assign_primary_duty(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,current_setting('test.t')::uuid,1,'00000000-0000-0000-0000-000000000014')::text,false);
select set_config('test.r2',public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'review')::text,false);
select set_config('test.r2',public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'published')::text,false);
select set_config('test.uid','00000000-0000-0000-0000-000000000014',false);
select public.assert_true(jsonb_array_length(public.list_my_primary_duty_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments')=1,'combined publication duty projection');
select public.assert_true(jsonb_array_length(public.list_my_primary_program_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date)->'assignments')=0,'no unrelated program data');
reset role;
-- Grantor revocation / reappointment does not revive student-helper authority.
-- Use existing published weekend plan, edit exact draft, approve, revoke
-- overseer between review/publication, reappoint same account, stale review fails.
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
select set_config('test.r2',public.set_primary_program_eligibility(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'role:opening_prayer',1,'00000000-0000-0000-0000-000000000012',0,true)::text,false);
select set_config('test.r2',public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'role:opening_prayer','00000000-0000-0000-0000-000000000012',false,'manual_override')::text,false);
select set_config('test.r2',public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'review')::text,false);
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
select public.set_primary_program_authority(current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000013','overseer',1,false);
select public.set_primary_program_authority(current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000013','overseer',2,true);
select public.assert_true(not exists(select 1 from jsonb_array_elements(public.list_primary_planner_authority_history(current_setting('test.a')::uuid,0)) e where e->>'source'='program_eligibility'),'non-overseer Elder audit hides program participant eligibility');
select public.assert_true(exists(select 1 from jsonb_array_elements(public.list_primary_planner_authority_history(current_setting('test.a')::uuid,0)) e
  where e->>'source'='program_authorities' and e->>'capability'='student_helper' and e->>'old_active'='true' and e->>'new_active'='false'),'revocation trigger audit');
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
do $$ begin perform public.list_primary_program_week(current_setting('test.a')::uuid,current_setting('test.w')::date); raise exception 'helper restored by overseer reappointment'; exception when insufficient_privilege then null; end $$;
do $$ begin perform 1 from cong_private.planner_authority_events; raise exception 'helper direct audit read'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
do $$ begin perform public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'published'); raise exception 'stale review authority republished'; exception when invalid_parameter_value then null; end $$;
select set_config('test.r2',public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'review')::text,false);
select set_config('test.r2',public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.r2')::integer,'published')::text,false);
-- Prepare mixed duty/program writers with one shared expected revision.
select set_config('test.race',public.generate_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.w')::date+7,'weekend')::text,false);
select public.activate_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.race')::uuid,1);
select public.set_primary_program_eligibility(current_setting('test.a')::uuid,current_setting('test.race')::uuid,2,'role:chairman',1,'00000000-0000-0000-0000-000000000001',0,true);
reset role;
select public.assert_true((select revision=3 from cong_private.duty_occurrences where id=current_setting('test.race')::uuid),'mixed race starts at one revision');

-- Even an appointed Overseer and published recipient cannot access a paused scope.
reset role;
update cong_private.planner_rollout set enabled=false,changed_at=now() where congregation_id=current_setting('test.a')::uuid;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
do $$ begin perform public.list_primary_program_week(current_setting('test.a')::uuid,current_setting('test.w')::date); raise exception 'disabled program planner read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.read_primary_program_import(current_setting('test.a')::uuid,current_setting('test.i')::uuid); raise exception 'disabled workbook read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.set_primary_regular_conductor(current_setting('test.a')::uuid,null,0); raise exception 'disabled program write'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000014',false);
do $$ begin perform public.list_my_primary_program_assignments(current_setting('test.a')::uuid,current_setting('test.w')::date,current_setting('test.w')::date); raise exception 'disabled program owner read'; exception when insufficient_privilege then null; end $$;
reset role;
select public.assert_true((select count(*)>0 from cong_private.program_events where congregation_id=current_setting('test.a')::uuid),'disabling preserves program history');
update cong_private.planner_rollout set enabled=true,changed_at=now() where congregation_id=current_setting('test.a')::uuid;

-- Owner test capability is separate from real appointments. Default-off
-- and only the live creation_owner + admin + scoped Elder + MFA may use it.
begin;
insert into public.admin_users values('00000000-0000-0000-0000-000000000001');
insert into cong_private.creation_owner(user_id) values('00000000-0000-0000-0000-000000000001');
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
do $$ begin perform public.list_primary_program_week(current_setting('test.a')::uuid,current_setting('test.w')::date); raise exception 'default owner pilot access'; exception when insufficient_privilege then null; end $$;
do $$ begin perform 1 from cong_private.planner_owner_pilot; raise exception 'direct pilot read'; exception when insufficient_privilege then null; end $$;
do $$ begin insert into cong_private.planner_owner_pilot values(current_setting('test.a')::uuid,auth.uid(),true,1,now()+interval '1 day',now()); raise exception 'self-granted pilot'; exception when insufficient_privilege then null; end $$;
reset role;
insert into cong_private.planner_owner_pilot(congregation_id,owner_id,enabled,revision,expires_at)
values(current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000001',true,1,now()+interval '1 day');
select public.assert_true(not cong_private.program_overseer(current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000001'),'pilot is not real overseer');
set role authenticated;
select public.assert_true((public.list_primary_program_week(current_setting('test.a')::uuid,current_setting('test.w')::date)->>'can_manage_nonstudent')::boolean,'exact owner sees full planner');
select public.assert_true(public.read_primary_program_import(current_setting('test.a')::uuid,current_setting('test.i')::uuid)->'metadata'=current_setting('test.doc')::jsonb,'authorized pilot sees saved issue without occurrence');
select public.assert_true(jsonb_array_length(public.list_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.e')::uuid)->'slots')=6,'pilot sees all six weekend slots');
-- Pair review also records a pilot revision; revocation never leaves a
-- review that can be reused by an ordinary appointed overseer.
savepoint pilot_pair;
reset role;
select set_config('test.pairrev',(select revision::text from cong_private.duty_occurrences where id=current_setting('test.m')::uuid),false);
set role authenticated;
select set_config('test.pairrev',public.apply_primary_program_import(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.pairrev')::integer,current_setting('test.k')::uuid,current_setting('test.i')::uuid)::text,false);
do $$ declare k text; d integer; a integer; target uuid; rev integer:=current_setting('test.pairrev')::integer;
begin
  for k,d in select x->>'slot_key',(x->>'definition_revision')::integer from jsonb_array_elements(public.list_primary_program_plan(current_setting('test.a')::uuid,current_setting('test.m')::uuid)->'slots') x where x->>'slot_key' in ('part:4:student','part:4:assistant') and (x->>'draft_active')::boolean loop
    target:=case when k='part:4:student' then '00000000-0000-0000-0000-000000000003'::uuid else '00000000-0000-0000-0000-000000000012'::uuid end;
    rev:=public.set_primary_program_eligibility(current_setting('test.a')::uuid,current_setting('test.m')::uuid,rev,k,d,target,0,true);
    rev:=public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.m')::uuid,rev,k,target,false,'manual_override');
  end loop;
  perform set_config('test.pairrev',rev::text,false);
end $$;
reset role;
select set_config('test.ps',(select assignment_revision::text from cong_private.program_slots where occurrence_id=current_setting('test.m')::uuid and slot_key='part:4:student'),false);
select set_config('test.pa',(select assignment_revision::text from cong_private.program_slots where occurrence_id=current_setting('test.m')::uuid and slot_key='part:4:assistant'),false);
set role authenticated;
select set_config('test.pairrev',public.review_primary_program_pair(current_setting('test.a')::uuid,current_setting('test.m')::uuid,current_setting('test.pairrev')::integer,4,current_setting('test.ps')::integer,current_setting('test.pa')::integer)::text,false);
reset role;
select public.assert_true((select authority_revision=-1 from cong_private.program_pair_reviews where occurrence_id=current_setting('test.m')::uuid and part_number=4),'pilot pair review audit revision');
select public.assert_true(cong_private.program_slot_warning(current_setting('test.a')::uuid,current_setting('test.m')::uuid,'part:4:assistant') is distinct from 'pair_review_required','active pilot pair review valid');
update cong_private.planner_owner_pilot set enabled=false where congregation_id=current_setting('test.a')::uuid;
select public.assert_true(cong_private.program_slot_warning(current_setting('test.a')::uuid,current_setting('test.m')::uuid,'part:4:assistant')='pair_review_required','revoked pilot pair review invalidated');
rollback to savepoint pilot_pair;
set role authenticated;

do $$ begin perform public.list_primary_program_week(current_setting('test.b')::uuid,current_setting('test.w')::date); raise exception 'pilot cross-scope'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.set_primary_program_authority(current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000002','student_helper',2,true); raise exception 'pilot grants official helper role'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000007',false);
do $$ begin perform public.list_primary_program_week(current_setting('test.a')::uuid,current_setting('test.w')::date); raise exception 'unrelated superadmin pilot'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
select set_config('test.jwt',jsonb_build_object('aal','aal1','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);
do $$ begin perform public.list_primary_program_week(current_setting('test.a')::uuid,current_setting('test.w')::date); raise exception 'pilot AAL1'; exception when insufficient_privilege then null; end $$;
select set_config('test.jwt',jsonb_build_object('aal','aal2','iat',extract(epoch from now()-interval '16 minutes')::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);
do $$ begin perform public.list_primary_program_week(current_setting('test.a')::uuid,current_setting('test.w')::date); raise exception 'pilot stale MFA JWT'; exception when insufficient_privilege then null; end $$;
select set_config('test.jwt',jsonb_build_object('aal','aal2','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);
reset role;
delete from auth.sessions where id='00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$ begin perform public.list_primary_program_week(current_setting('test.a')::uuid,current_setting('test.w')::date); raise exception 'pilot revoked session'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.read_primary_program_import(current_setting('test.a')::uuid,current_setting('test.i')::uuid); raise exception 'revoked session workbook read'; exception when insufficient_privilege then null; end $$;
reset role;
insert into auth.sessions values('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000001');
select set_config('test.pilotrev',(select revision::text from cong_private.duty_occurrences where id=current_setting('test.e')::uuid),false);
set role authenticated;
select set_config('test.pilotrev',public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.pilotrev')::integer,'role:opening_prayer','00000000-0000-0000-0000-000000000001',false,'manual_override')::text,false);
select set_config('test.pilotrev',public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.pilotrev')::integer,'review')::text,false);
reset role;
select public.assert_true((select review_authority_revision=-1 from cong_private.program_plans where occurrence_id=current_setting('test.e')::uuid),'pilot review stores distinct negative revision');
update cong_private.planner_owner_pilot set enabled=false where congregation_id=current_setting('test.a')::uuid;
set role authenticated;
do $$ begin perform public.list_primary_program_week(current_setting('test.a')::uuid,current_setting('test.w')::date); raise exception 'revoked pilot read'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
do $$ begin perform public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.pilotrev')::integer,'published'); raise exception 'revoked pilot review published'; exception when invalid_parameter_value then null; end $$;
reset role;
update cong_private.planner_owner_pilot set enabled=true,revision=2,expires_at=now()-interval '1 second' where congregation_id=current_setting('test.a')::uuid;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
do $$ begin perform public.list_primary_program_week(current_setting('test.a')::uuid,current_setting('test.w')::date); raise exception 'expired pilot read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.read_primary_program_import(current_setting('test.a')::uuid,current_setting('test.i')::uuid); raise exception 'expired pilot workbook read'; exception when insufficient_privilege then null; end $$;
reset role;
update cong_private.planner_owner_pilot set expires_at=now()+interval '1 day' where congregation_id=current_setting('test.a')::uuid;
set role authenticated;
do $$ begin perform public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.pilotrev')::integer,'published'); raise exception 'old pilot revision reused'; exception when invalid_parameter_value then null; end $$;
select set_config('test.pilotrev',public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.pilotrev')::integer,'review')::text,false);
select set_config('test.pilotrev',public.transition_primary_combined_meeting(current_setting('test.a')::uuid,current_setting('test.e')::uuid,current_setting('test.pilotrev')::integer,'published')::text,false);
reset role;
select public.assert_true(exists(select 1 from cong_private.program_events where occurrence_id=current_setting('test.e')::uuid and revision=current_setting('test.pilotrev')::integer and action='publish' and actor_id='00000000-0000-0000-0000-000000000001'),'pilot publish audited as actual owner');
select public.assert_true(not exists(select 1 from cong_private.program_authorities where member_id='00000000-0000-0000-0000-000000000001'),'no real appointment minted');
delete from public.admin_users where user_id='00000000-0000-0000-0000-000000000001';
set role authenticated;
do $$ begin perform public.list_primary_program_week(current_setting('test.a')::uuid,current_setting('test.w')::date); raise exception 'removed admin pilot'; exception when insufficient_privilege then null; end $$;
reset role;
rollback;

-- Automatic weekly preparation: no API-scope broadening, no assignments,
-- no publication, no past creation and no overwriting existing exceptions.
begin;
select set_config('test.auto',(current_setting('test.w')::date+14)::text,false);
select set_config('test.exception',(current_setting('test.w')::date+21)::text,false);
select set_config('test.past',(current_setting('test.w')::date-14)::text,false);
select set_config('test.future',(current_setting('test.w')::date+112)::text,false);
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
select set_config('test.jwt',jsonb_build_object('aal','aal2','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);
select public.assert_true(public.ensure_primary_program_week(current_setting('test.a')::uuid,current_setting('test.auto')::date)->>'preparation_status'='ready','authorized planner auto builds regular week');
select public.assert_true(jsonb_array_length(public.ensure_primary_program_week(current_setting('test.a')::uuid,current_setting('test.auto')::date)->'meetings')=2,'repeat is idempotent and both meetings exist');
reset role;
select public.assert_true((select count(*)=2 and bool_and(revision=2 and stage='draft' and published_revision is null) from cong_private.duty_occurrences where congregation_id=current_setting('test.a')::uuid and week_start=current_setting('test.auto')::date),'exactly two pristine draft occurrences and revisions');
select public.assert_true((select bool_and(o.meeting_at=case o.meeting_type when 'midweek' then (o.week_start+2+time '19:00') at time zone 'Asia/Manila' else (o.week_start+6+time '10:00') at time zone 'Asia/Manila' end) from cong_private.duty_occurrences o where congregation_id=current_setting('test.a')::uuid and week_start=current_setting('test.auto')::date),'exact configured weekday/time/timezone');
select public.assert_true((select count(*)=9 and bool_and(s.member_id is null and s.published_member_id is null) from cong_private.program_slots s join cong_private.duty_occurrences o on o.congregation_id=s.congregation_id and o.id=s.occurrence_id where o.congregation_id=current_setting('test.a')::uuid and o.week_start=current_setting('test.auto')::date),'fixed program slots saved blank');
select public.assert_true((select count(*)=2 from cong_private.program_events e join cong_private.duty_occurrences o on o.congregation_id=e.congregation_id and o.id=e.occurrence_id where o.week_start=current_setting('test.auto')::date and e.action='activate'),'activation ledger exactly once');
set role authenticated;
select public.assert_true(public.ensure_primary_program_week(current_setting('test.a')::uuid,current_setting('test.past')::date)->>'preparation_status'='outside_window','historical week not created');
select public.assert_true(public.ensure_primary_program_week(current_setting('test.a')::uuid,current_setting('test.future')::date)->>'preparation_status'='outside_window','unbounded future week not created');
select set_config('test.exception.id',public.generate_primary_duty_meeting(current_setting('test.a')::uuid,current_setting('test.exception')::date,'midweek')::text,false);
select public.set_primary_duty_exception(current_setting('test.a')::uuid,current_setting('test.exception.id')::uuid,1,'convention',null,true);
select public.assert_true(public.ensure_primary_program_week(current_setting('test.a')::uuid,current_setting('test.exception')::date)->>'preparation_status'='exception_review','cancelled or special week stays untouched');
reset role;
select public.assert_true((select count(*)=1 and bool_and(cancelled and revision=2) from cong_private.duty_occurrences where congregation_id=current_setting('test.a')::uuid and week_start=current_setting('test.exception')::date),'cancelled meeting not resurrected or sibling invented');
savepoint no_zone;
delete from cong_private.duty_settings where congregation_id=current_setting('test.a')::uuid;
set role authenticated;
select public.assert_true(public.ensure_primary_program_week(current_setting('test.a')::uuid,current_setting('test.auto')::date+14)->>'preparation_status'='timezone_required','unknown timezone never guessed');
reset role;
select public.assert_true(not exists(select 1 from cong_private.duty_occurrences where congregation_id=current_setting('test.a')::uuid and week_start=current_setting('test.auto')::date+14),'unknown timezone writes no occurrences');
rollback to savepoint no_zone;
set role authenticated;
do $$ begin perform public.ensure_primary_program_week(current_setting('test.b')::uuid,current_setting('test.auto')::date); raise exception 'cross-scope automatic preparation'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
do $$ begin perform public.ensure_primary_program_week(current_setting('test.a')::uuid,current_setting('test.auto')::date); raise exception 'helper automatic preparation'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
select set_config('test.jwt',jsonb_build_object('aal','aal1','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);
do $$ begin perform public.ensure_primary_program_week(current_setting('test.a')::uuid,current_setting('test.auto')::date); raise exception 'AAL1 automatic preparation'; exception when insufficient_privilege then null; end $$;

select set_config('test.jwt',jsonb_build_object('aal','aal2','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);
-- Existing differently imported midweek remains intact; remaining eligible
-- weeks receive unassigned parts; second run is a no-op.
select set_config('test.issue.batch',public.prepare_primary_workbook_issue(current_setting('test.a')::uuid,current_setting('test.i')::uuid)::text,false);
select public.assert_true(exists(select 1 from jsonb_array_elements(current_setting('test.issue.batch')::jsonb->'weeks') x where x->>'status'='saved'),'future blank workbook drafts saved');
select public.assert_true(exists(select 1 from jsonb_array_elements(current_setting('test.issue.batch')::jsonb->'weeks') x where x->>'status'='preserved'),'existing different import preserved');
select public.assert_true(not exists(select 1 from jsonb_array_elements(public.prepare_primary_workbook_issue(current_setting('test.a')::uuid,current_setting('test.i')::uuid)->'weeks') x where x->>'status'='saved'),'second issue preparation is idempotent');
reset role;
select public.assert_true((select import_id=current_setting('test.k')::uuid from cong_private.program_plans where congregation_id=current_setting('test.a')::uuid and occurrence_id=current_setting('test.m')::uuid),'existing different workbook unchanged');
select public.assert_true(not exists(select 1 from cong_private.program_slots s join cong_private.program_plans p on p.congregation_id=s.congregation_id and p.occurrence_id=s.occurrence_id join cong_private.duty_occurrences o on o.congregation_id=s.congregation_id and o.id=s.occurrence_id where s.congregation_id=current_setting('test.a')::uuid and p.import_id=current_setting('test.i')::uuid and s.slot_key like 'part:%' and (s.member_id is not null or s.published_member_id is not null or o.stage<>'draft')),'all newly attached workbook parts unassigned drafts');
set role authenticated;
do $$ begin perform public.prepare_primary_workbook_issue(current_setting('test.b')::uuid,current_setting('test.i')::uuid); raise exception 'cross-scope batch'; exception when insufficient_privilege then null; end $$;
reset role;
rollback;

-- Recurring schedule changes use current verified Elder auth and CAS, never
-- rewrite any existing generated occurrences or published rows.
begin;
select set_config('test.schedule.week',(current_setting('test.w')::date+14)::text,false);
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
select set_config('test.schedule.old',public.list_primary_recurring_schedule(current_setting('test.a')::uuid)::text,false);
select public.assert_true(current_setting('test.schedule.old')::jsonb->>'midweek_start'='19:00:00','reads existing canonical schedule');
select public.ensure_primary_program_week(current_setting('test.a')::uuid,current_setting('test.schedule.week')::date);
reset role;
select set_config('test.schedule.occurrences',(select jsonb_agg(to_jsonb(o) order by o.id)::text from cong_private.duty_occurrences o where o.congregation_id=current_setting('test.a')::uuid),false);
set role authenticated;
select set_config('test.schedule.new',public.save_primary_recurring_schedule(current_setting('test.a')::uuid,current_setting('test.schedule.old')::jsonb->>'revision',4,time '18:30',6,time '14:30',120,'Asia/Manila')::text,false);
select public.assert_true(current_setting('test.schedule.new')::jsonb->>'midweek_day'='4' and current_setting('test.schedule.new')::jsonb->>'weekend_day'='6' and current_setting('test.schedule.new')::jsonb->>'revision'<>current_setting('test.schedule.old')::jsonb->>'revision','save exact schedule with a new revision');
do $$ begin perform public.save_primary_recurring_schedule(current_setting('test.a')::uuid,current_setting('test.schedule.old')::jsonb->>'revision',3,time '19:00',0,time '10:00',105,'Asia/Manila'); raise exception 'stale schedule update'; exception when serialization_failure then null; end $$;
do $$ begin perform public.save_primary_recurring_schedule(current_setting('test.a')::uuid,current_setting('test.schedule.new')::jsonb->>'revision',6,time '18:30',6,time '14:30',120,'Asia/Manila'); raise exception 'invalid day allowed'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.save_primary_recurring_schedule(current_setting('test.a')::uuid,current_setting('test.schedule.new')::jsonb->>'revision',4,time '24:00',6,time '14:30',120,'Asia/Manila'); raise exception 'invalid time allowed'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.save_primary_recurring_schedule(current_setting('test.a')::uuid,current_setting('test.schedule.new')::jsonb->>'revision',4,time '18:30',6,time '14:30',241,'Asia/Manila'); raise exception 'invalid duration allowed'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.save_primary_recurring_schedule(current_setting('test.a')::uuid,current_setting('test.schedule.new')::jsonb->>'revision',4,time '18:30',6,time '14:30',120,'Not/AZone'); raise exception 'invalid zone allowed'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.save_primary_recurring_schedule(current_setting('test.a')::uuid,current_setting('test.schedule.new')::jsonb->>'revision',4,time '18:30',6,time '14:30',120,'UTC'); raise exception 'configured zone silently changed'; exception when serialization_failure then null; end $$;
select public.assert_true(public.save_primary_recurring_schedule(current_setting('test.a')::uuid,current_setting('test.schedule.new')::jsonb->>'revision',4,time '18:30',6,time '14:30',120,'Asia/Manila')->>'revision'=current_setting('test.schedule.new')::jsonb->>'revision','no-op save retains revision');
reset role;
select public.assert_true((select jsonb_agg(to_jsonb(o) order by o.id)::text from cong_private.duty_occurrences o where o.congregation_id=current_setting('test.a')::uuid)=current_setting('test.schedule.occurrences'),'all existing meetings unchanged byte-for-byte');
set role authenticated;
select public.ensure_primary_program_week(current_setting('test.a')::uuid,current_setting('test.schedule.week')::date+7);
reset role;
select public.assert_true((select count(*)=2 and bool_and(o.meeting_at=case o.meeting_type when 'midweek' then (o.week_start+3+time '18:30') at time zone 'Asia/Manila' else (o.week_start+5+time '14:30') at time zone 'Asia/Manila' end and o.end_at=o.meeting_at+interval '120 minutes') from cong_private.duty_occurrences o where o.congregation_id=current_setting('test.a')::uuid and o.week_start=current_setting('test.schedule.week')::date+7),'new drafts pick up saved day, time, duration');
set role authenticated;
do $$ begin perform public.list_primary_recurring_schedule(current_setting('test.b')::uuid); raise exception 'cross congregation read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.save_primary_recurring_schedule(current_setting('test.b')::uuid,current_setting('test.schedule.new')::jsonb->>'revision',4,time '18:30',6,time '14:30',120,'Asia/Manila'); raise exception 'cross congregation save'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
do $$ begin perform public.save_primary_recurring_schedule(current_setting('test.a')::uuid,current_setting('test.schedule.new')::jsonb->>'revision',4,time '18:30',6,time '14:30',120,'Asia/Manila'); raise exception 'helper save'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
select set_config('test.jwt', jsonb_build_object('aal','aal1','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);
do $$ begin perform public.save_primary_recurring_schedule(current_setting('test.a')::uuid,current_setting('test.schedule.new')::jsonb->>'revision',4,time '18:30',6,time '14:30',120,'Asia/Manila'); raise exception 'AAL1 save'; exception when insufficient_privilege then null; end $$;
reset role;
rollback;

-- A legacy schedule update and first timezone configuration also participate
-- in the observed-state fingerprint; no hidden timezone guess.
begin;
select set_config('test.jwt', jsonb_build_object('aal','aal2','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);
delete from cong_private.duty_settings where congregation_id=current_setting('test.a')::uuid;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
select set_config('test.schedule.nozone',public.list_primary_recurring_schedule(current_setting('test.a')::uuid)::text,false);
select public.assert_true(current_setting('test.schedule.nozone')::jsonb->>'timezone' is null and current_setting('test.schedule.nozone')::jsonb->>'suggested_timezone' is null,'unknown timezone stays unknown');
reset role;
update public.congregations set midweek_start=time '18:45' where id=current_setting('test.a')::uuid;
set role authenticated;
do $$ begin perform public.save_primary_recurring_schedule(current_setting('test.a')::uuid,current_setting('test.schedule.nozone')::jsonb->>'revision',4,time '18:30',6,time '14:30',120,'Asia/Manila'); raise exception 'stale legacy change'; exception when serialization_failure then null; end $$;
select set_config('test.schedule.nozone',public.list_primary_recurring_schedule(current_setting('test.a')::uuid)::text,false);
select public.assert_true(public.save_primary_recurring_schedule(current_setting('test.a')::uuid,current_setting('test.schedule.nozone')::jsonb->>'revision',4,time '18:30',6,time '14:30',120,'Asia/Manila')->>'timezone'='Asia/Manila','explicit first zone saved along with schedule');
do $$ begin perform cong_private.primary_recurring_schedule_snapshot(current_setting('test.a')::uuid); raise exception 'private projection exposed'; exception when insufficient_privilege then null; end $$;
reset role;
rollback;

-- Manual part editor: no production rows, preserve stable slots and role gates.
begin;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000013',false);
select set_config('test.editor.week',(date_trunc('week',now() at time zone 'Asia/Manila')::date+42)::text,false);
select public.ensure_primary_program_week(current_setting('test.a')::uuid,current_setting('test.editor.week')::date);
reset role;
select set_config('test.editor.mid',(select id::text from cong_private.duty_occurrences where congregation_id=current_setting('test.a')::uuid and week_start=current_setting('test.editor.week')::date and meeting_type='midweek'),false);
select set_config('test.editor.end',(select id::text from cong_private.duty_occurrences where congregation_id=current_setting('test.a')::uuid and week_start=current_setting('test.editor.week')::date and meeting_type='weekend'),false);
set role authenticated;
select public.assert_true(public.edit_primary_program_parts(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,2,'add','living',null,'Custom announcement','presenter',5,null,'00000000-0000-0000-0000-00000000e001')=3,'add custom part');
select public.assert_true(public.edit_primary_program_parts(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,2,'add','living',null,'Custom announcement','presenter',5,null,'00000000-0000-0000-0000-00000000e001')=3,'same request returns exact receipt');
do $$ begin perform public.edit_primary_program_parts(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,2,'add','living',null,'Different request','presenter',5,null,'00000000-0000-0000-0000-00000000e001');raise exception 'mismatched receipt accepted';exception when serialization_failure then null;end $$;
select public.assert_true(public.edit_primary_program_parts(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,3,'add','living',null,'Second part','presenter',5)=4,'second custom part');
select public.assert_true(public.set_primary_program_eligibility(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,4,'part:1000:presenter',1,'00000000-0000-0000-0000-000000000001',0,true)=5,'approve presenter');
select public.assert_true(public.assign_primary_program_slot(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,5,'part:1000:presenter','00000000-0000-0000-0000-000000000001',false,'manual_override')=6,'assign custom presenter');
select public.assert_true(public.edit_primary_program_parts(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,6,'rename',null,1000,'Renamed announcement')=7,'name only edit');
select public.assert_true(public.edit_primary_program_parts(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,7,'reorder','living',null,null,null,null,array[1001,1000])=8,'reorder exact section');
select public.assert_true(public.edit_primary_program_parts(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,8,'reorder','living',null,null,null,null,array[1001,1000])=8,'reorder idempotent');
do $$ begin perform public.edit_primary_program_parts(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,7,'rename',null,1000,'Stale');raise exception 'stale edit accepted';exception when serialization_failure then null;end $$;
do $$ begin perform public.edit_primary_program_parts(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,8,'reorder','living',null,null,null,null,array[1000,1000]);raise exception 'duplicate order accepted';exception when invalid_parameter_value then null;end $$;
do $$ begin perform public.edit_primary_program_parts(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,8,'add','living',null,'Bad role','student',5);raise exception 'invalid role accepted';exception when invalid_parameter_value then null;end $$;
select public.assert_true(public.edit_primary_program_parts(current_setting('test.a')::uuid,current_setting('test.editor.end')::uuid,2,'add','watchtower',null,'Weekend custom','presenter',5)=3,'weekend custom');
select public.assert_true(public.apply_primary_program_import(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,8,null,current_setting('test.i')::uuid)=9,'workbook import with custom parts');

reset role;
select public.assert_true((select definition->>'title'='Renamed announcement' and definition->>'displayOrder'='2' and definition_revision=1 and member_id='00000000-0000-0000-0000-000000000001'::uuid and published_definition is null from cong_private.program_slots where congregation_id=current_setting('test.a')::uuid and occurrence_id=current_setting('test.editor.mid')::uuid and slot_key='part:1000:presenter'),'stable identity and no publication');
set role authenticated;
do $$ begin perform public.edit_primary_program_parts(current_setting('test.b')::uuid,current_setting('test.editor.mid')::uuid,8,'rename',null,1000,'Cross-scope');raise exception 'cross scope accepted';exception when insufficient_privilege then null;end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000004',false);
do $$ begin perform public.edit_primary_program_parts(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,8,'rename',null,1000,'Guest change');raise exception 'guest accepted';exception when insufficient_privilege then null;end $$;
reset role;
set role anon;
do $$ begin perform public.edit_primary_program_parts(current_setting('test.a')::uuid,current_setting('test.editor.mid')::uuid,8,'rename',null,1000,'Anonymous change');raise exception 'anon accepted';exception when insufficient_privilege then null;end $$;
reset role;
rollback;
