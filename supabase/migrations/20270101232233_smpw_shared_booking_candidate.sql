-- Candidate only. No initial programme, grants, users or production activation.
-- One shared location/date/interval with location-configured role capacity. Primary
-- congregation scope is deliberately conservative until other roles are agreed.
create table cong_private.smpw_programmes (
  id uuid primary key default gen_random_uuid(),
  name text not null check(length(btrim(name)) between 1 and 120),
  enabled boolean not null default false
);
create table cong_private.smpw_congregations (
  programme_id uuid not null references cong_private.smpw_programmes,
  congregation_id uuid not null references public.congregations(id),
  enabled boolean not null default false,
  primary key(programme_id,congregation_id)
);
create table cong_private.smpw_grants (
  programme_id uuid not null,
  congregation_id uuid not null,
  account_id uuid not null references auth.users(id) on delete cascade,
  enabled boolean not null default false,
  may_publish boolean not null default false,
  may_keyman boolean not null default false,
  primary key(programme_id,congregation_id,account_id),
  foreign key(programme_id,congregation_id) references cong_private.smpw_congregations
);
create table cong_private.smpw_locations (
  programme_id uuid not null references cong_private.smpw_programmes,
  id uuid not null default gen_random_uuid(),
  name text not null check(length(btrim(name)) between 1 and 120),
  enabled boolean not null default false,
  keyman_count smallint not null default 1 check(keyman_count between 1 and 2),
  volunteer_count smallint not null default 2 check(volunteer_count between 1 and 4),
  primary key(programme_id,id)
);
create table cong_private.smpw_slots (
  programme_id uuid not null,
  id uuid not null default gen_random_uuid(),
  location_id uuid not null,
  local_day date not null,
  start_hour smallint not null check(start_hour between 6 and 18 and start_hour%2=0),
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  keyman_count smallint not null check(keyman_count between 1 and 2),
  volunteer_count smallint not null check(volunteer_count between 1 and 4),
  published_by uuid not null,
  created_at timestamptz not null default statement_timestamp(),
  primary key(programme_id,id),
  unique(programme_id,location_id,local_day,start_hour),
  foreign key(programme_id,location_id) references cong_private.smpw_locations,
  check(starts_at=(local_day+make_time(start_hour,0,0)) at time zone 'Asia/Manila'),
  check(ends_at=starts_at+interval '2 hours')
);
create index smpw_slots_day_idx on cong_private.smpw_slots(programme_id,local_day,location_id,start_hour);
create table cong_private.smpw_bookings (
  programme_id uuid not null,
  id uuid not null default gen_random_uuid(),
  slot_id uuid not null,
  seat smallint not null check(seat between 1 and 6),
  account_id uuid not null references auth.users(id) on delete cascade,
  congregation_id uuid not null references public.congregations(id),
  confirmed_at timestamptz not null default statement_timestamp(),
  primary key(programme_id,id),
  unique(programme_id,slot_id,seat),
  unique(programme_id,slot_id,account_id),
  foreign key(programme_id,slot_id) references cong_private.smpw_slots
);
create index smpw_bookings_account_idx on cong_private.smpw_bookings(programme_id,account_id);
create table cong_private.smpw_receipts (
  programme_id uuid not null references cong_private.smpw_programmes,
  account_id uuid not null references auth.users(id) on delete cascade,
  request_id uuid not null,
  congregation_id uuid not null,
  slot_id uuid not null,
  seat smallint not null check(seat between 1 and 6),
  result jsonb not null,
  primary key(programme_id,account_id,request_id)
);
alter table cong_private.smpw_programmes enable row level security;
alter table cong_private.smpw_congregations enable row level security;
alter table cong_private.smpw_grants enable row level security;
alter table cong_private.smpw_locations enable row level security;
alter table cong_private.smpw_slots enable row level security;
alter table cong_private.smpw_bookings enable row level security;
alter table cong_private.smpw_receipts enable row level security;
revoke all on cong_private.smpw_programmes,cong_private.smpw_congregations,
 cong_private.smpw_grants,cong_private.smpw_locations,cong_private.smpw_slots,
 cong_private.smpw_bookings,cong_private.smpw_receipts from public,anon,authenticated;

-- Existing session validation, not planner enablement, appointment labels or
-- JWT user metadata. Programme roles are explicit trusted grants only.
create function cong_private.smpw_member(p uuid,c uuid)
returns boolean language sql stable set search_path='' as $$
 select cong_private.duty_token_valid(false) and exists(
 select 1 from cong_private.smpw_programmes g
 join cong_private.smpw_congregations m on m.programme_id=g.id
 join cong_private.smpw_grants a on a.programme_id=m.programme_id and a.congregation_id=m.congregation_id
 join public.profiles pr on pr.id=a.account_id
 where g.id=p and g.enabled and m.congregation_id=c and m.enabled
 and a.account_id=auth.uid() and a.enabled and pr.congregation_id=c and pr.is_congregation_guest is false)
$$;
-- Every write serialized at one programme row, not at congregation. Access
-- records, primary membership and live session locked and rechecked after entry.
create function cong_private.smpw_lock(p uuid,c uuid,writing boolean)
returns void language plpgsql set search_path='' as $$
begin
 if not coalesce(cong_private.smpw_member(p,c),false) then raise exception 'smpw_forbidden' using errcode='42501'; end if;
 if writing then
  perform 1 from cong_private.smpw_programmes where id=p for update;
 else
  perform 1 from cong_private.smpw_programmes where id=p for share;
 end if;
 perform 1 from cong_private.smpw_congregations where programme_id=p and congregation_id=c for share;
 perform 1 from cong_private.smpw_grants where programme_id=p and congregation_id=c and account_id=auth.uid() for share;
 perform 1 from public.profiles pr join auth.users u on u.id=pr.id where pr.id=auth.uid() for share of pr,u;
 perform 1 from auth.sessions s where s.id=(auth.jwt()->>'session_id')::uuid and s.user_id=auth.uid() for share;
 if not coalesce(cong_private.smpw_member(p,c),false) then raise exception 'smpw_forbidden' using errcode='42501'; end if;
end $$;

create function cong_private.smpw_publish(p uuid,c uuid,slots jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare s record; t timestamptz; result jsonb:='[]'::jsonb; sid uuid; keys smallint; vols smallint;
begin
 perform cong_private.smpw_lock(p,c,true);
 if not exists(select 1 from cong_private.smpw_grants a where a.programme_id=p and a.congregation_id=c and a.account_id=auth.uid() and a.may_publish)
 then raise exception 'smpw_forbidden' using errcode='42501'; end if;
 if jsonb_typeof(slots) is distinct from 'array' or jsonb_array_length(slots) not between 1 and 500 then raise exception 'smpw_invalid_batch' using errcode='22023'; end if;
 for s in select * from jsonb_to_recordset(slots) as x(location_id uuid,local_day date,start_hour integer) loop
  if s.location_id is null or s.local_day is null or s.start_hour is null
   or s.start_hour not between 6 and 18 or s.start_hour%2<>0
   or s.local_day>(clock_timestamp() at time zone 'Asia/Manila')::date+366 then
   raise exception 'smpw_invalid_slot' using errcode='22023';
  end if;
  select l.keyman_count,l.volunteer_count into keys,vols from cong_private.smpw_locations l where l.programme_id=p and l.id=s.location_id and l.enabled for share;
  if not found then raise exception 'smpw_invalid_slot' using errcode='22023'; end if;
  t:=(s.local_day+make_time(s.start_hour,0,0)) at time zone 'Asia/Manila';
  if t<=clock_timestamp() then raise exception 'smpw_invalid_slot' using errcode='22023'; end if;
  insert into cong_private.smpw_slots(programme_id,location_id,local_day,start_hour,starts_at,ends_at,keyman_count,volunteer_count,published_by)
  values(p,s.location_id,s.local_day,s.start_hour,t,t+interval '2 hours',keys,vols,auth.uid())
  on conflict(programme_id,location_id,local_day,start_hour) do nothing;
  select id into strict sid from cong_private.smpw_slots where programme_id=p and location_id=s.location_id and local_day=s.local_day and start_hour=s.start_hour;
  if not result @> jsonb_build_array(sid) then result:=result||jsonb_build_array(sid); end if;
 end loop;
 return jsonb_build_object('programme_id',p,'account_id',auth.uid(),'congregation_id',c,'slot_ids',result);
end $$;

create function cong_private.smpw_claim(p uuid,c uuid,sid uuid,seat_no integer,rid uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare s cong_private.smpw_slots%rowtype; prior cong_private.smpw_receipts%rowtype; bid uuid; reply jsonb; code text;
begin
 perform cong_private.smpw_lock(p,c,true);
 if sid is null or rid is null or seat_no is null or seat_no not between 1 and 6 then raise exception 'smpw_invalid_claim' using errcode='22023'; end if;
 select * into prior from cong_private.smpw_receipts where programme_id=p and account_id=auth.uid() and request_id=rid;
 if found then
  if prior.congregation_id<>c or prior.slot_id<>sid or prior.seat<>seat_no then raise exception 'smpw_request_mismatch' using errcode='22023'; end if;
  return prior.result;
 end if;
 -- The role and capacity are the immutable published slot's values, never
 -- an inferred congregation role or changed location capacity.
 select * into s from cong_private.smpw_slots where programme_id=p and id=sid;
 if not found then code:='closed';
 else
  if seat_no>s.keyman_count+s.volunteer_count then raise exception 'smpw_invalid_claim' using errcode='22023'; end if;
  if seat_no<=s.keyman_count and not exists(select 1 from cong_private.smpw_grants a where a.programme_id=p and a.congregation_id=c and a.account_id=auth.uid() and a.may_keyman)
  then raise exception 'smpw_forbidden' using errcode='42501'; end if;
  perform 1 from cong_private.smpw_locations where programme_id=p and id=s.location_id and enabled for share;
  if not found or s.starts_at<=clock_timestamp() then code:='closed';
  elsif exists(select 1 from cong_private.smpw_bookings b where b.programme_id=p and b.slot_id=sid and b.seat=seat_no) then code:='full';
  elsif exists(select 1 from cong_private.smpw_bookings b join cong_private.smpw_slots t on t.programme_id=b.programme_id and t.id=b.slot_id
    where b.programme_id=p and b.account_id=auth.uid() and t.starts_at<s.ends_at and t.ends_at>s.starts_at) then code:='conflict';
  else
   insert into cong_private.smpw_bookings(programme_id,slot_id,seat,account_id,congregation_id)
   values(p,sid,seat_no,auth.uid(),c) returning id into bid;
   code:='confirmed';
  end if;
 end if;
 reply:=jsonb_build_object('programme_id',p,'congregation_id',c,'account_id',auth.uid(),'request_id',rid,'slot_id',sid,'seat',seat_no,'status',code);
 if code='confirmed' then reply:=reply||jsonb_build_object('booking_id',bid,'starts_at',s.starts_at,'ends_at',s.ends_at,'time_zone','Asia/Manila'); end if;
 insert into cong_private.smpw_receipts(programme_id,account_id,request_id,congregation_id,slot_id,seat,result)
 values(p,auth.uid(),rid,c,sid,seat_no,reply);
 return reply;
end $$;

-- Capability discovery returns only explicitly enabled programmes for current
-- primary membership. Its result can control visibility, never authorize a write.
create function cong_private.smpw_my_programmes()
returns jsonb language plpgsql security definer set search_path='' as $$
declare programmes jsonb;
begin
 if not coalesce(cong_private.duty_token_valid(false),false) then raise exception 'smpw_forbidden' using errcode='42501'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('programme_id',g.id,'name',g.name,'congregation_id',a.congregation_id,'may_publish',a.may_publish,'may_keyman',a.may_keyman) order by g.id),'[]'::jsonb)
 into programmes from cong_private.smpw_programmes g
 join cong_private.smpw_grants a on a.programme_id=g.id
 join public.profiles pr on pr.id=a.account_id and pr.congregation_id=a.congregation_id
 where a.account_id=auth.uid() and cong_private.smpw_member(g.id,a.congregation_id);
 return jsonb_build_object('account_id',auth.uid(),'as_of',clock_timestamp(),'programmes',programmes);
end $$;

-- No individual roster or contact details in a publisher-facing snapshot.
-- Other occupants are only seat numbers; own confirmed bookings carry ids.
create function cong_private.smpw_snapshot(p uuid,c uuid,first_day date,last_day date)
returns jsonb language plpgsql security definer set search_path='' as $$
declare available jsonb; mine jsonb; sites jsonb; capability jsonb;
begin
 perform cong_private.smpw_lock(p,c,false);
 if first_day is null or last_day is null or last_day<first_day or last_day-first_day>41 then raise exception 'smpw_invalid_range' using errcode='22023'; end if;
 if (select count(*) from cong_private.smpw_locations l where l.programme_id=p and l.enabled)>1000
 or (select count(*) from cong_private.smpw_slots s join cong_private.smpw_locations l on l.programme_id=s.programme_id and l.id=s.location_id
     where s.programme_id=p and l.enabled and s.local_day between first_day and last_day)>30000
 then raise exception 'smpw_snapshot_too_large' using errcode='54000'; end if;

 select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'location_id',s.location_id,'location_name',l.name,'day',s.local_day,'start_hour',s.start_hour,'starts_at',s.starts_at,'ends_at',s.ends_at,'keyman_count',s.keyman_count,'volunteer_count',s.volunteer_count,
 'occupied_seats',coalesce((select jsonb_agg(b.seat order by b.seat) from cong_private.smpw_bookings b where b.programme_id=p and b.slot_id=s.id),'[]'::jsonb)) order by s.local_day,s.start_hour,l.name,s.id),'[]'::jsonb)
 into available from cong_private.smpw_slots s join cong_private.smpw_locations l on l.programme_id=s.programme_id and l.id=s.location_id
 where s.programme_id=p and l.enabled and s.local_day between first_day and last_day;
 select coalesce(jsonb_agg(jsonb_build_object('booking_id',b.id,'slot_id',s.id,'seat',b.seat,'location_name',l.name,'starts_at',s.starts_at,'ends_at',s.ends_at,'keyman_count',s.keyman_count,'volunteer_count',s.volunteer_count,'status','confirmed') order by s.starts_at,b.id),'[]'::jsonb)
 into mine from cong_private.smpw_bookings b join cong_private.smpw_slots s on s.programme_id=b.programme_id and s.id=b.slot_id
 join cong_private.smpw_locations l on l.programme_id=s.programme_id and l.id=s.location_id
 where b.programme_id=p and b.account_id=auth.uid() and b.congregation_id=c and s.local_day between first_day and last_day;
 select coalesce(jsonb_agg(jsonb_build_object('id',l.id,'name',l.name,'keyman_count',l.keyman_count,'volunteer_count',l.volunteer_count) order by l.name,l.id),'[]'::jsonb) into sites
 from cong_private.smpw_locations l where l.programme_id=p and l.enabled;
 select jsonb_build_object('may_publish',a.may_publish,'may_keyman',a.may_keyman) into strict capability from cong_private.smpw_grants a
 where a.programme_id=p and a.congregation_id=c and a.account_id=auth.uid();
 return jsonb_build_object('programme_id',p,'congregation_id',c,'account_id',auth.uid(),'time_zone','Asia/Manila','as_of',clock_timestamp(),'locations',sites,'capability',capability,'slots',available,'my_bookings',mine);
end $$;

create function public.list_my_smpw_programmes()
returns jsonb language sql security invoker set search_path='' as $$ select cong_private.smpw_my_programmes() $$;
create function public.publish_smpw_slots(programme uuid,scope uuid,slots jsonb)
returns jsonb language sql security invoker set search_path='' as $$ select cong_private.smpw_publish(programme,scope,slots) $$;
create function public.claim_smpw_seat(programme uuid,scope uuid,slot uuid,seat integer,request_id uuid)
returns jsonb language sql security invoker set search_path='' as $$ select cong_private.smpw_claim(programme,scope,slot,seat,request_id) $$;
create function public.read_smpw_snapshot(programme uuid,scope uuid,first_day date,last_day date)
returns jsonb language sql security invoker set search_path='' as $$ select cong_private.smpw_snapshot(programme,scope,first_day,last_day) $$;
revoke execute on function cong_private.smpw_member(uuid,uuid),cong_private.smpw_lock(uuid,uuid,boolean),cong_private.smpw_my_programmes(),public.list_my_smpw_programmes(),
 cong_private.smpw_publish(uuid,uuid,jsonb),cong_private.smpw_claim(uuid,uuid,uuid,integer,uuid),cong_private.smpw_snapshot(uuid,uuid,date,date),
 public.publish_smpw_slots(uuid,uuid,jsonb),public.claim_smpw_seat(uuid,uuid,uuid,integer,uuid),public.read_smpw_snapshot(uuid,uuid,date,date)
 from public,anon,authenticated;
grant execute on function cong_private.smpw_my_programmes(),public.list_my_smpw_programmes(),cong_private.smpw_publish(uuid,uuid,jsonb),cong_private.smpw_claim(uuid,uuid,uuid,integer,uuid),cong_private.smpw_snapshot(uuid,uuid,date,date),
 public.publish_smpw_slots(uuid,uuid,jsonb),public.claim_smpw_seat(uuid,uuid,uuid,integer,uuid),public.read_smpw_snapshot(uuid,uuid,date,date) to authenticated;
