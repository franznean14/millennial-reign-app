-- Runs after original synthetic shared booking and location-admin fixtures.
\ir ../supabase/migrations/20270102072203_smpw_overseer_access_candidate.sql
select public.assert_true((select count(*)=0 from cong_private.smpw_programmes where overseer_account_id is not null),'no overseer seeded');
select public.assert_true((select count(*)=0 from cong_private.smpw_membership_epochs),'no membership epochs seeded');
select set_config('test.accessp','00000000-0000-0000-0000-000000000401',false);
select set_config('test.accessloc','00000000-0000-0000-0000-000000000402',false);
select set_config('test.owner','00000000-0000-0000-0000-000000000012',false);
select set_config('test.other','00000000-0000-0000-0000-000000000005',false);
select set_config('test.other2','00000000-0000-0000-0000-000000000016',false);
select set_config('test.uid','',false);
insert into auth.users(id,email,email_confirmed_at,is_anonymous)
select lpad(i::text,32,'0')::uuid,'access'||i||'@example.test',case when i=18 then null else now() end,i=19
from generate_series(16,19) i;
insert into auth.sessions select id,id from auth.users where email like 'access%@example.test';
select set_config('app.allow_profile_congregation_update','1',false);
insert into public.profiles(id,first_name,last_name)
select id,'Synthetic','Extra '||right(id::text,2) from auth.users where email like 'access%@example.test';
update public.profiles set congregation_id=current_setting('test.b')::uuid,is_congregation_guest=(id='00000000-0000-0000-0000-000000000017')
 where id in (select id from auth.users where email like 'access%@example.test');
select set_config('app.allow_profile_congregation_update','',false);
-- Trusted bootstrap only, no auto global grants.
insert into cong_private.smpw_programmes(id,name,enabled,overseer_account_id)
 values(current_setting('test.accessp')::uuid,'Synthetic overseer programme',true,current_setting('test.owner')::uuid);
insert into cong_private.smpw_congregations(programme_id,congregation_id,enabled)
 values(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,true);
insert into cong_private.smpw_grants(programme_id,congregation_id,account_id,enabled,may_publish,may_keyman,may_manage_locations)
 values(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.owner')::uuid,true,true,true,true);
set role authenticated;
select set_config('test.uid',current_setting('test.owner'),false);
select public.assert_true((select (g->>'may_manage_access')::boolean from jsonb_array_elements(public.list_my_smpw_programmes()->'programmes') g where g->>'programme_id'=current_setting('test.accessp')),'exact overseer discovery');
select public.assert_true((select not (g->>'may_manage_access')::boolean from jsonb_array_elements(public.list_my_smpw_programmes()->'programmes') g where g->>'programme_id'=current_setting('test.p')),'publisher privilege in another programme not overseer');
select set_config('test.r',public.read_smpw_access_admin(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid)->>'revision',false);
select public.assert_true((select (x->>'enabled')::boolean=false from jsonb_array_elements(public.read_smpw_access_admin(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid)->'congregations') x where x->>'id'=current_setting('test.b')),'ungranted congregation listed disabled');
select public.assert_true((select bool_and((select count(*) from jsonb_object_keys(x))=4) from jsonb_array_elements(public.read_smpw_access_admin(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid)->'congregations') x),'minimal congregation directory');
do $$ begin perform public.list_smpw_access_publishers(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid);raise exception 'disabled directory open'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.read_smpw_access_admin(current_setting('test.p')::uuid,current_setting('test.a')::uuid);raise exception 'foreign programme admin'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.read_smpw_access_admin(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid);raise exception 'wrong actor scope'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.save_smpw_congregation_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.a')::uuid,current_setting('test.r')::bigint,false);raise exception 'self scope revoked'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.save_smpw_publisher_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.a')::uuid,current_setting('test.owner')::uuid,current_setting('test.r')::bigint,false,false);raise exception 'self revoked'; exception when insufficient_privilege then null; end $$;
select set_config('test.oldr',current_setting('test.r'),false);
select set_config('test.r',public.save_smpw_congregation_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,current_setting('test.r')::bigint,true)->>'revision',false);
select public.assert_true(current_setting('test.r')::bigint=current_setting('test.oldr')::bigint+1,'congregation grant revision');
select public.assert_true((public.save_smpw_congregation_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,current_setting('test.r')::bigint,true)->>'revision')=current_setting('test.r'),'congregation no-op revision');
do $$ begin perform public.save_smpw_congregation_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,current_setting('test.oldr')::bigint,false);raise exception 'stale congregation change'; exception when serialization_failure then null; end $$;
select public.assert_true(jsonb_array_length(public.list_smpw_access_publishers(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid)->'publishers')=2,'eligible primary members only');
select public.assert_true((select bool_and(not (x->>'enabled')::boolean and not (x->>'may_keyman')::boolean and (select count(*) from jsonb_object_keys(x))=5)
 from jsonb_array_elements(public.list_smpw_access_publishers(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid)->'publishers') x),'minimal publisher directory, no auto grants');
select set_config('test.uid',current_setting('test.other'),false);
select public.assert_true(not exists(select from jsonb_array_elements(public.list_my_smpw_programmes()->'programmes') x where x->>'programme_id'=current_setting('test.accessp')),'congregation enable does not grant individual');
do $$ begin perform public.read_smpw_access_admin(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid);raise exception 'elder without SMPW grant got admin'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000007',false);
do $$ begin perform public.read_smpw_access_admin(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid);raise exception 'superadmin got implicit overseer'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid',current_setting('test.owner'),false);
-- Wrong scope, guests, unconfirmed and anonymous recipients cannot be granted.
do $$ declare victim uuid; begin
 for victim in select unnest(array['00000000-0000-0000-0000-000000000003'::uuid,'00000000-0000-0000-0000-000000000017'::uuid,'00000000-0000-0000-0000-000000000018'::uuid,'00000000-0000-0000-0000-000000000019'::uuid]) loop
 begin
  perform public.save_smpw_publisher_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,victim,current_setting('test.r')::bigint,true,true);
  raise exception 'invalid target accepted';
 exception when invalid_parameter_value then null; end;
 end loop;
end $$;
select set_config('test.r',public.save_smpw_publisher_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,current_setting('test.other')::uuid,current_setting('test.r')::bigint,true,true)->>'revision',false);
select public.assert_true(public.save_smpw_publisher_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,current_setting('test.other')::uuid,current_setting('test.r')::bigint,true,true)->>'revision'=current_setting('test.r'),'publisher no-op');
select set_config('test.r',public.save_smpw_publisher_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,current_setting('test.other2')::uuid,current_setting('test.r')::bigint,true,false)->>'revision',false);
-- Owner uses unchanged site/schedule API, cross-congregation granted users
-- can claim the same real published slot; no administrative delegation.
select public.save_smpw_location(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.accessloc')::uuid,0,'Owner managed',true,1,2);
select set_config('test.accessslot',public.publish_smpw_slots(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,
 jsonb_build_array(jsonb_build_object('location_id',current_setting('test.accessloc'),'local_day',current_setting('test.day'),'start_hour',6)))->'slot_ids'->>0,false);
select set_config('test.uid',current_setting('test.other'),false);
select public.assert_true((select (x->>'may_keyman')::boolean and not (x->>'may_publish')::boolean and not (x->>'may_manage_locations')::boolean and not (x->>'may_manage_access')::boolean
 from jsonb_array_elements(public.list_my_smpw_programmes()->'programmes') x where x->>'programme_id'=current_setting('test.accessp')),'no delegated administrative capability');
do $$ begin perform public.read_smpw_access_admin(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid);raise exception 'granted keyman got access admin'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.save_smpw_congregation_access(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid,current_setting('test.a')::uuid,current_setting('test.r')::bigint,true);raise exception 'granted user enabled congregation'; exception when insufficient_privilege then null; end $$;
select public.assert_true(public.claim_smpw_seat(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid,current_setting('test.accessslot')::uuid,1,'00000000-0000-0000-0000-000000000403')->>'status'='confirmed','cross congregation keyman claim');
select set_config('test.uid',current_setting('test.other2'),false);
do $$ begin perform public.claim_smpw_seat(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid,current_setting('test.accessslot')::uuid,1,gen_random_uuid());raise exception 'volunteer eligible keyman'; exception when insufficient_privilege then null; end $$;
select public.assert_true(public.claim_smpw_seat(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid,current_setting('test.accessslot')::uuid,2,gen_random_uuid())->>'status'='confirmed','cross congregation volunteer claim');
select set_config('test.uid',current_setting('test.owner'),false);
select public.assert_true((select (x->>'future_booking_count')::int=2 from jsonb_array_elements(public.read_smpw_access_admin(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid)->'congregations') x where x->>'id'=current_setting('test.b')),'revoke impact congregation count');
select public.assert_true((select (x->>'future_booking_count')::int=1 from jsonb_array_elements(public.list_smpw_access_publishers(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid)->'publishers') x where x->>'id'=current_setting('test.other')),'revoke impact publisher count');
select set_config('test.revoked',public.save_smpw_publisher_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,current_setting('test.other')::uuid,current_setting('test.r')::bigint,false,false)::text,false);
select public.assert_true((current_setting('test.revoked')::jsonb->'publisher'->>'future_booking_count')::int=1,'receipt retains occupied seat count');
select set_config('test.r',current_setting('test.revoked')::jsonb->>'revision',false);
select set_config('test.uid',current_setting('test.other'),false);
do $$ begin perform public.read_smpw_snapshot(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid,current_date,current_date);raise exception 'revoked user read'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.claim_smpw_seat(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid,current_setting('test.accessslot')::uuid,1,'00000000-0000-0000-0000-000000000403');raise exception 'revoked receipt retry'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid',current_setting('test.owner'),false);
select set_config('test.r',public.save_smpw_congregation_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,current_setting('test.r')::bigint,false)->>'revision',false);
reset role;
do $$ begin update cong_private.smpw_grants set enabled=true where programme_id=current_setting('test.accessp')::uuid and account_id=current_setting('test.other2')::uuid;
 raise exception 'trusted dormant grant accepted'; exception when invalid_parameter_value then null; end $$;
set role authenticated;
select set_config('test.r',public.save_smpw_congregation_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,current_setting('test.r')::bigint,true)->>'revision',false);
select public.assert_true((select bool_and(not (x->>'enabled')::boolean) from jsonb_array_elements(public.list_smpw_access_publishers(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid)->'publishers') x),'re-enable does not revive grants');
select set_config('test.uid',current_setting('test.other2'),false);
do $$ begin perform public.read_smpw_snapshot(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid,current_date,current_date);raise exception 're-enabled congregation revived individual'; exception when insufficient_privilege then null; end $$;
reset role;
select public.assert_true((select count(*)=2 from cong_private.smpw_bookings where programme_id=current_setting('test.accessp')::uuid),'previous confirmed roster retained');
-- Revision observes trusted edits.
update cong_private.smpw_grants set may_keyman=true where programme_id=current_setting('test.accessp')::uuid and account_id=current_setting('test.other2')::uuid;
set role authenticated;
select set_config('test.uid',current_setting('test.owner'),false);
do $$ begin perform public.save_smpw_publisher_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,current_setting('test.other2')::uuid,current_setting('test.r')::bigint,true,false);raise exception 'trusted edit overwritten'; exception when serialization_failure then null; end $$;
select set_config('test.r',public.read_smpw_access_admin(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid)->>'revision',false);
select set_config('test.r',public.save_smpw_publisher_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,current_setting('test.other2')::uuid,current_setting('test.r')::bigint,true,false)->>'revision',false);
reset role;
-- Membership transfer away/back invalidates otherwise enabled grant epoch.
select set_config('app.allow_profile_congregation_update','1',false);
update public.profiles set congregation_id=current_setting('test.a')::uuid where id=current_setting('test.other2')::uuid;
update public.profiles set congregation_id=current_setting('test.b')::uuid where id=current_setting('test.other2')::uuid;
select set_config('app.allow_profile_congregation_update','',false);
set role authenticated;
select set_config('test.uid',current_setting('test.other2'),false);
do $$ begin perform public.read_smpw_snapshot(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid,current_date,current_date);raise exception 'transfer back revived old grant'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid',current_setting('test.owner'),false);
select public.assert_true((select not (x->>'enabled')::boolean from jsonb_array_elements(public.list_smpw_access_publishers(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid)->'publishers') x where x->>'id'=current_setting('test.other2')),'stale transfer grant displayed disabled');
select set_config('test.r',public.save_smpw_publisher_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,current_setting('test.other2')::uuid,current_setting('test.r')::bigint,true,false)->>'revision',false);
select set_config('test.uid',current_setting('test.other2'),false);
select public.assert_true(public.read_smpw_snapshot(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid,current_date,current_date)->>'programme_id'=current_setting('test.accessp'),'explicit regrant after transfer');
reset role;
-- Guest status and verification loss also permanently invalidate old grants.
select set_config('app.allow_profile_congregation_update','1',false);
update public.profiles set is_congregation_guest=true where id=current_setting('test.other2')::uuid;
update public.profiles set is_congregation_guest=false where id=current_setting('test.other2')::uuid;
select set_config('app.allow_profile_congregation_update','',false);
set role authenticated;
do $$ begin perform public.read_smpw_snapshot(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid,current_date,current_date);raise exception 'guest toggle revived grant'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid',current_setting('test.owner'),false);
select set_config('test.r',public.save_smpw_publisher_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,current_setting('test.other2')::uuid,current_setting('test.r')::bigint,true,false)->>'revision',false);
reset role;
update auth.users set email_confirmed_at=null where id=current_setting('test.other2')::uuid;
update auth.users set email_confirmed_at=now() where id=current_setting('test.other2')::uuid;
set role authenticated;
select set_config('test.uid',current_setting('test.other2'),false);
do $$ begin perform public.read_smpw_snapshot(current_setting('test.accessp')::uuid,current_setting('test.b')::uuid,current_date,current_date);raise exception 'verification restoration revived grant'; exception when insufficient_privilege then null; end $$;
select set_config('test.uid',current_setting('test.owner'),false);
select set_config('test.r',public.save_smpw_publisher_access(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid,current_setting('test.b')::uuid,current_setting('test.other2')::uuid,current_setting('test.r')::bigint,true,false)->>'revision',false);
reset role;
update cong_private.smpw_programmes set overseer_account_id=null where id=current_setting('test.accessp')::uuid;
set role authenticated;
do $$ begin perform public.read_smpw_access_admin(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid);raise exception 'former overseer kept access'; exception when insufficient_privilege then null; end $$;
reset role;
update cong_private.smpw_programmes set overseer_account_id=current_setting('test.owner')::uuid where id=current_setting('test.accessp')::uuid;
set role anon;
do $$ begin perform public.read_smpw_access_admin(current_setting('test.accessp')::uuid,current_setting('test.a')::uuid);raise exception 'anon access admin'; exception when insufficient_privilege then null; end $$;
reset role;
select public.assert_true(not has_table_privilege('authenticated','cong_private.smpw_membership_epochs','SELECT'),'epoch table private');
select public.assert_true(not has_function_privilege('authenticated','cong_private.smpw_membership_epoch(uuid)','EXECUTE'),'epoch helper private');
