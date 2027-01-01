-- Executed only by disposable runner, after PR20 legacy test and concurrency.
select set_config('test.a','00000000-0000-0000-0000-000000000010',false);
select set_config('test.b','00000000-0000-0000-0000-000000000020',false);
select set_config('test.t','00000000-0000-0000-0000-000000000100',false);
select set_config('test.cycle','00000000-0000-0000-0000-000000000101',false);
select set_config('test.poly','[{"latitude":10.69,"longitude":122.55},{"latitude":10.70,"longitude":122.55},{"latitude":10.70,"longitude":122.56},{"latitude":10.69,"longitude":122.56}]',false);
-- Create single and group using V1 before migration to prove current and
-- historical migration is real and preserves revision and original timestamps.
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
select public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,0,'Cycle',current_setting('test.poly')::jsonb,'00000000-0000-0000-0000-000000000007',null);
select public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,1,'Cycle renamed',current_setting('test.poly')::jsonb,'00000000-0000-0000-0000-000000000007',null);
select public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.t')::uuid,4,'Territory 1',current_setting('test.poly')::jsonb,null,'Group A');
reset role;
select set_config('test.single_started',
  (select changed_at::text from cong_private.geographic_territory_revisions where congregation_id=current_setting('test.a')::uuid and territory_id=current_setting('test.cycle')::uuid and revision=1),false);
\ir ../supabase/migrations/20270101135123_geographic_territory_assignment_cycles.sql
select public.assert_true((select revision=2 and assignment_member_ids=array['00000000-0000-0000-0000-000000000007'::uuid] and assignment_started_at=current_setting('test.single_started')::timestamptz and assignment_started_by='00000000-0000-0000-0000-000000000002' from cong_private.geographic_territories where congregation_id=current_setting('test.a')::uuid and id=current_setting('test.cycle')::uuid),'single backfill no revision change, original cycle start');
select public.assert_true((select revision=5 and assignment_member_ids='{}' and assignment_group_name='Group A' and assignment_started_at is not null from cong_private.geographic_territories where congregation_id=current_setting('test.a')::uuid and id=current_setting('test.t')::uuid),'group backfill');
select public.assert_true((select assignment_event='edited' and assignment_member_ids=array['00000000-0000-0000-0000-000000000007'::uuid] from cong_private.geographic_territory_revisions where congregation_id=current_setting('test.a')::uuid and territory_id=current_setting('test.cycle')::uuid and revision=2),'history backfill');
select public.assert_true(not exists(select 1 from cong_private.geographic_territory_revisions where assignment_event='returned'),'never invent legacy completed return');
select public.assert_true(not cong_private.valid_territory_member_set(null),'null set rejected');
select public.assert_true(not cong_private.valid_territory_member_set('[0:0]={00000000-0000-0000-0000-000000000007}'::uuid[]),'nonstandard lower bound rejected');
select public.assert_true(not cong_private.valid_territory_member_set('{{00000000-0000-0000-0000-000000000007},{00000000-0000-0000-0000-000000000008}}'::uuid[]),'nested set rejected');
-- Ordinary same-congregation publisher sees current owners even when not assigned.
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000007',false);
select public.assert_true((public.list_my_territories_v2(current_setting('test.a')::uuid)#>>'{territories,0,assignment,mode}')='personal','current single personal visible');
select public.assert_true(public.list_my_territories_v2(current_setting('test.a')::uuid)#>>'{territories,1,assignment,group_name}'='Group A','group visible to same primary');
do $$ begin perform public.list_my_territory_history_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid); raise exception 'ordinary history exposed'; exception when insufficient_privilege then null; end $$;
do $$ begin perform public.return_my_territory_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,2); raise exception 'ordinary returned'; exception when insufficient_privilege then null; end $$;
do $$ begin perform 1 from cong_private.geographic_territory_revisions;raise exception 'direct ledger';exception when insufficient_privilege then null;end $$;
-- Manager creates multi-holder cycle, canonical unordered set, no group simultaneously.
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
do $$ begin perform public.save_my_territory_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,2,'Cycle',current_setting('test.poly')::jsonb,
array['00000000-0000-0000-0000-000000000007'::uuid,'00000000-0000-0000-0000-000000000007'::uuid],null);raise exception 'duplicate accepted';exception when invalid_parameter_value then null;end $$;
do $$ begin perform public.save_my_territory_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,2,'Cycle',current_setting('test.poly')::jsonb,
array['00000000-0000-0000-0000-000000000007'::uuid],'Group A');raise exception 'mixed assignment';exception when invalid_parameter_value then null;end $$;
do $$ begin perform public.save_my_territory_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,2,'Cycle',current_setting('test.poly')::jsonb,
array['00000000-0000-0000-0000-000000000007'::uuid,'00000000-0000-0000-0000-000000000003'::uuid],null);raise exception 'departed accepted';exception when invalid_parameter_value then null;end $$;
do $$ begin perform public.save_my_territory_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,2,'Cycle',current_setting('test.poly')::jsonb,
array['00000000-0000-0000-0000-000000000007'::uuid,'00000000-0000-0000-0000-000000000004'::uuid],null);raise exception 'guest accepted';exception when invalid_parameter_value then null;end $$;
do $$ begin perform public.save_my_territory_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,2,'Cycle',current_setting('test.poly')::jsonb,
array['00000000-0000-0000-0000-000000000007'::uuid,'00000000-0000-0000-0000-000000000008'::uuid],null);raise exception 'unverified accepted';exception when invalid_parameter_value then null;end $$;
do $$ begin perform public.save_my_territory_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,2,'Cycle',current_setting('test.poly')::jsonb,
array['00000000-0000-0000-0000-000000000007'::uuid,'00000000-0000-0000-0000-000000000009'::uuid],null);raise exception 'anon accepted';exception when invalid_parameter_value then null;end $$;
do $$ begin perform public.save_my_territory_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,2,'Cycle',current_setting('test.poly')::jsonb,
array['00000000-0000-0000-0000-000000000007'::uuid,null],null);raise exception 'null holder accepted';exception when invalid_parameter_value then null;end $$;
do $$ begin perform public.save_my_territory_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,2,'Cycle',current_setting('test.poly')::jsonb,
array(select gen_random_uuid() from generate_series(1,21)),null);raise exception '21 holders accepted';exception when invalid_parameter_value then null;end $$;
select public.assert_true(jsonb_array_length(public.save_my_territory_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,2,'Cycle',current_setting('test.poly')::jsonb,
array['00000000-0000-0000-0000-000000000007'::uuid,'00000000-0000-0000-0000-000000000001'::uuid],null)#>'{assignment,publishers}')=2,'multi assigned');
do $$ begin perform public.list_my_territories(current_setting('test.a')::uuid);raise exception 'legacy silently truncated';exception when feature_not_supported then null;end $$;
do $$ begin perform public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,3,'Unsafe',current_setting('test.poly')::jsonb,null,null);raise exception 'legacy overwrote';exception when feature_not_supported then null;end $$;
do $$ begin perform public.save_my_territory_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,3,'Unsafe',current_setting('test.poly')::jsonb,'{}',null);raise exception 'unlogged return';exception when invalid_parameter_value then null;end $$;
do $$ begin perform public.return_my_territory_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,2);raise exception 'stale return';exception when serialization_failure then null;end $$;
select public.assert_true(public.list_my_territory_history_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,null,1)#>>'{revisions,0,event}'='reassigned','audit reassigned');
select public.assert_true((public.list_my_territory_history_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,null,1)->>'next_before_revision')::int=3,'bounded cursor');
select public.assert_true(public.list_my_territory_history_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,3,1)#>>'{revisions,0,event}'='edited','next page');
select set_config('test.uid','00000000-0000-0000-0000-000000000011',false);
select public.assert_true(jsonb_array_length(public.list_my_territories_v2(current_setting('test.a')::uuid)#>'{territories,0,assignment,publishers}')=2,'unassigned ordinary primary member sees both current holders');
select public.assert_true(jsonb_array_length(public.list_my_territories_v2(current_setting('test.a')::uuid)->'assignment_options')=0,'ordinary cannot enumerate roster');
select public.assert_true(not ((public.list_my_territories_v2(current_setting('test.a')::uuid)#>'{territories,0}') ? 'assignment_started_by'),'ordinary no assignment actor');
do $$ begin perform public.list_my_territory_history_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid);raise exception 'ordinary history exposed';exception when insufficient_privilege then null;end $$;
reset role;
select public.assert_true((select assignment_member_ids=array['00000000-0000-0000-0000-000000000001'::uuid,'00000000-0000-0000-0000-000000000007'::uuid] and assignment_member_id is null and revision=3 from cong_private.geographic_territories where congregation_id=current_setting('test.a')::uuid and id=current_setting('test.cycle')::uuid),'canonical set legacy null');
-- Guest/transfer masking is per publisher; raw ledger is unchanged. Even
-- with one surviving eligible holder, V1 must still fail closed.
begin;
select set_config('app.allow_profile_congregation_update','1',true);
update public.profiles set congregation_id='00000000-0000-0000-0000-000000000020' where id='00000000-0000-0000-0000-000000000007';
commit;
set role authenticated;
select set_config('test.uid','00000000-0000-0000-0000-000000000002',false);
select public.assert_true(jsonb_array_length(public.list_my_territories_v2(current_setting('test.a')::uuid)#>'{territories,0,assignment,publishers}')=1,'transferred holder hidden');
select public.assert_true((public.list_my_territories_v2(current_setting('test.a')::uuid)#>>'{territories,0,assignment,needs_review}')::boolean,'needs review without exposing old holder identity');
select public.assert_true(public.list_my_territory_history_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid)::text not like '%00000000-0000-0000-0000-000000000007%','history departed ID masked');
do $$ begin perform public.list_my_territories(current_setting('test.a')::uuid);raise exception 'legacy stale multi truncated';exception when feature_not_supported then null;end $$;
-- Return brings territory to the available pool, preserves name/geometry, logs previous holders.
select public.assert_true(public.return_my_territory_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,3)#>>'{assignment,mode}'='available','explicit return');
select public.assert_true(public.list_my_territory_history_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid)#>>'{revisions,0,event}'='returned','return logged');
select public.assert_true(public.list_my_territory_history_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid)#>>'{revisions,0,actor,member_id}'='00000000-0000-0000-0000-000000000002','return actor');
select public.assert_true(public.list_my_territory_history_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid)#>>'{revisions,0,previous_assignment,mode}'='personal','prior assignment mode');
do $$ begin perform public.return_my_territory_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,4);raise exception 'repeat return';exception when invalid_parameter_value then null;end $$;
-- V1 can read again after multi is returned; legacy ordinary edits still work.
select public.assert_true(jsonb_array_length(public.list_my_territories(current_setting('test.a')::uuid)->'territories')=2,'legacy restored');
select public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,4,'Cycle',current_setting('test.poly')::jsonb,null,'Group A');
select public.save_my_territory(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid,5,'Cycle',current_setting('test.poly')::jsonb,null,null);
select public.assert_true(public.list_my_territory_history_v2(current_setting('test.a')::uuid,current_setting('test.cycle')::uuid)#>>'{revisions,0,event}'='assignment_cleared','legacy clear != completed return');
-- Cross-scope and old guest/secondary/MFA checks on V2.
do $$ begin perform public.list_my_territories_v2(current_setting('test.b')::uuid);raise exception 'cross list';exception when insufficient_privilege then null;end $$;
do $$ begin perform public.list_my_territory_history_v2(current_setting('test.b')::uuid,current_setting('test.t')::uuid);raise exception 'cross history';exception when insufficient_privilege then null;end $$;
do $$ begin perform public.return_my_territory_v2(current_setting('test.b')::uuid,current_setting('test.t')::uuid,1);raise exception 'cross return';exception when insufficient_privilege then null;end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000001',false);
select set_config('test.jwt','{"aal":"aal1"}',false);
do $$ begin perform public.list_my_territories_v2(current_setting('test.a')::uuid);raise exception 'MFA';exception when insufficient_privilege then null;end $$;
select set_config('test.jwt','{"aal":"aal2"}',false);
do $$ begin perform public.list_my_territories_v2(current_setting('test.b')::uuid);raise exception 'secondary';exception when insufficient_privilege then null;end $$;
select set_config('test.uid','00000000-0000-0000-0000-000000000004',false);
do $$ begin perform public.list_my_territories_v2(current_setting('test.a')::uuid);raise exception 'guest';exception when insufficient_privilege then null;end $$;
reset role;
set role anon;
do $$ begin perform public.list_my_territories_v2(current_setting('test.a')::uuid);raise exception 'anon';exception when insufficient_privilege then null;end $$;
reset role;
select public.assert_true((select revision=6 and assignment_started_at is null and assignment_started_by is null from cong_private.geographic_territories where congregation_id=current_setting('test.a')::uuid and id=current_setting('test.cycle')::uuid),'available clears cycle start');
select public.assert_true((select count(*)=6 from cong_private.geographic_territory_revisions where congregation_id=current_setting('test.a')::uuid and territory_id=current_setting('test.cycle')::uuid),'append only revisions; failure attempts never append');
