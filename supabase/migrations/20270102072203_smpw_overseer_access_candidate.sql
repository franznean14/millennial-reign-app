-- Explicit programme overseer, no seeded programme, overseer, congregation or
-- publisher. All mutations use the existing cross-congregation programme lock.
alter table cong_private.smpw_programmes
 add column overseer_account_id uuid references auth.users(id) on delete set null,
 add column access_revision bigint not null default 1 check(access_revision>=1);

-- Bind each publisher grant to primary membership incarnation, not a mutable
-- display name or an additional membership. Transfer away/back and guest
-- toggling cannot resurrect a previously granted capability. This trigger
-- never takes a programme lock (profile->programme would invert booking locks).
create table cong_private.smpw_membership_epochs(
 account_id uuid primary key references auth.users(id) on delete cascade,
 epoch bigint not null check(epoch>0)
);
alter table cong_private.smpw_membership_epochs enable row level security;
revoke all on cong_private.smpw_membership_epochs from public,anon,authenticated;
alter table cong_private.smpw_grants add column membership_epoch bigint not null default 0 check(membership_epoch>=0);

create function cong_private.smpw_membership_epoch(a uuid)
returns bigint language sql stable set search_path='' as $$
 select coalesce((select e.epoch from cong_private.smpw_membership_epochs e where e.account_id=a),0)
$$;
create function cong_private.smpw_membership_epoch_change()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if tg_op='UPDATE' and (old.congregation_id,old.is_congregation_guest) is not distinct from
   (new.congregation_id,new.is_congregation_guest) then return new; end if;
 -- On an auth-user cascade there may be no surviving account; its grants and
 -- epoch row cascade too. For a profile-only deletion retain the epoch.
 if exists(select 1 from auth.users u where u.id=old.id) then
  insert into cong_private.smpw_membership_epochs(account_id,epoch) values(old.id,1)
  on conflict(account_id) do update set epoch=cong_private.smpw_membership_epochs.epoch+1;
 end if;
 return case when tg_op='DELETE' then old else new end;
end $$;
create trigger smpw_profile_membership_epoch after update of congregation_id,is_congregation_guest or delete
 on public.profiles for each row execute function cong_private.smpw_membership_epoch_change();

-- Eligibility lost through deconfirmation/anonymous conversion also cannot
-- silently restore a previously granted identity when eligibility returns.
-- This auth-row trigger only writes the private epoch row, never a programme.
create function cong_private.smpw_account_epoch_change()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if (old.email_confirmed_at is not null and new.email_confirmed_at is null)
    or (old.is_anonymous is not true and new.is_anonymous is true) then
  insert into cong_private.smpw_membership_epochs(account_id,epoch) values(new.id,1)
  on conflict(account_id) do update set epoch=cong_private.smpw_membership_epochs.epoch+1;
 end if;
 return new;
end $$;
create trigger smpw_account_membership_epoch after update of email_confirmed_at,is_anonymous
 on auth.users for each row execute function cong_private.smpw_account_epoch_change();

-- Trusted bootstraps and delegated grant inserts bind the current incarnation;
-- an out-of-band update must explicitly set membership_epoch to reauthorize
-- an existing transferred publisher. Merely editing flags cannot revive it.
create function cong_private.smpw_grant_bind_epoch()
returns trigger language plpgsql set search_path='' as $$
begin
 -- Also serialize trusted inserts and edits on the programme before checking
 -- the congregation. A direct grant cannot remain enabled under a disabled
 -- congregation and later reappear on re-enable.
 perform 1 from cong_private.smpw_programmes g where g.id=new.programme_id for update;
 if new.enabled and not exists(select 1 from cong_private.smpw_congregations m
     where m.programme_id=new.programme_id and m.congregation_id=new.congregation_id and m.enabled)
 then raise exception 'smpw_invalid_access' using errcode='22023'; end if;
 if tg_op='INSERT' then new.membership_epoch:=cong_private.smpw_membership_epoch(new.account_id);
 elsif (new.programme_id,new.congregation_id,new.account_id) is distinct from
       (old.programme_id,old.congregation_id,old.account_id) then
  raise exception 'smpw_access_identity_immutable' using errcode='22023';
 end if;
 return new;
end $$;
create trigger smpw_grant_bind_epoch_before before insert or update on cong_private.smpw_grants
 for each row execute function cong_private.smpw_grant_bind_epoch();

create function cong_private.smpw_programme_revision()
returns trigger language plpgsql set search_path='' as $$
begin
 if new.id is distinct from old.id then raise exception 'smpw_access_identity_immutable' using errcode='22023'; end if;
 if (new.name,new.enabled,new.overseer_account_id) is distinct from (old.name,old.enabled,old.overseer_account_id) then
  new.access_revision:=old.access_revision+1;
 elsif new.access_revision<old.access_revision then
  raise exception 'smpw_access_revision_regression' using errcode='22023';
 end if;
 return new;
end $$;
create trigger smpw_programme_revision_before before update on cong_private.smpw_programmes
 for each row execute function cong_private.smpw_programme_revision();
create function cong_private.smpw_access_row_change()
returns trigger language plpgsql set search_path='' as $$
declare p uuid;
begin
 if tg_op='UPDATE' then
  if new.programme_id is distinct from old.programme_id or new.congregation_id is distinct from old.congregation_id
   then raise exception 'smpw_access_identity_immutable' using errcode='22023'; end if;
  if new is not distinct from old then return new; end if;
 end if;
 p:=case when tg_op='DELETE' then old.programme_id else new.programme_id end;
 update cong_private.smpw_programmes g set access_revision=g.access_revision+1 where g.id=p;
 return case when tg_op='DELETE' then old else new end;
end $$;
create trigger smpw_congregation_access_revision after insert or update or delete on cong_private.smpw_congregations
 for each row execute function cong_private.smpw_access_row_change();
create trigger smpw_grant_access_revision after insert or update or delete on cong_private.smpw_grants
 for each row execute function cong_private.smpw_access_row_change();

-- Even a trusted direct congregation disable revokes all its grants. Re-enable
-- can only make the congregation eligible for explicit new grants, not revive
-- old individual permissions. Confirmed booking/history rows are retained.
create function cong_private.smpw_revoke_congregation_grants()
returns trigger language plpgsql set search_path='' as $$
begin
 if not new.enabled then
  update cong_private.smpw_grants g set enabled=false,may_keyman=false,may_publish=false,may_manage_locations=false
   where g.programme_id=new.programme_id and g.congregation_id=new.congregation_id
    and (g.enabled or g.may_keyman or g.may_publish or g.may_manage_locations);
 end if;
 return new;
end $$;
create trigger smpw_revoke_congregation_grants after update of enabled on cong_private.smpw_congregations
 for each row execute function cong_private.smpw_revoke_congregation_grants();

create or replace function cong_private.smpw_member(p uuid,c uuid)
returns boolean language sql stable set search_path='' as $$
 select cong_private.duty_token_valid(false) and exists(
 select 1 from cong_private.smpw_programmes g
 join cong_private.smpw_congregations m on m.programme_id=g.id
 join cong_private.smpw_grants a on a.programme_id=m.programme_id and a.congregation_id=m.congregation_id
 join public.profiles pr on pr.id=a.account_id
 where g.id=p and g.enabled and m.congregation_id=c and m.enabled
 and a.account_id=auth.uid() and a.enabled and pr.congregation_id=c and pr.is_congregation_guest is false
 and a.membership_epoch=cong_private.smpw_membership_epoch(a.account_id))
$$;
create or replace function cong_private.smpw_my_programmes()
returns jsonb language plpgsql security definer set search_path='' as $$
declare programmes jsonb;
begin
 if not coalesce(cong_private.duty_token_valid(false),false) then raise exception 'smpw_forbidden' using errcode='42501'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('programme_id',g.id,'name',g.name,'congregation_id',a.congregation_id,
 'may_publish',a.may_publish,'may_keyman',a.may_keyman,'may_manage_locations',a.may_manage_locations,
 'may_manage_access',coalesce(g.overseer_account_id=auth.uid(),false)) order by g.id),'[]'::jsonb)
 into programmes from cong_private.smpw_programmes g
 join cong_private.smpw_grants a on a.programme_id=g.id
 join public.profiles pr on pr.id=a.account_id and pr.congregation_id=a.congregation_id
 where a.account_id=auth.uid() and cong_private.smpw_member(g.id,a.congregation_id);
 return jsonb_build_object('account_id',auth.uid(),'as_of',clock_timestamp(),'programmes',programmes);
end $$;

create function cong_private.smpw_require_overseer(p uuid,c uuid,writing boolean)
returns bigint language plpgsql set search_path='' as $$
declare r bigint;
begin
 perform cong_private.smpw_lock(p,c,writing);
 select g.access_revision into r from cong_private.smpw_programmes g where g.id=p and g.overseer_account_id=auth.uid();
 if not found then raise exception 'smpw_forbidden' using errcode='42501'; end if;
 return r;
end $$;
create function cong_private.smpw_access_require_revision(actual bigint,expected bigint)
returns void language plpgsql set search_path='' as $$
begin
 if expected is null or expected<1 then raise exception 'smpw_invalid_access' using errcode='22023'; end if;
 if actual<>expected then raise exception 'smpw_access_changed' using errcode='40001'; end if;
end $$;

-- Bookings remain occupied after access revocation. Confirmed not-yet-ended
-- bookings are counted under the exact recorded congregation and publisher.
create index smpw_bookings_scope_account_idx on cong_private.smpw_bookings(programme_id,congregation_id,account_id);
create function cong_private.smpw_future_booking_count(p uuid,target uuid,who uuid)
returns bigint language sql stable set search_path='' as $$
 select count(*) from cong_private.smpw_bookings b join cong_private.smpw_slots s
 on s.programme_id=b.programme_id and s.id=b.slot_id
 where b.programme_id=p and b.congregation_id=target and (who is null or b.account_id=who)
 and s.ends_at>statement_timestamp()
$$;

-- Overseer-only minimal directory: no email, address, privileges, group,
-- attendance, ministry or other profile/congregation fields.
create function cong_private.smpw_access_admin_read(p uuid,c uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r bigint; entries jsonb;
begin
 r:=cong_private.smpw_require_overseer(p,c,false);
 if (select count(*) from public.congregations)>1000 then raise exception 'smpw_snapshot_too_large' using errcode='54000'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'name',cong_private.safe_territory_label(t.name,120),
   'enabled',coalesce(m.enabled,false),'future_booking_count',cong_private.smpw_future_booking_count(p,t.id,null)) order by t.name,t.id),'[]'::jsonb) into entries
 from public.congregations t left join cong_private.smpw_congregations m on m.programme_id=p and m.congregation_id=t.id
 where cong_private.safe_territory_label(t.name,120) is not null;
 return jsonb_build_object('programme_id',p,'account_id',auth.uid(),'congregation_id',c,'revision',r,'congregations',entries);
end $$;
create function cong_private.smpw_access_publishers_read(p uuid,c uuid,target uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r bigint; entries jsonb;
begin
 r:=cong_private.smpw_require_overseer(p,c,false);
 if target is null then raise exception 'smpw_invalid_access' using errcode='22023'; end if;
 if not exists(select 1 from cong_private.smpw_congregations m where m.programme_id=p and m.congregation_id=target and m.enabled)
 then raise exception 'smpw_forbidden' using errcode='42501'; end if;
 if (select count(*) from public.profiles pr join auth.users u on u.id=pr.id
  where pr.congregation_id=target and pr.is_congregation_guest is false and u.email_confirmed_at is not null and u.is_anonymous is not true)>1000
 then raise exception 'smpw_snapshot_too_large' using errcode='54000'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',pr.id,'name',cong_private.safe_territory_label(concat_ws(' ',pr.first_name,pr.last_name),250),
 'enabled',coalesce(a.enabled and a.membership_epoch=cong_private.smpw_membership_epoch(pr.id),false),
 'may_keyman',coalesce(a.enabled and a.may_keyman and a.membership_epoch=cong_private.smpw_membership_epoch(pr.id),false),
 'future_booking_count',cong_private.smpw_future_booking_count(p,target,pr.id))
 order by pr.first_name,pr.last_name,pr.id),'[]'::jsonb) into entries
 from public.profiles pr join auth.users u on u.id=pr.id
 left join cong_private.smpw_grants a on a.programme_id=p and a.congregation_id=target and a.account_id=pr.id
 where pr.congregation_id=target and pr.is_congregation_guest is false and u.email_confirmed_at is not null and u.is_anonymous is not true
  and cong_private.safe_territory_label(concat_ws(' ',pr.first_name,pr.last_name),250) is not null;
 return jsonb_build_object('programme_id',p,'account_id',auth.uid(),'congregation_id',c,'revision',r,'target_congregation_id',target,'publishers',entries);
end $$;

create function cong_private.smpw_access_congregation_save(p uuid,c uuid,target uuid,expected bigint,onoff boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r bigint; label text;
begin
 r:=cong_private.smpw_require_overseer(p,c,true);
 perform cong_private.smpw_access_require_revision(r,expected);
 if target is null or onoff is null then raise exception 'smpw_invalid_access' using errcode='22023'; end if;
 -- An overseer cannot strand their own current primary scope; only a trusted
 -- operator may replace/remove the overseer assignment.
 if target=c and not onoff then raise exception 'smpw_forbidden' using errcode='42501'; end if;
 select cong_private.safe_territory_label(t.name,120) into label from public.congregations t where t.id=target for share;
 if label is null then raise exception 'smpw_invalid_access' using errcode='22023'; end if;
 if onoff then
  insert into cong_private.smpw_congregations(programme_id,congregation_id,enabled) values(p,target,true)
   on conflict(programme_id,congregation_id) do update set enabled=true where not cong_private.smpw_congregations.enabled;
 else
  update cong_private.smpw_congregations m set enabled=false where m.programme_id=p and m.congregation_id=target and m.enabled;
 end if;
 select access_revision into strict r from cong_private.smpw_programmes where id=p;
 return jsonb_build_object('programme_id',p,'account_id',auth.uid(),'congregation_id',c,'revision',r,
   'congregation',jsonb_build_object('id',target,'name',label,'enabled',onoff,'future_booking_count',cong_private.smpw_future_booking_count(p,target,null)));
end $$;
create function cong_private.smpw_access_publisher_save(p uuid,c uuid,target uuid,who uuid,expected bigint,onoff boolean,keyman boolean)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r bigint; label text; incarnation bigint;
begin
 r:=cong_private.smpw_require_overseer(p,c,true);
 perform cong_private.smpw_access_require_revision(r,expected);
 if target is null or who is null or onoff is null or keyman is null or (not onoff and keyman)
 then raise exception 'smpw_invalid_access' using errcode='22023'; end if;
 if who=auth.uid() then raise exception 'smpw_forbidden' using errcode='42501'; end if;
 if not exists(select 1 from cong_private.smpw_congregations m where m.programme_id=p and m.congregation_id=target and m.enabled)
 then raise exception 'smpw_forbidden' using errcode='42501'; end if;
 -- Lock target primary membership + verified account in the same order as
 -- the booking gate; a concurrent transfer/guest/deconfirmation cannot
 -- authorize a publisher accepted under a stale directory entry.
 select cong_private.safe_territory_label(concat_ws(' ',pr.first_name,pr.last_name),250) into label
 from public.profiles pr join auth.users u on u.id=pr.id
 where pr.id=who and pr.congregation_id=target and pr.is_congregation_guest is false
 and u.email_confirmed_at is not null and u.is_anonymous is not true for share of pr,u;
 if label is null then raise exception 'smpw_invalid_access' using errcode='22023'; end if;
 incarnation:=cong_private.smpw_membership_epoch(who);
 if onoff then
  insert into cong_private.smpw_grants(programme_id,congregation_id,account_id,enabled,may_keyman, membership_epoch)
   values(p,target,who,true,keyman,incarnation)
  on conflict(programme_id,congregation_id,account_id) do update
   set enabled=true,may_keyman=excluded.may_keyman,membership_epoch=excluded.membership_epoch,
   may_publish=case when cong_private.smpw_grants.enabled and cong_private.smpw_grants.membership_epoch=excluded.membership_epoch then cong_private.smpw_grants.may_publish else false end,
   may_manage_locations=case when cong_private.smpw_grants.enabled and cong_private.smpw_grants.membership_epoch=excluded.membership_epoch then cong_private.smpw_grants.may_manage_locations else false end
   where (not cong_private.smpw_grants.enabled or cong_private.smpw_grants.may_keyman is distinct from excluded.may_keyman
     or cong_private.smpw_grants.membership_epoch<>excluded.membership_epoch);
 else
  update cong_private.smpw_grants a set enabled=false,may_keyman=false,may_publish=false,may_manage_locations=false
  where a.programme_id=p and a.congregation_id=target and a.account_id=who
   and (a.enabled or a.may_keyman or a.may_publish or a.may_manage_locations);
 end if;
 select access_revision into strict r from cong_private.smpw_programmes where id=p;
 return jsonb_build_object('programme_id',p,'account_id',auth.uid(),'congregation_id',c,'revision',r,'target_congregation_id',target,
  'publisher',jsonb_build_object('id',who,'name',label,'enabled',onoff,'may_keyman',onoff and keyman,'future_booking_count',cong_private.smpw_future_booking_count(p,target,who)));
end $$;

create function public.read_smpw_access_admin(programme uuid,scope uuid)
returns jsonb language sql security invoker set search_path='' as $$ select cong_private.smpw_access_admin_read(programme,scope) $$;
create function public.list_smpw_access_publishers(programme uuid,scope uuid,target_congregation uuid)
returns jsonb language sql security invoker set search_path='' as $$ select cong_private.smpw_access_publishers_read(programme,scope,target_congregation) $$;
create function public.save_smpw_congregation_access(programme uuid,scope uuid,target_congregation uuid,expected_revision bigint,enabled boolean)
returns jsonb language sql security invoker set search_path='' as $$ select cong_private.smpw_access_congregation_save(programme,scope,target_congregation,expected_revision,enabled) $$;
create function public.save_smpw_publisher_access(programme uuid,scope uuid,target_congregation uuid,publisher uuid,expected_revision bigint,enabled boolean,may_keyman boolean)
returns jsonb language sql security invoker set search_path='' as $$ select cong_private.smpw_access_publisher_save(programme,scope,target_congregation,publisher,expected_revision,enabled,may_keyman) $$;
revoke execute on function cong_private.smpw_future_booking_count(uuid,uuid,uuid),cong_private.smpw_membership_epoch(uuid),cong_private.smpw_membership_epoch_change(),cong_private.smpw_account_epoch_change(),
 cong_private.smpw_grant_bind_epoch(),cong_private.smpw_programme_revision(),cong_private.smpw_access_row_change(),
 cong_private.smpw_revoke_congregation_grants(),cong_private.smpw_require_overseer(uuid,uuid,boolean),
 cong_private.smpw_access_require_revision(bigint,bigint),cong_private.smpw_access_admin_read(uuid,uuid),
 cong_private.smpw_access_publishers_read(uuid,uuid,uuid),cong_private.smpw_access_congregation_save(uuid,uuid,uuid,bigint,boolean),
 cong_private.smpw_access_publisher_save(uuid,uuid,uuid,uuid,bigint,boolean,boolean),
 public.read_smpw_access_admin(uuid,uuid),public.list_smpw_access_publishers(uuid,uuid,uuid),
 public.save_smpw_congregation_access(uuid,uuid,uuid,bigint,boolean),public.save_smpw_publisher_access(uuid,uuid,uuid,uuid,bigint,boolean,boolean)
 from public,anon,authenticated;
grant execute on function cong_private.smpw_access_admin_read(uuid,uuid),cong_private.smpw_access_publishers_read(uuid,uuid,uuid),
 cong_private.smpw_access_congregation_save(uuid,uuid,uuid,bigint,boolean),cong_private.smpw_access_publisher_save(uuid,uuid,uuid,uuid,bigint,boolean,boolean),
 public.read_smpw_access_admin(uuid,uuid),public.list_smpw_access_publishers(uuid,uuid,uuid),
 public.save_smpw_congregation_access(uuid,uuid,uuid,bigint,boolean),public.save_smpw_publisher_access(uuid,uuid,uuid,uuid,bigint,boolean,boolean)
 to authenticated;
