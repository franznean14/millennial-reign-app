-- Local compatibility proposal. Existing profile verification remains the
-- UPDATE trigger's responsibility. A missing profile cannot be minted with
-- congregation authority through the historical own-INSERT policy.
-- No changes to congregation creation, assignment/transfer, guest rules or
-- existing rows; the usual auth signup trigger still inserts safe defaults.
create function cong_private.guard_profile_insert_primary_scope()
returns trigger language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();
begin
  -- Auth's handle_new_user is a server-side trigger, not a user-authenticated
  -- Data API request. Preserve trusted server-side inserts. Null UID from
  -- an anonymous/authenticated Data API role must never bypass this guard.
  if actor is null then
    if current_setting('role',true) in ('anon','authenticated') then
      raise exception 'profile_insert_scope_forbidden' using errcode='42501';
    end if;
    return new;
  end if;
  -- Existing trusted platform administrator relation, not profile.role or
  -- user-controlled JWT attributes. Preserve the incumbent admin pathway.
  if public.is_admin(actor) then return new; end if;
  if new.id is distinct from actor then
    raise exception 'profile_insert_scope_forbidden' using errcode='42501';
  end if;
  -- PostgreSQL fires BEFORE INSERT even for ON CONFLICT DO UPDATE. Do not
  -- reject legitimate existing profile upserts merely because their input
  -- includes the already-authorized workspace and privileges. The locked
  -- existing PK cannot vanish between this check and conflict resolution.
  -- The unchanged BEFORE UPDATE guard still verifies the actual OLD row.
  perform 1 from public.profiles p where p.id=actor for key share;
  if found then return new; end if;
  -- Orphan recovery remains possible, but only to a non-guest, unassigned,
  -- ordinary account without congregation privileges. The verified setup
  -- and existing authorized assignment/transfer paths remain mandatory.
  if new.congregation_id is not null
    or new.role is distinct from 'user'
    or new.is_congregation_guest is not false
    or new.group_name is not null
    or not (coalesce(new.privileges,'{}'::text[]) <@ array['Regular Pioneer','Auxiliary Pioneer']::text[])
  then raise exception 'profile_insert_scope_forbidden' using errcode='42501';
  end if;
  return new;
end $$;

revoke execute on function cong_private.guard_profile_insert_primary_scope() from public,anon,authenticated;
create trigger trg_profiles_insert_primary_scope
  before insert on public.profiles for each row
  execute function cong_private.guard_profile_insert_primary_scope();
