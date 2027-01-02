\ir ../supabase/migrations/20270102081713_smpw_own_booking_cancellation_candidate.sql
-- Runs after the existing overseer fixture in a disposable local cluster.
select set_config('test.cancel_day',((clock_timestamp() at time zone 'Asia/Manila')::date+20)::text,false);
select set_config('test.cancel_req','00000000-0000-0000-0000-000000000455',false);
set role authenticated;
select set_config('test.uid',current_setting('test.owner'),false);
select set_config('test.cancel_slot',public.publish_smpw_slots(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,
 jsonb_build_array(jsonb_build_object('location_id',current_setting('test.accessloc'),'local_day',current_setting('test.cancel_day'),'start_hour',8)))->'slot_ids'->>0,false);
select set_config('test.cancel_book',public.claim_smpw_seat(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.cancel_slot')::uuid,2,current_setting('test.cancel_req')::uuid)->>'booking_id',false);
select public.assert_true((public.read_smpw_snapshot(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.cancel_day')::date,current_setting('test.cancel_day')::date)->'capability'->>'may_cancel_own_booking')::boolean,'fresh cancellation capability');
select set_config('test.uid',current_setting('test.other2'),false);
do $$ begin
 perform public.cancel_own_smpw_booking(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid,current_setting('test.cancel_book')::uuid);
 raise exception 'other user cancelled booking'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid',current_setting('test.owner'),false);
select set_config('test.cancel_receipt',public.cancel_own_smpw_booking(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.cancel_book')::uuid)::text,false);
select public.assert_true(current_setting('test.cancel_receipt')::jsonb->>'booking_id'=current_setting('test.cancel_book') and current_setting('test.cancel_receipt')::jsonb->>'status'='cancelled','exact cancellation receipt');
select public.assert_true(public.cancel_own_smpw_booking(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.cancel_book')::uuid)=current_setting('test.cancel_receipt')::jsonb,'exact idempotent cancel');
select public.assert_true(public.claim_smpw_seat(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.cancel_slot')::uuid,2,current_setting('test.cancel_req')::uuid)->>'status'='closed','cancelled claim retry cannot look confirmed');
select public.assert_true(jsonb_array_length(public.read_smpw_snapshot(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.cancel_day')::date,current_setting('test.cancel_day')::date)->'my_bookings')=0,'own schedule reflects removal');
select set_config('test.uid',current_setting('test.other2'),false);
select public.assert_true(public.claim_smpw_seat(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid,current_setting('test.cancel_slot')::uuid,2,gen_random_uuid())->>'status'='confirmed','freed seat booked by another congregation');
select set_config('test.uid',current_setting('test.owner'),false);
select public.assert_true(public.cancel_own_smpw_booking(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.cancel_book')::uuid)=current_setting('test.cancel_receipt')::jsonb,'cancel replay after seat rebooked cannot touch new booking');
reset role;
select public.assert_true((select count(*)=1 from cong_private.smpw_bookings where programme_id=current_setting('test.accessp')::uuid and slot_id=current_setting('test.cancel_slot')::uuid and account_id=current_setting('test.other2')::uuid),'replacement booking retained');
select public.assert_true((select count(*)=1 from cong_private.smpw_cancelled_bookings where programme_id=current_setting('test.accessp')::uuid and booking_id=current_setting('test.cancel_book')::uuid),'cancellation audit retained');
select public.assert_true((select result->>'status'='confirmed' from cong_private.smpw_receipts where programme_id=current_setting('test.accessp')::uuid and request_id=current_setting('test.cancel_req')::uuid),'historical receipt unchanged');
select public.assert_true(not has_table_privilege('authenticated','cong_private.smpw_cancelled_bookings','SELECT') and not has_table_privilege('authenticated','cong_private.smpw_cancelled_bookings','INSERT'),'ledger private');
set role anon;
do $$ begin perform public.cancel_own_smpw_booking(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.cancel_book')::uuid);raise exception 'anon cancellation'; exception when insufficient_privilege then null; end $$;
reset role;
-- Protected past and, when today's operating hours permit, next legal future interval within two hours.
insert into cong_private.smpw_slots(programme_id,id,location_id,local_day,start_hour,starts_at,ends_at,keyman_count,volunteer_count,published_by)
 select current_setting('test.accessp')::uuid,'00000000-0000-0000-0000-000000000451',current_setting('test.accessloc')::uuid,d,6,(d+time '06:00') at time zone 'Asia/Manila',((d+time '06:00') at time zone 'Asia/Manila')+interval '2 hours',1,2,current_setting('test.owner')::uuid from (select (now() at time zone 'Asia/Manila')::date-1 as d) x;
insert into cong_private.smpw_bookings(programme_id,id,slot_id,seat,account_id,congregation_id,confirmed_at)
 values(current_setting('test.accessp')::uuid,'00000000-0000-0000-0000-000000000452','00000000-0000-0000-0000-000000000451',1,current_setting('test.owner')::uuid,current_setting('test.a')::uuid,now()-interval '2 days');
insert into cong_private.smpw_slots(programme_id,id,location_id,local_day,start_hour,starts_at,ends_at,keyman_count,volunteer_count,published_by)
 select current_setting('test.accessp')::uuid,'00000000-0000-0000-0000-000000000453',current_setting('test.accessloc')::uuid,d,h,t,t+interval '2 hours',1,2,current_setting('test.owner')::uuid
 from (select d,h,(d+make_time(h,0,0)) at time zone 'Asia/Manila' t from (select (now() at time zone 'Asia/Manila')::date d) x cross join generate_series(6,18,2) h) y
 where t>now() and t<=now()+interval '2 hours' limit 1;
insert into cong_private.smpw_bookings(programme_id,id,slot_id,seat,account_id,congregation_id)
 select programme_id,'00000000-0000-0000-0000-000000000454',id,1,current_setting('test.owner')::uuid,current_setting('test.a')::uuid from cong_private.smpw_slots where id='00000000-0000-0000-0000-000000000453';
select set_config('test.protected_future',(select exists(select 1 from cong_private.smpw_bookings where id='00000000-0000-0000-0000-000000000454'))::text,false);
set role authenticated;
do $$ declare protected_id uuid; begin
 for protected_id in select unnest(case when current_setting('test.protected_future')::boolean then array['00000000-0000-0000-0000-000000000452','00000000-0000-0000-0000-000000000454']::uuid[] else array['00000000-0000-0000-0000-000000000452']::uuid[] end) loop
  begin perform public.cancel_own_smpw_booking(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,protected_id);raise exception 'protected shift removed'; exception when invalid_parameter_value then if SQLERRM<>'smpw_cancellation_closed' then raise; end if; end;
 end loop;
end $$;
reset role;
select public.assert_true(not exists(select 1 from cong_private.smpw_cancelled_bookings where booking_id in ('00000000-0000-0000-0000-000000000452','00000000-0000-0000-0000-000000000454')),'protected shifts never moved to ledger');
