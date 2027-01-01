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
-- Conditional simulation of the historical restore schema INSERT policy
-- with table INSERT access. Actual live metadata must be checked separately.
create policy "Profiles: Insert own" on public.profiles for insert with check(id=auth.uid());
grant insert on public.profiles to authenticated,anon;
insert into auth.users(id,email,email_confirmed_at,is_anonymous)
select lpad(i::text,32,'0')::uuid,'p'||i||'@example.test',now(),false from generate_series(1,9) i;
insert into public.congregations(id,name,address,midweek_day,midweek_start,weekend_day,weekend_start)
values ('00000000-0000-0000-0000-000000000010','Primary A','Fixture',3,'19:00',0,'10:00'),
 ('00000000-0000-0000-0000-000000000020','Primary B','Fixture',3,'19:00',0,'10:00');
insert into public.profiles(id,first_name,congregation_id,privileges)
values ('00000000-0000-0000-0000-000000000001','Ordinary','00000000-0000-0000-0000-000000000010',array['Regular Pioneer']),
 ('00000000-0000-0000-0000-000000000002','Elder','00000000-0000-0000-0000-000000000010',array['Elder']),
 ('00000000-0000-0000-0000-000000000006','Platform admin','00000000-0000-0000-0000-000000000010',array[]::text[]);
insert into public.admin_users values ('00000000-0000-0000-0000-000000000006');
update public.profiles set role='superadmin' where id='00000000-0000-0000-0000-000000000006';

-- Before patch: orphan direct INSERT meets the historical policy while
-- fabricating congregation/elder/admin profile state. No production claim.
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
insert into public.profiles(id,congregation_id,privileges,role)
values (auth.uid(),'00000000-0000-0000-0000-000000000010',array['Elder'],'admin');
select public.assert_true((select congregation_id='00000000-0000-0000-0000-000000000010'
 and privileges @> array['Elder'] and role='admin' from public.profiles where id=auth.uid()),'conditional legacy orphan escalation reproduced');
reset role;
select set_config('test.uid','',false);
delete from public.profiles where id='00000000-0000-0000-0000-000000000003';

\ir ../supabase/migrations/20270101131005_profile_insert_scope_guard.sql
set role anon;
do $$ begin insert into public.profiles(id) values('00000000-0000-0000-0000-000000000004');
 raise exception 'anonymous insert allowed'; exception when insufficient_privilege then null; end $$;
reset role;
set role authenticated;
do $$ begin insert into public.profiles(id) values('00000000-0000-0000-0000-000000000004');
 raise exception 'null UID client insert allowed'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
do $$ begin insert into public.profiles(id) values('00000000-0000-0000-0000-000000000004');
 raise exception 'cross identity insert allowed'; exception when insufficient_privilege then null; end $$;
do $$ begin insert into public.profiles(id,congregation_id,privileges,role)
 values(auth.uid(),'00000000-0000-0000-0000-000000000010',array['Elder'],'admin');
 raise exception 'orphan escalation allowed'; exception when insufficient_privilege then null; end $$;
do $$ begin insert into public.profiles(id,congregation_id,privileges,role)
 values(auth.uid(),'00000000-0000-0000-0000-000000000020',array['Elder'],'user')
 on conflict(id) do update set congregation_id=excluded.congregation_id,privileges=excluded.privileges;
 raise exception 'orphan upsert bypass allowed'; exception when insufficient_privilege then null; end $$;
do $$ begin insert into public.profiles(id,privileges) values(auth.uid(),array['Ministerial Servant']);
 raise exception 'orphan ministry privilege allowed'; exception when insufficient_privilege then null; end $$;
do $$ begin insert into public.profiles(id,role) values(auth.uid(),'superadmin');
 raise exception 'orphan role allowed'; exception when insufficient_privilege then null; end $$;
do $$ begin insert into public.profiles(id,is_congregation_guest) values(auth.uid(),true);
 raise exception 'orphan guest allowed'; exception when insufficient_privilege then null; end $$;
do $$ begin insert into public.profiles(id,group_name) values(auth.uid(),'Invented group');
 raise exception 'orphan group allowed'; exception when insufficient_privilege then null; end $$;
-- Legitimate recovery: no primary, no congregation-management privileges.
insert into public.profiles(id,first_name,privileges) values(auth.uid(),'Recovered',array['Auxiliary Pioneer']);
select public.assert_true((select congregation_id is null and role='user' and is_congregation_guest is false
 and privileges=array['Auxiliary Pioneer'] from public.profiles where id=auth.uid()),'safe orphan recovery');
do $$ begin update public.profiles set congregation_id='00000000-0000-0000-0000-000000000010',privileges=array['Elder'] where id=auth.uid();
 raise exception 'recovered profile can self-assign'; exception when others then if sqlerrm <> 'congregation assignment cannot be changed from profile' then raise;end if;end $$;

-- Existing offline profile upsert with its reviewed scope stays compatible.
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
insert into public.profiles(id,first_name,congregation_id,privileges,role)
values (auth.uid(),'Renamed','00000000-0000-0000-0000-000000000010',array['Regular Pioneer'],'user')
on conflict(id) do update set first_name=excluded.first_name,congregation_id=excluded.congregation_id,privileges=excluded.privileges,role=excluded.role;
select public.assert_true((select first_name='Renamed' and congregation_id='00000000-0000-0000-0000-000000000010' from public.profiles where id=auth.uid()),'legitimate existing publisher upsert preserved');
do $$ begin insert into public.profiles(id,congregation_id,privileges) values(auth.uid(),'00000000-0000-0000-0000-000000000020',array['Elder'])
 on conflict(id) do update set congregation_id=excluded.congregation_id,privileges=excluded.privileges;
 raise exception 'existing upsert self-transfer allowed'; exception when others then if sqlerrm<>'congregation assignment cannot be changed from profile' then raise;end if;end $$;
do $$ begin insert into public.profiles(id,congregation_id,privileges) values(auth.uid(),'00000000-0000-0000-0000-000000000010',array['Elder'])
 on conflict(id) do update set privileges=excluded.privileges;
 raise exception 'existing upsert self-promote allowed'; exception when others then if sqlerrm<>'Only elders may change congregation privileges' then raise;end if;end $$;

select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
insert into public.profiles(id,congregation_id,privileges,first_name)
values (auth.uid(),'00000000-0000-0000-0000-000000000010',array['Elder','Regular Pioneer'],'Elder renamed')
on conflict(id) do update set first_name=excluded.first_name,privileges=excluded.privileges;
select public.assert_true((select first_name='Elder renamed' and privileges @> array['Elder','Regular Pioneer'] from public.profiles where id=auth.uid()),'existing legitimate elder upsert preserved');

-- Existing trusted platform admin RLS path still provisions a profile.
select set_config('test.uid','00000000-0000-0000-0000-000000000006',false);
insert into public.profiles(id,congregation_id,privileges)
values('00000000-0000-0000-0000-000000000005','00000000-0000-0000-0000-000000000020',array['Elder']);
select public.assert_true((select congregation_id='00000000-0000-0000-0000-000000000020' from public.profiles where id='00000000-0000-0000-0000-000000000005'),'incumbent admin pathway preserved');
reset role;
select set_config('test.uid','',false);
-- Exercise the exact live repo handle_new_user function/trigger from the
-- base migration, extracted by the runner rather than a stand-in.
alter table auth.users add column raw_user_meta_data jsonb;
alter table public.profiles add column middle_name text;
alter table public.profiles add column date_of_birth date;
alter table public.profiles add column avatar_url text;
\i :handle_new_user_sql
create role synthetic_auth_admin;
grant usage on schema auth to synthetic_auth_admin;
grant insert on auth.users to synthetic_auth_admin;
set role synthetic_auth_admin;
insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data)
values('00000000-0000-0000-0000-000000000011','new@example.test',now(),
 '{"given_name":"Signup","family_name":"Fixture","picture":"https://lh3.googleusercontent.com/a/synthetic","role":"superadmin","congregation_id":"00000000-0000-0000-0000-000000000020","privileges":["Elder"]}');
reset role;
select public.assert_true((select congregation_id is null and privileges='{}'::text[] and role='user'
 and first_name='Signup' and last_name='Fixture' and avatar_url='https://lh3.googleusercontent.com/a/synthetic'
 from public.profiles where id='00000000-0000-0000-0000-000000000011'),'actual signup trigger ignores forged metadata and preserves safe defaults');
-- A separate confirmed existing profile is used for deterministic race:
-- deletion begins before upsert; the guard must not recreate with authority.
insert into public.profiles(id,congregation_id,privileges)
values('00000000-0000-0000-0000-000000000009','00000000-0000-0000-0000-000000000010',array['Regular Pioneer']);
