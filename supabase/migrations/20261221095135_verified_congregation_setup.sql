-- Provision a verified congregation and its first membership atomically.
-- No backfill, existing membership transfer, elder grant, hosted group or live pilot activation.
create schema if not exists cong_private;
revoke all on schema cong_private from public, anon, authenticated;
grant usage on schema cong_private to authenticated;

create table cong_private.setup_grants (
  id uuid primary key default gen_random_uuid(),
  recipient uuid not null references auth.users(id) on delete cascade,
  issued_by uuid not null references auth.users(id),
  congregation_name text not null check (length(congregation_name) between 2 and 120),
  congregation_address text not null check (length(congregation_address) between 3 and 240),
  verification_reference text not null check (length(verification_reference) between 3 and 500),
  midweek_day smallint not null check (midweek_day between 1 and 5),
  midweek_start time not null,
  weekend_day smallint not null check (weekend_day in (0,6)),
  weekend_start time not null,
  issued_at timestamptz not null default statement_timestamp(),
  expires_at timestamptz not null default (statement_timestamp() + interval '7 days'),
  revoked_at timestamptz,
  revoked_by uuid references auth.users(id),
  redeemed_at timestamptz,
  congregation_id uuid references public.congregations(id),
  check ((revoked_at is null) = (revoked_by is null)),
  check ((redeemed_at is null) = (congregation_id is null)),
  check (revoked_at is null or redeemed_at is null)
);
alter table cong_private.setup_grants enable row level security;
revoke all on cong_private.setup_grants from public, anon, authenticated;

-- The old client insert has no verified unit, grant or atomic membership. Keep existing update policies.
revoke insert on public.congregations from public, anon, authenticated;

-- Match the existing signed-in MFA contract at the server boundary. An enrolled
-- verified factor cannot be bypassed by a direct REST call using an AAL1 token.
create function cong_private.setup_actor_verified()
returns boolean language sql stable security definer set search_path = '' as $$
  select auth.uid() is not null
    and not coalesce((auth.jwt()->>'is_anonymous')::boolean, false)
    and exists (select 1 from auth.users u where u.id = auth.uid()
      and u.email_confirmed_at is not null and u.is_anonymous is not true)
    and coalesce(auth.jwt()->>'aal', 'aal1') in ('aal1', 'aal2')
    and (coalesce(auth.jwt()->>'aal', 'aal1') = 'aal2' or not exists (
      select 1 from auth.mfa_factors f where f.user_id = auth.uid() and f.status = 'verified'
    ))
$$;

create function cong_private.can_issue_setup_grants()
returns boolean language sql stable security definer set search_path = '' as $$
  select cong_private.setup_actor_verified()
    and exists (select 1 from public.admin_users where user_id = auth.uid())
$$;

create function cong_private.issue_setup_grant(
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
  if previous_workspace is not null then raise exception 'congregation_setup_existing_membership'; end if;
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
    midweek_day, midweek_start, weekend_day, weekend_start
  ) values (
    target, auth.uid(), trim(unit_name), trim(unit_address), trim(verification_ref),
    midweek_day, midweek_start, weekend_day, weekend_start
  ) returning id into grant_id;
  return grant_id;
end $$;

create function cong_private.my_setup_grants()
returns table(id uuid, congregation_name text, congregation_address text, expires_at timestamptz)
language sql stable security definer set search_path = '' as $$
  select g.id, g.congregation_name, g.congregation_address, g.expires_at
  from cong_private.setup_grants g
  join public.admin_users a on g.issued_by = a.user_id
  join public.profiles p on g.recipient = p.id
  where cong_private.setup_actor_verified()
    and g.recipient = auth.uid() and p.congregation_id is null
    and g.revoked_at is null and g.redeemed_at is null and g.expires_at > statement_timestamp()
  order by g.issued_at, g.id
$$;

create function cong_private.pending_setup_grants()
returns table(id uuid, congregation_name text, recipient_email text, expires_at timestamptz)
language plpgsql stable security definer set search_path = '' as $$
begin
  if not cong_private.can_issue_setup_grants() then
    raise exception 'congregation_setup_forbidden' using errcode = '42501';
  end if;
  return query select g.id, g.congregation_name, u.email::text, g.expires_at
    from cong_private.setup_grants g join auth.users u on u.id = g.recipient
    where g.revoked_at is null and g.redeemed_at is null and g.expires_at > statement_timestamp()
    order by g.issued_at desc limit 100;
end $$;

create function cong_private.revoke_setup_grant(grant_id uuid)
returns boolean language plpgsql security definer set search_path = '' as $$
begin
  if not cong_private.can_issue_setup_grants() then
    raise exception 'congregation_setup_forbidden' using errcode = '42501';
  end if;
  update cong_private.setup_grants g set revoked_at = statement_timestamp(), revoked_by = auth.uid()
    where g.id = grant_id and g.redeemed_at is null and g.revoked_at is null;
  return found;
end $$;

create function cong_private.accept_setup_grant(grant_id uuid)
returns uuid language plpgsql security definer set search_path = '' as $$
declare actor uuid := auth.uid(); g cong_private.setup_grants; active_workspace uuid; current_privileges text[]; created_id uuid;
begin
  if not coalesce(cong_private.setup_actor_verified(), false) then
    raise exception 'congregation_setup_forbidden' using errcode = '42501';
  end if;

  select p.congregation_id, p.privileges into active_workspace, current_privileges
    from public.profiles p where p.id = actor for update;
  if not found then raise exception 'congregation_setup_unavailable'; end if;
  select * into g from cong_private.setup_grants where id = grant_id and recipient = actor for update;
  if not found then raise exception 'congregation_setup_unavailable'; end if;
  if g.redeemed_at is not null then
    if active_workspace = g.congregation_id then return g.congregation_id; end if;
    raise exception 'congregation_setup_unavailable';
  end if;
  if g.revoked_at is not null or g.expires_at <= clock_timestamp() then
    raise exception 'congregation_setup_unavailable';
  end if;
  perform 1 from public.admin_users a where a.user_id = g.issued_by for key share;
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

-- A scoped setup manager can edit only their own newly provisioned congregation while still assigned to it.
create function cong_private.is_setup_manager(workspace_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select cong_private.setup_actor_verified()
    and exists (select 1 from cong_private.setup_grants g join public.profiles p on p.id = g.recipient
      where g.recipient = auth.uid() and g.congregation_id = workspace_id and p.congregation_id = workspace_id
        and g.redeemed_at is not null)
$$;

create policy "Congregations: verified setup manager update" on public.congregations for update to authenticated
  using (cong_private.is_setup_manager(id)) with check (cong_private.is_setup_manager(id));

create function cong_private.guard_setup_name()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.name is distinct from old.name and exists (
    select 1 from cong_private.setup_grants g where g.congregation_id = old.id and g.redeemed_at is not null
  ) then
    raise exception 'congregation_setup_verified_name';
  end if;
  if cong_private.is_setup_manager(old.id)
     and not exists (select 1 from public.admin_users where user_id = auth.uid())
     and (to_jsonb(new) - array['address','lat','lng','midweek_day','midweek_start','weekend_day',
                                'weekend_start','meeting_duration_minutes','updated_at'])
       is distinct from
         (to_jsonb(old) - array['address','lat','lng','midweek_day','midweek_start','weekend_day',
                                'weekend_start','meeting_duration_minutes','updated_at']) then
    raise exception 'congregation_setup_meeting_details_only';
  end if;
  return new;
end $$;
create trigger guard_verified_congregation_name before update on public.congregations
  for each row execute function cong_private.guard_setup_name();

-- PostgREST can call only these invoker wrappers; private functions repeat their authorization.
create function public.issue_congregation_setup_grant(
  recipient_email text, unit_name text, unit_address text, verification_ref text,
  midweek_day smallint, midweek_start time, weekend_day smallint, weekend_start time
) returns uuid language sql security invoker set search_path = '' as $$
  select cong_private.issue_setup_grant(recipient_email, unit_name, unit_address, verification_ref,
    midweek_day, midweek_start, weekend_day, weekend_start)
$$;
create function public.list_my_congregation_setup_grants()
returns table(id uuid, congregation_name text, congregation_address text, expires_at timestamptz)
language sql stable security invoker set search_path = '' as $$ select * from cong_private.my_setup_grants() $$;
create function public.list_pending_congregation_setup_grants()
returns table(id uuid, congregation_name text, recipient_email text, expires_at timestamptz)
language sql stable security invoker set search_path = '' as $$ select * from cong_private.pending_setup_grants() $$;
create function public.revoke_congregation_setup_grant(grant_id uuid)
returns boolean language sql security invoker set search_path = '' as $$ select cong_private.revoke_setup_grant(grant_id) $$;
create function public.accept_congregation_setup_grant(grant_id uuid)
returns uuid language sql security invoker set search_path = '' as $$ select cong_private.accept_setup_grant(grant_id) $$;
create function public.can_manage_my_congregation_setup(workspace_id uuid)
returns boolean language sql stable security invoker set search_path = '' as $$ select cong_private.is_setup_manager(workspace_id) $$;

revoke execute on all functions in schema cong_private from public, anon, authenticated;
grant execute on function
  cong_private.issue_setup_grant(text,text,text,text,smallint,time,smallint,time),
  cong_private.my_setup_grants(), cong_private.pending_setup_grants(), cong_private.revoke_setup_grant(uuid),
  cong_private.accept_setup_grant(uuid), cong_private.is_setup_manager(uuid) to authenticated;

revoke execute on function public.issue_congregation_setup_grant(text,text,text,text,smallint,time,smallint,time),
  public.list_my_congregation_setup_grants(), public.list_pending_congregation_setup_grants(), public.revoke_congregation_setup_grant(uuid),
  public.accept_congregation_setup_grant(uuid), public.can_manage_my_congregation_setup(uuid) from public, anon, authenticated;
grant execute on function public.issue_congregation_setup_grant(text,text,text,text,smallint,time,smallint,time),
  public.list_my_congregation_setup_grants(), public.list_pending_congregation_setup_grants(), public.revoke_congregation_setup_grant(uuid),
  public.accept_congregation_setup_grant(uuid), public.can_manage_my_congregation_setup(uuid) to authenticated;
