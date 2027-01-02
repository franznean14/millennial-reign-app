-- Additive SMPW location administration candidate. No grants or real sites are
-- created by this migration. Site management is separate from publishing.
alter table cong_private.smpw_grants
 add column may_manage_locations boolean not null default false;
alter table cong_private.smpw_locations
 add column revision bigint not null default 1 check(revision >= 1);

-- Revision follows every configuration edit, even a separately trusted
-- operator's direct update. Clients cannot overwrite an out-of-band change
-- simply because a revision was omitted from that operator's update.
create function cong_private.smpw_location_revision()
returns trigger language plpgsql set search_path='' as $$
begin
 if new.programme_id is distinct from old.programme_id or new.id is distinct from old.id
 then raise exception 'smpw_location_identity_immutable' using errcode='22023'; end if;
 if (new.name,new.enabled,new.keyman_count,new.volunteer_count) is distinct from
    (old.name,old.enabled,old.keyman_count,old.volunteer_count) then
  if old.revision=9223372036854775807 then raise exception 'smpw_location_revision_limit' using errcode='54000'; end if;
  new.revision:=old.revision+1;
 else new.revision:=old.revision;
 end if;
 return new;
end $$;
create trigger smpw_location_revision_before_update before update on cong_private.smpw_locations
 for each row execute function cong_private.smpw_location_revision();
revoke execute on function cong_private.smpw_location_revision() from public,anon,authenticated;

create function cong_private.smpw_require_location_manager(p uuid,c uuid,writing boolean)
returns void language plpgsql set search_path='' as $$
begin
 perform cong_private.smpw_lock(p,c,writing);
 if not exists(select 1 from cong_private.smpw_grants a where a.programme_id=p
 and a.congregation_id=c and a.account_id=auth.uid() and a.may_manage_locations)
 then raise exception 'smpw_forbidden' using errcode='42501'; end if;
end $$;

-- Expose the new capability in discovery only after the exact existing
-- membership gate. The role remains operator-managed and defaults false.
create or replace function cong_private.smpw_my_programmes()
returns jsonb language plpgsql security definer set search_path='' as $$
declare programmes jsonb;
begin
 if not coalesce(cong_private.duty_token_valid(false),false) then raise exception 'smpw_forbidden' using errcode='42501'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('programme_id',g.id,'name',g.name,'congregation_id',a.congregation_id,
 'may_publish',a.may_publish,'may_keyman',a.may_keyman,'may_manage_locations',a.may_manage_locations) order by g.id),'[]'::jsonb)
 into programmes from cong_private.smpw_programmes g
 join cong_private.smpw_grants a on a.programme_id=g.id
 join public.profiles pr on pr.id=a.account_id and pr.congregation_id=a.congregation_id
 where a.account_id=auth.uid() and cong_private.smpw_member(g.id,a.congregation_id);
 return jsonb_build_object('account_id',auth.uid(),'as_of',clock_timestamp(),'programmes',programmes);
end $$;

create function cong_private.smpw_location_admin_read(p uuid,c uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare sites jsonb;
begin
 perform cong_private.smpw_require_location_manager(p,c,false);
 if (select count(*) from cong_private.smpw_locations where programme_id=p)>1000
 then raise exception 'smpw_snapshot_too_large' using errcode='54000'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',l.id,'name',l.name,'enabled',l.enabled,
 'keyman_count',l.keyman_count,'volunteer_count',l.volunteer_count,'revision',l.revision) order by l.name,l.id),'[]'::jsonb)
 into sites from cong_private.smpw_locations l where l.programme_id=p;
 return jsonb_build_object('programme_id',p,'congregation_id',c,'account_id',auth.uid(),'locations',sites);
end $$;

-- Create with a client-generated UUID and expected_revision=0. Update only an
-- exact current revision. Sites cannot be deleted; disabling a site is allowed
-- only when no published interval remains in the future (including unclaimed
-- seats), since disabling would otherwise silently cancel the programme UI.
-- Capacity edits affect future publications only, never existing intervals.
create function cong_private.smpw_location_admin_save(p uuid,c uuid,lid uuid,expected bigint,
 name_arg text,enabled_arg boolean,keys integer,vols integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare saved cong_private.smpw_locations%rowtype; clean text;
begin
 perform cong_private.smpw_require_location_manager(p,c,true);
 clean:=btrim(name_arg);
 if lid is null or expected is null or expected<0 or expected>=9223372036854775807
 or clean is null or char_length(clean) not between 1 and 120 or clean ~ '[[:cntrl:]]'
 or enabled_arg is null or keys is null or keys not between 1 and 2 or vols is null or vols not between 1 and 4
 then raise exception 'smpw_invalid_location' using errcode='22023'; end if;
 select * into saved from cong_private.smpw_locations where programme_id=p and id=lid for update;
 if found then
  if expected=0 and saved.revision=1 and saved.name=clean and saved.enabled=enabled_arg
     and saved.keyman_count=keys and saved.volunteer_count=vols then
   -- Exact unchanged initial receipt retry, not an edit or silent overwrite.
   null;
  elsif expected<>saved.revision or expected=0 then raise exception 'smpw_location_changed' using errcode='40001';
  elsif saved.name=clean and saved.enabled=enabled_arg and saved.keyman_count=keys and saved.volunteer_count=vols then
   null; -- Idempotent no-op on this revision.
  else
   if exists(select 1 from cong_private.smpw_locations l where l.programme_id=p and l.id<>lid and lower(btrim(l.name))=lower(clean))
   then raise exception 'smpw_location_name_taken' using errcode='23505'; end if;
   if saved.enabled and not enabled_arg and exists(select 1 from cong_private.smpw_slots s
        where s.programme_id=p and s.location_id=lid and s.ends_at>clock_timestamp())
   then raise exception 'smpw_location_has_published_slots' using errcode='22023'; end if;
   update cong_private.smpw_locations l set name=clean,enabled=enabled_arg,keyman_count=keys,volunteer_count=vols where l.programme_id=p and l.id=lid returning * into strict saved;
  end if;
 else
  if expected<>0 then raise exception 'smpw_location_changed' using errcode='40001'; end if;
  if (select count(*) from cong_private.smpw_locations l where l.programme_id=p)>=1000
  then raise exception 'smpw_snapshot_too_large' using errcode='54000'; end if;
  if exists(select 1 from cong_private.smpw_locations l where l.programme_id=p and lower(btrim(l.name))=lower(clean))
  then raise exception 'smpw_location_name_taken' using errcode='23505'; end if;
  insert into cong_private.smpw_locations(programme_id,id,name,enabled,keyman_count,volunteer_count)
  values(p,lid,clean,enabled_arg,keys,vols) returning * into strict saved;
 end if;
 return jsonb_build_object('programme_id',p,'account_id',auth.uid(),'congregation_id',c,
 'location',jsonb_build_object('id',saved.id,'name',saved.name,'enabled',saved.enabled,
 'keyman_count',saved.keyman_count,'volunteer_count',saved.volunteer_count,'revision',saved.revision));
end $$;

create function public.read_smpw_location_admin(programme uuid,scope uuid)
returns jsonb language sql security invoker set search_path='' as $$ select cong_private.smpw_location_admin_read(programme,scope) $$;
create function public.save_smpw_location(programme uuid,scope uuid,location uuid,expected_revision bigint,
 name text,enabled boolean,keyman_count integer,volunteer_count integer)
returns jsonb language sql security invoker set search_path='' as $$
 select cong_private.smpw_location_admin_save(programme,scope,location,expected_revision,name,enabled,keyman_count,volunteer_count)
$$;
revoke execute on function cong_private.smpw_require_location_manager(uuid,uuid,boolean),
 cong_private.smpw_location_admin_read(uuid,uuid),cong_private.smpw_location_admin_save(uuid,uuid,uuid,bigint,text,boolean,integer,integer),
 public.read_smpw_location_admin(uuid,uuid),public.save_smpw_location(uuid,uuid,uuid,bigint,text,boolean,integer,integer)
 from public,anon,authenticated;
grant execute on function cong_private.smpw_location_admin_read(uuid,uuid),
 cong_private.smpw_location_admin_save(uuid,uuid,uuid,bigint,text,boolean,integer,integer),
 public.read_smpw_location_admin(uuid,uuid),public.save_smpw_location(uuid,uuid,uuid,bigint,text,boolean,integer,integer)
 to authenticated;
