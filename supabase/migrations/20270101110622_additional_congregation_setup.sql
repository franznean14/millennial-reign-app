-- Stage 2A: provision an additional verified unit without transferring the
-- primary profile or changing any existing shared data policy. Full workspace
-- switching remains disabled until each data and offline surface is scoped.
create table cong_private.creation_owner (
  singleton boolean primary key default true check (singleton),
  user_id uuid not null unique references auth.users(id) on delete cascade
);
alter table cong_private.creation_owner enable row level security;
revoke all on cong_private.creation_owner from public, anon, authenticated;
-- This immutable Auth UUID was confirmed against the sole existing protected
-- superadmin and a confirmed, non-anonymous account on the production project.
-- Other environments start closed; a synthetic test explicitly seeds its owner.
insert into cong_private.creation_owner(user_id)
select a.user_id from public.admin_users a join auth.users u on u.id=a.user_id
where a.user_id='907e7b23-3a10-4483-8f26-c36a2c8a27ac'::uuid
  and u.email_confirmed_at is not null and u.is_anonymous is not true;

alter table cong_private.setup_grants add column retained_workspace_id uuid;
create table cong_private.additional_memberships (
  account_id uuid not null references auth.users(id) on delete cascade,
  congregation_id uuid not null references public.congregations(id),
  setup_grant_id uuid not null unique references cong_private.setup_grants(id),
  created_at timestamptz not null default statement_timestamp(),
  primary key(account_id,congregation_id)
);
alter table cong_private.additional_memberships enable row level security;
revoke all on cong_private.additional_memberships from public, anon, authenticated;

create or replace function cong_private.can_issue_setup_grants()
returns boolean language sql stable security definer set search_path = '' as $$
  select cong_private.setup_actor_verified()
    and exists (select 1 from public.admin_users a join cong_private.creation_owner o on o.user_id=a.user_id where a.user_id=auth.uid())
$$;

create or replace function cong_private.my_setup_grants()
returns table(id uuid, congregation_name text, congregation_address text, expires_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select g.id, g.congregation_name, g.congregation_address, g.expires_at
  from cong_private.setup_grants g
  join public.admin_users a on g.issued_by = a.user_id
  join cong_private.creation_owner o on o.user_id=g.issued_by
  join public.profiles p on g.recipient = p.id
  where cong_private.setup_actor_verified()
    and g.recipient = auth.uid() and p.congregation_id is null and g.retained_workspace_id is null
    and g.revoked_at is null and g.redeemed_at is null and g.expires_at > statement_timestamp()
  order by g.issued_at, g.id
$$;

create or replace function cong_private.accept_setup_grant(grant_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare actor uuid := auth.uid(); g cong_private.setup_grants; active_workspace uuid; current_privileges text[]; created_id uuid;
begin
  if not coalesce(cong_private.setup_actor_verified(), false) then
    raise exception 'congregation_setup_forbidden' using errcode = '42501';
  end if;

  select p.congregation_id, p.privileges into active_workspace, current_privileges
    from public.profiles p where p.id = actor for update;
  if not found then raise exception 'congregation_setup_unavailable'; end if;
  select * into g from cong_private.setup_grants where id = grant_id and recipient = actor and retained_workspace_id is null for update;
  if not found then raise exception 'congregation_setup_unavailable'; end if;
  if g.redeemed_at is not null then
    if active_workspace = g.congregation_id then return g.congregation_id; end if;
    raise exception 'congregation_setup_unavailable';
  end if;
  if g.revoked_at is not null or g.expires_at <= clock_timestamp() then
    raise exception 'congregation_setup_unavailable';
  end if;
  perform 1 from public.admin_users a join cong_private.creation_owner o on o.user_id=a.user_id where a.user_id = g.issued_by for key share of a, o;
  if not found then raise exception 'congregation_setup_unavailable'; end if;
  if active_workspace is not null then raise exception 'congregation_setup_existing_membership'; end if;
  if not (coalesce(current_privileges, '{}'::text[]) <@ array['Regular Pioneer', 'Auxiliary Pioneer']::text[]) then
    raise exception 'congregation_setup_existing_privileges';
  end if;

  -- Serialize case-insensitive name comparison with other approved creates and existing edits.
  lock table public.congregations in share row exclusive mode;
  if exists (select 1 from public.congregations c where lower(trim(c.name)) = lower(g.congregation_name)) then
    raise exception 'congregation_setup_duplicate_name';
  end if;
  insert into public.congregations (
    name, address, midweek_day, midweek_start, weekend_day, weekend_start, business_witnessing_enabled
  ) values (
    g.congregation_name, g.congregation_address, g.midweek_day, g.midweek_start, g.weekend_day, g.weekend_start, false
  ) returning id into created_id;

  -- Use the existing profile-assignment trigger's trusted path. Never grant Elder or platform admin.
  perform set_config('app.allow_profile_congregation_update', '1', true);
  update public.profiles set congregation_id = created_id, group_name = null, is_congregation_guest = false,
    updated_at = statement_timestamp() where id = actor and congregation_id is null;
  if not found then raise exception 'congregation_setup_existing_membership'; end if;
  perform set_config('app.allow_profile_congregation_update', '0', true);

  update cong_private.setup_grants set redeemed_at = clock_timestamp(), congregation_id = created_id where id = g.id;
  return created_id;
end $$;

create function cong_private.issue_additional_setup_grant(
  recipient_email text, unit_name text, unit_address text, verification_ref text,
  midweek_day smallint, midweek_start time, weekend_day smallint, weekend_start time
) returns uuid language plpgsql security definer set search_path = '' as $$
declare target uuid; grant_id uuid; previous_workspace uuid;
begin
  if not cong_private.can_issue_setup_grants() then
    raise exception 'congregation_setup_forbidden' using errcode = '42501';
  end if;
  if recipient_email is null or length(recipient_email) > 254
     or length(trim(unit_name)) not between 2 and 120
     or length(trim(unit_address)) not between 3 and 240
     or length(trim(verification_ref)) not between 3 and 500 then
    raise exception 'congregation_setup_invalid';
  end if;

  -- The existing profile is the serialization point for both issue and accept.
  begin
    select p.id, p.congregation_id into strict target, previous_workspace
      from public.profiles p join auth.users u on u.id = p.id
      where lower(u.email) = lower(trim(recipient_email)) and u.email_confirmed_at is not null
        and u.is_anonymous is not true
      for update of p;
  exception when no_data_found or too_many_rows then
    raise exception 'congregation_setup_account_not_found';
  end;
  if previous_workspace is null or not exists(select 1 from public.congregations where id=previous_workspace)
     or exists(select 1 from public.profiles where id=target and is_congregation_guest) then
    raise exception 'congregation_setup_existing_membership_required';
  end if;
  if exists (select 1 from public.congregations c where lower(trim(c.name)) = lower(trim(unit_name))) then
    raise exception 'congregation_setup_duplicate_name';
  end if;
  if exists (select 1 from cong_private.setup_grants g
    where g.recipient = target and g.revoked_at is null and g.redeemed_at is null
      and g.expires_at > statement_timestamp()) then
    raise exception 'congregation_setup_already_pending';
  end if;
  insert into cong_private.setup_grants (
    recipient, issued_by, congregation_name, congregation_address, verification_reference,
    midweek_day, midweek_start, weekend_day, weekend_start, retained_workspace_id
  ) values (
    target, auth.uid(), trim(unit_name), trim(unit_address), trim(verification_ref),
    midweek_day, midweek_start, weekend_day, weekend_start, previous_workspace
  ) returning id into grant_id;
  return grant_id;
end $$;


create function cong_private.my_additional_setup_grants()
returns table(id uuid, congregation_name text, congregation_address text, expires_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select g.id,g.congregation_name,g.congregation_address,g.expires_at
    from cong_private.setup_grants g
    join public.admin_users a on a.user_id=g.issued_by
    join cong_private.creation_owner o on o.user_id=g.issued_by
    join public.profiles p on p.id=g.recipient
    join public.congregations c on c.id=p.congregation_id
    where cong_private.setup_actor_verified() and g.recipient=auth.uid()
      and not p.is_congregation_guest and g.retained_workspace_id=p.congregation_id
      and g.revoked_at is null and g.redeemed_at is null and g.expires_at>statement_timestamp()
    order by g.issued_at,g.id
$$;

create function cong_private.accept_additional_setup_grant(grant_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare actor uuid := auth.uid(); g cong_private.setup_grants; active_workspace uuid; guest boolean; created_id uuid;
begin
  if not coalesce(cong_private.setup_actor_verified(),false) then
    raise exception 'congregation_setup_forbidden' using errcode='42501';
  end if;
  select congregation_id,is_congregation_guest into active_workspace,guest
    from public.profiles where id=actor for update;
  if not found or active_workspace is null or guest then raise exception 'congregation_setup_unavailable'; end if;
  select * into g from cong_private.setup_grants
    where id=grant_id and recipient=actor and retained_workspace_id is not null for update;
  if not found or g.retained_workspace_id is distinct from active_workspace then
    raise exception 'congregation_setup_unavailable';
  end if;
  if g.redeemed_at is not null then
    if exists(select 1 from cong_private.additional_memberships m
      where m.account_id=actor and m.congregation_id=g.congregation_id and m.setup_grant_id=g.id) then
      return g.congregation_id;
    end if;
    raise exception 'congregation_setup_unavailable';
  end if;
  if g.revoked_at is not null or g.expires_at<=clock_timestamp() then
    raise exception 'congregation_setup_unavailable';
  end if;
  perform 1 from public.admin_users a join cong_private.creation_owner o on o.user_id=a.user_id
    where a.user_id=g.issued_by for key share of a,o;
  if not found then raise exception 'congregation_setup_unavailable'; end if;
  lock table public.congregations in share row exclusive mode;
  if not exists(select 1 from public.congregations where id=active_workspace) then raise exception 'congregation_setup_unavailable'; end if;
  if exists(select 1 from public.congregations c where lower(trim(c.name))=lower(g.congregation_name)) then
    raise exception 'congregation_setup_duplicate_name';
  end if;
  insert into public.congregations(name,address,midweek_day,midweek_start,weekend_day,weekend_start,business_witnessing_enabled)
    values(g.congregation_name,g.congregation_address,g.midweek_day,g.midweek_start,g.weekend_day,g.weekend_start,false)
    returning id into created_id;
  insert into cong_private.additional_memberships(account_id,congregation_id,setup_grant_id)
    values(actor,created_id,g.id);
  update cong_private.setup_grants set redeemed_at=clock_timestamp(),congregation_id=created_id where id=g.id;
  -- No UPDATE of profiles, previous membership, roles, group, or old records.
  return created_id;
end $$;

-- Deliberately exposes only this account's new congregation setup metadata.
-- Never uses the secondary membership to authorize ordinary workspace queries.
create function cong_private.my_additional_congregations()
returns table(id uuid, congregation_name text, congregation_address text)
language sql stable security definer set search_path = '' as $$
  select c.id,c.name,c.address from cong_private.additional_memberships m
    join public.congregations c on c.id=m.congregation_id
    where cong_private.setup_actor_verified() and m.account_id=auth.uid()
    order by c.name,c.id
$$;

create function public.issue_additional_congregation_setup_grant(
  recipient_email text, unit_name text, unit_address text, verification_ref text,
  midweek_day smallint, midweek_start time, weekend_day smallint, weekend_start time
) returns uuid language sql security invoker set search_path = '' as $$
  select cong_private.issue_additional_setup_grant(recipient_email,unit_name,unit_address,verification_ref,
    midweek_day,midweek_start,weekend_day,weekend_start)
$$;
create function public.list_my_additional_congregation_setup_grants()
returns table(id uuid, congregation_name text, congregation_address text, expires_at timestamptz)
language sql stable security invoker set search_path = '' as $$ select * from cong_private.my_additional_setup_grants() $$;
create function public.accept_additional_congregation_setup_grant(grant_id uuid)
returns uuid language sql security invoker set search_path = '' as $$ select cong_private.accept_additional_setup_grant(grant_id) $$;
create function public.list_my_additional_congregations()
returns table(id uuid, congregation_name text, congregation_address text)
language sql stable security invoker set search_path = '' as $$ select * from cong_private.my_additional_congregations() $$;

revoke execute on function
  cong_private.issue_additional_setup_grant(text,text,text,text,smallint,time,smallint,time),
  cong_private.my_additional_setup_grants(),cong_private.accept_additional_setup_grant(uuid),cong_private.my_additional_congregations(),
  public.issue_additional_congregation_setup_grant(text,text,text,text,smallint,time,smallint,time),
  public.list_my_additional_congregation_setup_grants(),public.accept_additional_congregation_setup_grant(uuid),public.list_my_additional_congregations()
from public,anon,authenticated;
grant execute on function
  cong_private.issue_additional_setup_grant(text,text,text,text,smallint,time,smallint,time),
  cong_private.my_additional_setup_grants(),cong_private.accept_additional_setup_grant(uuid),cong_private.my_additional_congregations(),
  public.issue_additional_congregation_setup_grant(text,text,text,text,smallint,time,smallint,time),
  public.list_my_additional_congregation_setup_grants(),public.accept_additional_congregation_setup_grant(uuid),public.list_my_additional_congregations()
to authenticated;
