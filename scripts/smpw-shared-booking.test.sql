-- Loaded after the exact synthetic schema prelude of congregation-program.test.sql.
\ir ../supabase/migrations/20270101232233_smpw_shared_booking_candidate.sql
select set_config('test.p','00000000-0000-0000-0000-000000000201',false);
select set_config('test.a','00000000-0000-0000-0000-000000000010',false);
select set_config('test.b','00000000-0000-0000-0000-000000000020',false);
select set_config('test.l','00000000-0000-0000-0000-000000000202',false);
select set_config('test.l2','00000000-0000-0000-0000-000000000203',false);
select set_config('test.day',((now() at time zone 'Asia/Manila')::date+2)::text,false);
select set_config('test.jwt',jsonb_build_object('aal','aal1','iat',extract(epoch from now())::bigint,'exp',extract(epoch from now()+interval '1 hour')::bigint)::text,false);

-- Nothing is enabled by the migration itself.
select public.assert_true((select count(*)=0 from cong_private.smpw_programmes),'no programmes seeded');
insert into cong_private.smpw_programmes(id,name) values(current_setting('test.p')::uuid,'Synthetic project');
insert into cong_private.smpw_congregations values(current_setting('test.p')::uuid,current_setting('test.a')::uuid,true),(current_setting('test.p')::uuid,current_setting('test.b')::uuid,true);
insert into cong_private.smpw_grants values
 (current_setting('test.p')::uuid,current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000003',true,false,false),
 (current_setting('test.p')::uuid,current_setting('test.b')::uuid,'00000000-0000-0000-0000-000000000005',true,false,false),
 (current_setting('test.p')::uuid,current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000012',true,true,true),
 (current_setting('test.p')::uuid,current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000004',true,false,false),
 (current_setting('test.p')::uuid,current_setting('test.a')::uuid,'00000000-0000-0000-0000-000000000015',true,false,false);
insert into cong_private.smpw_locations(programme_id,id,name,enabled) values
 (current_setting('test.p')::uuid,current_setting('test.l')::uuid,'Test site A',true),
 (current_setting('test.p')::uuid,current_setting('test.l2')::uuid,'Test site B',true);
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000012',false);
select public.assert_true(public.list_my_smpw_programmes()->'programmes'='[]'::jsonb,'disabled programme discovery empty');
do $$ begin perform public.read_smpw_snapshot(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.day')::date,current_setting('test.day')::date);raise exception 'disabled programme read'; exception when insufficient_privilege then null; end $$;
reset role;
update cong_private.smpw_programmes set enabled=true where id=current_setting('test.p')::uuid;
set role authenticated;
select public.assert_true(jsonb_array_length(public.list_my_smpw_programmes()->'programmes')=1,'eligible programme discovery');
select set_config('test.batch',jsonb_build_array(
 jsonb_build_object('location_id',current_setting('test.l'),'local_day',current_setting('test.day'),'start_hour',6),
 jsonb_build_object('location_id',current_setting('test.l2'),'local_day',current_setting('test.day'),'start_hour',6),
 jsonb_build_object('location_id',current_setting('test.l2'),'local_day',current_setting('test.day'),'start_hour',8))::text,false);
select set_config('test.published',public.publish_smpw_slots(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.batch')::jsonb)::text,false);
select public.assert_true(public.publish_smpw_slots(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.batch')::jsonb)=current_setting('test.published')::jsonb,'batch idempotent');
do $$ begin perform public.publish_smpw_slots(current_setting('test.p')::uuid,current_setting('test.a')::uuid,
 jsonb_build_array(jsonb_build_object('location_id',current_setting('test.l'),'local_day',current_setting('test.day'),'start_hour',12),
 jsonb_build_object('location_id',current_setting('test.l'),'local_day',current_setting('test.day'),'start_hour',7)));
 raise exception 'invalid batch accepted'; exception when invalid_parameter_value then null; end $$;
reset role;
select public.assert_true((select count(*)=3 from cong_private.smpw_slots),'invalid batch atomic rollback');
select public.assert_true((select starts_at at time zone 'Asia/Tokyo'=local_day+time '07:00' from cong_private.smpw_slots where programme_id=current_setting('test.p')::uuid and location_id=current_setting('test.l')::uuid and start_hour=6),'06 Manila is 07 Tokyo');
select set_config('test.s',(select id::text from cong_private.smpw_slots where location_id=current_setting('test.l')::uuid and start_hour=6),false);

set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
do $$ begin perform public.publish_smpw_slots(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.batch')::jsonb);raise exception 'unprivileged publishing'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.claim_smpw_seat(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.s')::uuid,1,gen_random_uuid());raise exception 'unprivileged keyman seat'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.read_smpw_snapshot(current_setting('test.p')::uuid,current_setting('test.b')::uuid,current_setting('test.day')::date,current_setting('test.day')::date);raise exception 'foreign congregation'; exception when insufficient_privilege then null; end $$;
do $$ begin perform 1 from cong_private.smpw_grants;raise exception 'direct protected table read'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000004',false);
do $$ begin perform public.read_smpw_snapshot(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.day')::date,current_setting('test.day')::date);raise exception 'guest read'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000007',false);
select public.assert_true(public.list_my_smpw_programmes()->'programmes'='[]'::jsonb,'no implicit superadmin programme access');
do $$ begin perform public.read_smpw_snapshot(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.day')::date,current_setting('test.day')::date);raise exception 'superadmin without explicit grant'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000015',false);
select public.assert_true(public.claim_smpw_seat(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.s')::uuid,2,'00000000-0000-0000-0000-000000000211')->>'status'='confirmed','first volunteer occupies seat');
reset role;
set role anon;
do $$ begin perform public.read_smpw_snapshot('00000000-0000-0000-0000-000000000201','00000000-0000-0000-0000-000000000010',current_date,current_date);raise exception 'anon function access'; exception when insufficient_privilege then null; end $$;
reset role;

-- Oversized programme read must fail rather than return partial occupancy.
insert into cong_private.smpw_locations(programme_id,name,enabled)
select current_setting('test.p')::uuid,'Synthetic limit site '||i,true from generate_series(1,999) i;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
do $$ begin
 perform public.read_smpw_snapshot(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.day')::date,current_setting('test.day')::date);
 raise exception 'oversized snapshot accepted'; exception when program_limit_exceeded then null;
end $$;
reset role;
delete from cong_private.smpw_locations where name like 'Synthetic limit site %';

-- Larger location: two differently protected keyman seats and four volunteers.
begin;
insert into cong_private.smpw_locations(programme_id,id,name,enabled,keyman_count,volunteer_count)
 values(current_setting('test.p')::uuid,'00000000-0000-0000-0000-000000000204','Large site',true,2,4);
set local role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000012',true);
select set_config('test.large',public.publish_smpw_slots(current_setting('test.p')::uuid,current_setting('test.a')::uuid,
 jsonb_build_array(jsonb_build_object('location_id','00000000-0000-0000-0000-000000000204','local_day',current_setting('test.day'),'start_hour',12)))->'slot_ids'->>0,true);
select public.assert_true(public.claim_smpw_seat(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.large')::uuid,2,gen_random_uuid())->>'status'='confirmed','second keyman seat bookable for eligible user');
select set_config('test.uid','00000000-0000-0000-0000-000000000003',true);
do $$ begin perform public.claim_smpw_seat(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.large')::uuid,2,gen_random_uuid());raise exception 'second keyman authorization missing'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.claim_smpw_seat(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.s')::uuid,6,gen_random_uuid());raise exception 'sixth seat at small site'; exception when invalid_parameter_value then null; end $$;
select public.assert_true(public.claim_smpw_seat(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.large')::uuid,6,gen_random_uuid())->>'status'='confirmed','fourth volunteer seat bookable');
reset role;
update cong_private.smpw_locations set keyman_count=1,volunteer_count=2 where id='00000000-0000-0000-0000-000000000204';
set local role authenticated;
select public.assert_true((select (x->>'keyman_count')::int=2 and (x->>'volunteer_count')::int=4 and x->'occupied_seats'='[2,6]'::jsonb from jsonb_array_elements(public.read_smpw_snapshot(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.day')::date,current_setting('test.day')::date)->'slots') x where x->>'id'=current_setting('test.large')),'published capacity stable despite location edit');
rollback;
