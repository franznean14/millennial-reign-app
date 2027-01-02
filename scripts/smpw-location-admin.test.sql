-- Runs after original synthetic booking fixture. This migration seeds nothing.
\ir ../supabase/migrations/20270102064143_smpw_location_admin_candidate.sql
select public.assert_true((select count(*)=0 from cong_private.smpw_grants where may_manage_locations),'no new authority seeded');
select set_config('test.p2','00000000-0000-0000-0000-000000000301',false);
select set_config('test.adminloc','00000000-0000-0000-0000-000000000302',false);
select set_config('test.disabledloc','00000000-0000-0000-0000-000000000303',false);
insert into cong_private.smpw_programmes(id,name,enabled) values(current_setting('test.p2')::uuid,'Unrelated synthetic project',true);
insert into cong_private.smpw_locations(programme_id,id,name,enabled) values(current_setting('test.p2')::uuid,current_setting('test.adminloc')::uuid,'Foreign site',true);
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000012',false);
select public.assert_true((public.list_my_smpw_programmes()->'programmes'->0->>'may_manage_locations')::boolean=false,'publish grant alone is not manager');
do $$ begin
 perform public.read_smpw_location_admin(current_setting('test.p')::uuid,current_setting('test.a')::uuid);
 raise exception 'publisher got location admin read'; exception when insufficient_privilege then null; end $$;
do $$ begin
 perform public.save_smpw_location(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.adminloc')::uuid,0,'Not allowed',true,2,4);
 raise exception 'publisher got location admin write'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000007',false);
do $$ begin
 perform public.read_smpw_location_admin(current_setting('test.p')::uuid,current_setting('test.a')::uuid);
 raise exception 'superadmin bypass'; exception when insufficient_privilege then null; end $$;
reset role;
set role anon;
do $$ begin
 perform public.read_smpw_location_admin(current_setting('test.p')::uuid,current_setting('test.a')::uuid);
 raise exception 'anon read'; exception when insufficient_privilege then null; end $$;
reset role;
-- Even a bad operator grant to a guest must not bypass the exact
-- primary membership and session guard.
update cong_private.smpw_grants set may_manage_locations=true where programme_id=current_setting('test.p')::uuid
 and account_id='00000000-0000-0000-0000-000000000004';
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000004',false);
do $$ begin perform public.read_smpw_location_admin(current_setting('test.p')::uuid,current_setting('test.a')::uuid);raise exception 'guest manager read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.save_smpw_location(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.adminloc')::uuid,0,'Guest write',true,1,2);raise exception 'guest manager write'; exception when insufficient_privilege then null; end $$;
reset role;
update cong_private.smpw_grants set may_manage_locations=false where programme_id=current_setting('test.p')::uuid
 and account_id='00000000-0000-0000-0000-000000000004';
-- Grant exactly a synthetic non-publisher delegated site manager independently.
update cong_private.smpw_grants set may_manage_locations=true
 where programme_id=current_setting('test.p')::uuid and account_id='00000000-0000-0000-0000-000000000003';
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select public.assert_true((public.list_my_smpw_programmes()->'programmes'->0->>'may_manage_locations')::boolean,'explicit manager discovery');
select public.assert_true(jsonb_array_length(public.read_smpw_location_admin(current_setting('test.p')::uuid,current_setting('test.a')::uuid)->'locations')=2,'manager reads own scoped sites');
do $$ begin perform public.read_smpw_location_admin(current_setting('test.p')::uuid,current_setting('test.b')::uuid);raise exception 'foreign scope read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.read_smpw_location_admin(current_setting('test.p2')::uuid,current_setting('test.a')::uuid);raise exception 'foreign programme read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform 1 from cong_private.smpw_locations;raise exception 'direct table read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.publish_smpw_slots(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.batch')::jsonb);raise exception 'location manager implied publishing'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.save_smpw_location(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.adminloc')::uuid,0,'Bad capacity',true,3,4);raise exception 'invalid capacity'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.save_smpw_location(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.adminloc')::uuid,0,E'Bad\nname',true,2,4);raise exception 'control character name'; exception when invalid_parameter_value then null; end $$;
do $$ begin perform public.save_smpw_location(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.adminloc')::uuid,0,' test SITE A ',true,2,4);raise exception 'duplicate location'; exception when unique_violation then null; end $$;
select set_config('test.created',public.save_smpw_location(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.adminloc')::uuid,0,' New site ',true,2,4)::text,false);
select public.assert_true((current_setting('test.created')::jsonb->'location'->>'revision')::int=1,'created exact revision');
select public.assert_true(public.save_smpw_location(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.adminloc')::uuid,0,'New site',true,2,4)=current_setting('test.created')::jsonb,'create retry exact');
do $$ begin perform public.save_smpw_location(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.adminloc')::uuid,0,'Other name',true,2,4);raise exception 'changed retry allowed'; exception when serialization_failure then null; end $$;
select public.assert_true((public.save_smpw_location(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.disabledloc')::uuid,0,'Disabled test site',false,1,2)->'location'->>'enabled')::boolean=false,'site disabled by explicit choice');
select public.assert_true(jsonb_array_length(public.read_smpw_location_admin(current_setting('test.p')::uuid,current_setting('test.a')::uuid)->'locations')=4,'includes disabled');
select set_config('test.uid','00000000-0000-0000-0000-000000000012',false);
select set_config('test.adminslot',public.publish_smpw_slots(current_setting('test.p')::uuid,current_setting('test.a')::uuid,
 jsonb_build_array(jsonb_build_object('location_id',current_setting('test.adminloc'),'local_day',current_setting('test.day'),'start_hour',14)))->'slot_ids'->>0,false);
select set_config('test.uid','00000000-0000-0000-0000-000000000003',false);
select public.assert_true((public.save_smpw_location(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.adminloc')::uuid,1,'New site',true,1,2)->'location'->>'revision')::int=2,'revision advances for change');
do $$ begin perform public.save_smpw_location(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.adminloc')::uuid,1,'Old editor',true,1,2);raise exception 'stale editor accepted'; exception when serialization_failure then null; end $$;
do $$ begin perform public.save_smpw_location(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.adminloc')::uuid,2,'New site',false,1,2);raise exception 'silent future shift closure'; exception when invalid_parameter_value then null; end $$;
select public.assert_true((select (s->>'keyman_count')::int=2 and (s->>'volunteer_count')::int=4 from jsonb_array_elements(public.read_smpw_snapshot(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.day')::date,current_setting('test.day')::date)->'slots') s where s->>'id'=current_setting('test.adminslot')),'published capacities retained');
reset role;
select public.assert_true((select name='Foreign site' from cong_private.smpw_locations where programme_id=current_setting('test.p2')::uuid and id=current_setting('test.adminloc')::uuid),'other programme untouched');
-- A trusted operator edit advances the revision too. A stale client cannot
-- overwrite it. A no-op direct UPDATE does not churn revision.
update cong_private.smpw_locations set volunteer_count=3 where programme_id=current_setting('test.p')::uuid and id=current_setting('test.disabledloc')::uuid;
update cong_private.smpw_locations set volunteer_count=3 where programme_id=current_setting('test.p')::uuid and id=current_setting('test.disabledloc')::uuid;
select public.assert_true((select revision=2 from cong_private.smpw_locations where programme_id=current_setting('test.p')::uuid and id=current_setting('test.disabledloc')::uuid),'trusted edit increments once');
set role authenticated;
do $$ begin perform public.save_smpw_location(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.disabledloc')::uuid,1,'Old editor',false,1,2);raise exception 'operator change overwritten'; exception when serialization_failure then null; end $$;
reset role;
update cong_private.smpw_grants set may_manage_locations=false where programme_id=current_setting('test.p')::uuid and account_id='00000000-0000-0000-0000-000000000003';
set role authenticated;
do $$ begin perform public.read_smpw_location_admin(current_setting('test.p')::uuid,current_setting('test.a')::uuid);raise exception 'stale manager read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.save_smpw_location(current_setting('test.p')::uuid,current_setting('test.a')::uuid,current_setting('test.adminloc')::uuid,2,'Revoked manager',true,1,2);raise exception 'stale manager write'; exception when insufficient_privilege then null; end $$;
reset role;
