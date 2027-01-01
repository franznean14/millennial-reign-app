-- Keep the redeemed first-congregation setup capability tied to current
-- non-guest primary membership. Guest conversion does not necessarily
-- change the primary pointer; it must still remove this setup authority.
-- Preserve incumbent independent elder/platform-admin policies.
create or replace function cong_private.is_setup_manager(workspace_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select cong_private.setup_actor_verified()
    and exists (
      select 1 from cong_private.setup_grants g
      join public.profiles p on p.id = g.recipient
      where g.recipient = auth.uid() and g.congregation_id = workspace_id
        and p.congregation_id = workspace_id
        and p.is_congregation_guest is false
        and g.redeemed_at is not null
    )
$$;
