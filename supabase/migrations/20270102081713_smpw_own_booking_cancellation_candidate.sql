-- Explicit authenticated self-cancellation only. No programme/role/booking seed,
-- no bulk or recurring-rule cancellation, no overseer force-cancellation.
-- Match MySchedule's original owner-facing two-hour protection.
create table cong_private.smpw_cancelled_bookings(
 programme_id uuid not null,
 booking_id uuid not null,
 slot_id uuid not null,
 seat smallint not null check(seat between 1 and 6),
 account_id uuid not null references auth.users(id) on delete cascade,
 congregation_id uuid not null references public.congregations(id),
 confirmed_at timestamptz not null,
 cancelled_at timestamptz not null,
 primary key(programme_id,booking_id),
 foreign key(programme_id,slot_id) references cong_private.smpw_slots,
 check(cancelled_at>=confirmed_at)
);
alter table cong_private.smpw_cancelled_bookings enable row level security;
revoke all on cong_private.smpw_cancelled_bookings from public,anon,authenticated;

create function cong_private.smpw_cancel_own_booking(p uuid,c uuid,bid uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare prior cong_private.smpw_cancelled_bookings%rowtype; booked cong_private.smpw_bookings%rowtype; starts timestamptz;
begin
 -- Serialize with claim/revoke/publish and recheck the fresh session and scope.
 perform cong_private.smpw_lock(p,c,true);
 if bid is null then raise exception 'smpw_invalid_cancellation' using errcode='22023'; end if;
 select * into prior from cong_private.smpw_cancelled_bookings b where b.programme_id=p and b.booking_id=bid and b.account_id=auth.uid() and b.congregation_id=c;
 if not found then
  select * into booked from cong_private.smpw_bookings b where b.programme_id=p and b.id=bid and b.account_id=auth.uid() and b.congregation_id=c;
  -- Same error for absent, wrong-scope and other-account booking IDs; never disclose a roster or bypass the current grant.
  if not found then raise exception 'smpw_forbidden' using errcode='42501'; end if;
  select s.starts_at into strict starts from cong_private.smpw_slots s where s.programme_id=p and s.id=booked.slot_id;
  if starts<=clock_timestamp()+interval '2 hours' then raise exception 'smpw_cancellation_closed' using errcode='22023'; end if;
  insert into cong_private.smpw_cancelled_bookings(programme_id,booking_id,slot_id,seat,account_id,congregation_id,confirmed_at,cancelled_at)
  values(p,bid,booked.slot_id,booked.seat,auth.uid(),c,booked.confirmed_at,clock_timestamp()) returning * into prior;
  delete from cong_private.smpw_bookings b where b.programme_id=p and b.id=bid and b.account_id=auth.uid() and b.congregation_id=c;
 end if;
 -- An exact repeated cancellation returns the same historical receipt, even
 -- after the seat is rebooked; it can never remove another publisher's booking.
 return jsonb_build_object('programme_id',p,'congregation_id',c,'account_id',auth.uid(),'booking_id',prior.booking_id,
  'slot_id',prior.slot_id,'seat',prior.seat,'status','cancelled','cancelled_at',prior.cancelled_at);
end $$;
create function public.cancel_own_smpw_booking(programme uuid,scope uuid,booking uuid)
returns jsonb language sql security invoker set search_path='' as $$ select cong_private.smpw_cancel_own_booking(programme,scope,booking) $$;
revoke execute on function cong_private.smpw_cancel_own_booking(uuid,uuid,uuid),public.cancel_own_smpw_booking(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function cong_private.smpw_cancel_own_booking(uuid,uuid,uuid),public.cancel_own_smpw_booking(uuid,uuid,uuid) to authenticated;

-- Preserve recorded claim receipts, but don't misleadingly re-report an old
-- cancelled booking as active. Old clients already understand 'closed'.
create or replace function cong_private.smpw_claim(p uuid,c uuid,sid uuid,seat_no integer,rid uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare s cong_private.smpw_slots%rowtype; prior cong_private.smpw_receipts%rowtype; bid uuid; reply jsonb; code text;
begin
 perform cong_private.smpw_lock(p,c,true);
 if sid is null or rid is null or seat_no is null or seat_no not between 1 and 6 then raise exception 'smpw_invalid_claim' using errcode='22023'; end if;
 select * into prior from cong_private.smpw_receipts where programme_id=p and account_id=auth.uid() and request_id=rid;
 if found then
  if prior.congregation_id<>c or prior.slot_id<>sid or prior.seat<>seat_no then raise exception 'smpw_request_mismatch' using errcode='22023'; end if;
  if prior.result->>'status'='confirmed' and not exists(select 1 from cong_private.smpw_bookings b where b.programme_id=p
     and b.id=(prior.result->>'booking_id')::uuid and b.account_id=auth.uid() and b.congregation_id=c and b.slot_id=sid and b.seat=seat_no) then
   return jsonb_build_object('programme_id',p,'congregation_id',c,'account_id',auth.uid(),'request_id',rid,'slot_id',sid,'seat',seat_no,'status','closed');
  end if;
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


-- Feature discovery is attached to the freshly verified snapshot only. Older
-- clients ignore the additive field and newer clients default false.
create or replace function cong_private.smpw_snapshot(p uuid,c uuid,first_day date,last_day date)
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
 select jsonb_build_object('may_publish',a.may_publish,'may_keyman',a.may_keyman,'may_cancel_own_booking',true) into strict capability from cong_private.smpw_grants a
 where a.programme_id=p and a.congregation_id=c and a.account_id=auth.uid();
 return jsonb_build_object('programme_id',p,'congregation_id',c,'account_id',auth.uid(),'time_zone','Asia/Manila','as_of',clock_timestamp(),'locations',sites,'capability',capability,'slots',available,'my_bookings',mine);
end $$;
