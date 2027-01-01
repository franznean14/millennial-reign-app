\set ON_ERROR_STOP on
BEGIN;
CREATE ROLE cong_field_test_owner NOLOGIN;
-- Use disposable transaction-local schema on isolated cluster only.
CREATE ROLE anon NOLOGIN;
CREATE ROLE authenticated NOLOGIN;
CREATE SCHEMA auth;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$SELECT nullif(current_setting('test.uid',true),'')::uuid$$;
CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $$SELECT coalesce(nullif(current_setting('test.claims',true),''),'{}')::jsonb$$;
CREATE TABLE auth.sessions(id uuid PRIMARY KEY,user_id uuid NOT NULL);
CREATE TABLE auth.mfa_factors(user_id uuid NOT NULL,status text NOT NULL);
CREATE TABLE public.congregations(id uuid PRIMARY KEY,business_witnessing_enabled boolean NOT NULL DEFAULT false);
CREATE TABLE public.business_participants(user_id uuid NOT NULL,congregation_id uuid NOT NULL,active boolean NOT NULL);
CREATE TABLE public.profiles(id uuid PRIMARY KEY,congregation_id uuid,is_congregation_guest boolean NOT NULL DEFAULT false);
CREATE TABLE public.daily_records(id uuid PRIMARY KEY DEFAULT gen_random_uuid(),user_id uuid REFERENCES public.profiles(id) ON DELETE CASCADE NOT NULL,date date NOT NULL,hours numeric NOT NULL DEFAULT 0,bible_studies text[] NOT NULL DEFAULT '{}',note text,UNIQUE(user_id,date));
CREATE TABLE public.business_establishments(id uuid PRIMARY KEY,congregation_id uuid NOT NULL,is_deleted boolean NOT NULL DEFAULT false,is_archived boolean NOT NULL DEFAULT false);
CREATE TYPE public.householder_status_t AS ENUM('interested','bible_study');
CREATE TABLE public.householders(id uuid PRIMARY KEY,congregation_id uuid NOT NULL,establishment_id uuid,publisher_id uuid NOT NULL,is_deleted boolean NOT NULL DEFAULT false,is_archived boolean NOT NULL DEFAULT false,name text NOT NULL DEFAULT 'Fixture',statuses public.householder_status_t[] NOT NULL DEFAULT ARRAY['interested']::public.householder_status_t[]);
CREATE TABLE public.calls(id uuid PRIMARY KEY,congregation_id uuid NOT NULL,establishment_id uuid,householder_id uuid,note text,publisher_id uuid,visit_date date NOT NULL);
CREATE FUNCTION public.is_business_enabled() RETURNS boolean LANGUAGE sql AS $$SELECT false$$;
CREATE FUNCTION public.is_business_participant() RETURNS boolean LANGUAGE sql AS $$SELECT false$$;
ALTER TABLE public.daily_records ENABLE ROW LEVEL SECURITY;
CREATE POLICY own ON public.daily_records FOR ALL TO authenticated USING(user_id=auth.uid()) WITH CHECK(user_id=auth.uid());
GRANT SELECT,INSERT,UPDATE,DELETE ON public.daily_records TO authenticated;
GRANT USAGE ON SCHEMA auth TO authenticated;
CREATE FUNCTION public.add_bible_study_with_visit(date,uuid,uuid,text,uuid) RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER AS $$BEGIN INSERT INTO public.daily_records(user_id,date,bible_studies) VALUES(auth.uid(),$1,ARRAY['visit:legacy']) ON CONFLICT(user_id,date) DO UPDATE SET bible_studies=array_append(public.daily_records.bible_studies,'visit:legacy'); RETURN true; END$$;
CREATE FUNCTION public.delete_bible_study_with_visit(uuid,date) RETURNS boolean LANGUAGE sql AS $$SELECT true$$;
\ir ../supabase/migrations/20270101134630_field_service_version_contract.sql
INSERT INTO public.congregations VALUES('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa');
INSERT INTO public.profiles VALUES('11111111-1111-4111-8111-111111111111','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false),('22222222-2222-4222-8222-222222222222','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false);
INSERT INTO public.householders(id,congregation_id,establishment_id,publisher_id,is_deleted,is_archived) VALUES('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',NULL,'11111111-1111-4111-8111-111111111111',false,false),('ffffffff-ffff-4fff-8fff-ffffffffffff','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',NULL,'22222222-2222-4222-8222-222222222222',false,false);
INSERT INTO auth.sessions VALUES('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','11111111-1111-4111-8111-111111111111'),('cccccccc-cccc-4ccc-8ccc-cccccccccccc','22222222-2222-4222-8222-222222222222');
INSERT INTO public.daily_records(user_id,date,hours,bible_studies,note) VALUES('11111111-1111-4111-8111-111111111111','2026-12-20',2.125,ARRAY['visit:abc','contact:def','householder:xyz'],'original');
SET LOCAL ROLE authenticated;
SELECT set_config('test.uid','11111111-1111-4111-8111-111111111111',true);
SELECT set_config('test.claims','{"role":"authenticated","aal":"aal1","session_id":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"}',true);
DO $$
DECLARE s jsonb; w uuid:='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'; denied boolean:=false;
BEGIN
 s:=public.read_field_service_day('2026-12-20',w);
 IF s->>'revision'<>'1' OR (s->>'writes_enabled')::boolean THEN RAISE EXCEPTION 'initial read wrong %',s; END IF;
 BEGIN PERFORM public.write_field_service_day('2026-12-20',w,'1',gen_random_uuid(),3,ARRAY['visit:abc','contact:def','householder:xyz'],'original'); EXCEPTION WHEN insufficient_privilege THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'gate bypass'; END IF;
 UPDATE public.daily_records SET note='legacy writer' WHERE date='2026-12-20';
 IF public.read_field_service_day('2026-12-20',w)->>'revision'<>'2' THEN RAISE EXCEPTION 'legacy revision not bumped'; END IF;
END $$;
RESET ROLE;
UPDATE cong_field_private.config SET writes_enabled=true;
SET LOCAL ROLE authenticated;
DO $$
DECLARE denied boolean:=false; w uuid:='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
BEGIN
 IF (public.read_field_service_day('2026-12-20',w)->>'writes_enabled')::boolean THEN RAISE EXCEPTION 'legacy still accessible'; END IF;
 BEGIN PERFORM public.write_field_service_day('2026-12-20',w,'2',gen_random_uuid(),3,ARRAY['visit:abc','contact:def','householder:xyz'],'original'); EXCEPTION WHEN insufficient_privilege THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'legacy write safety bypass'; END IF;
END $$;
RESET ROLE;
INSERT INTO cong_field_private.enabled_owners VALUES('11111111-1111-4111-8111-111111111111');
DO $$ DECLARE denied boolean:=false; BEGIN
 BEGIN UPDATE public.daily_records SET note='privileged overwrite' WHERE date='2026-12-20'; EXCEPTION WHEN insufficient_privilege THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'privileged DML bypass'; END IF;
 denied:=false;
 BEGIN TRUNCATE public.daily_records; EXCEPTION WHEN insufficient_privilege THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'privileged truncate bypass'; END IF;
END $$;
SET LOCAL ROLE authenticated;
DO $$
DECLARE denied boolean:=false;
BEGIN
 IF NOT has_table_privilege('authenticated','public.daily_records','UPDATE') THEN RAISE EXCEPTION 'legacy grants were unexpectedly revoked'; END IF;
 IF NOT (public.read_field_service_day('2026-12-20')->>'writes_enabled')::boolean THEN RAISE EXCEPTION 'pilot not enabled'; END IF;
 BEGIN UPDATE public.daily_records SET note='legacy stale note' WHERE date='2026-12-20'; EXCEPTION WHEN insufficient_privilege THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'legacy direct write bypass'; END IF;
 denied:=false;
 BEGIN PERFORM public.add_bible_study_with_visit('2026-12-20',NULL,NULL,NULL,NULL); EXCEPTION WHEN insufficient_privilege THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'legacy definer bypass'; END IF;
END $$;
SELECT set_config('test.uid','22222222-2222-4222-8222-222222222222',true);
SELECT set_config('test.claims','{"role":"authenticated","aal":"aal1","session_id":"cccccccc-cccc-4ccc-8ccc-cccccccccccc"}',true);
DO $$ DECLARE denied boolean:=false; BEGIN
 IF (public.read_field_service_day('2026-12-20')->>'writes_enabled')::boolean THEN RAISE EXCEPTION 'unselected owner activated'; END IF;
 INSERT INTO public.daily_records(user_id,date,hours,note) VALUES(auth.uid(),'2026-12-23',1,'legacy other user');
 UPDATE public.daily_records SET hours=2 WHERE date='2026-12-23';
 PERFORM public.add_bible_study_with_visit('2026-12-23',NULL,NULL,NULL,NULL);
 IF public.read_field_service_day('2026-12-23')#>>'{record,hours}'<>'2' THEN RAISE EXCEPTION 'other legacy writer broken'; END IF;
 IF public.read_field_service_day('2026-12-23')#>>'{record,bible_studies,0}'<>'visit:legacy' THEN RAISE EXCEPTION 'other legacy visit broken'; END IF;
 BEGIN PERFORM public.write_field_service_day('2026-12-23','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','3',gen_random_uuid(),3,'{}',NULL); EXCEPTION WHEN insufficient_privilege THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'other owner versioned write enabled'; END IF;
END $$;
SELECT set_config('test.uid','11111111-1111-4111-8111-111111111111',true);
SELECT set_config('test.claims','{"role":"authenticated","aal":"aal1","session_id":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"}',true);
DO $$
DECLARE w uuid:='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'; rid uuid:=gen_random_uuid(); day date:='2026-12-20'; refs text[]:=ARRAY['visit:abc','contact:def','householder:xyz']; s jsonb; t jsonb; denied boolean:=false;
BEGIN
 IF NOT (public.read_field_service_day(day,w)->>'writes_enabled')::boolean THEN RAISE EXCEPTION 'pilot gate not open'; END IF;
 s:=public.write_field_service_day(day,w,'2',rid,3.125,refs,'legacy writer');
 IF s->>'outcome'<>'saved' OR s->>'revision'<>'3' OR s#>>'{record,hours}'<>'3.125' THEN RAISE EXCEPTION 'write failed %',s; END IF;
 t:=public.write_field_service_day(day,w,'2',rid,3.125,refs,'legacy writer');
 IF t<>s THEN RAISE EXCEPTION 'retry mismatch'; END IF;
 BEGIN PERFORM public.write_field_service_day(day,w,'2',rid,4.125,refs,'legacy writer'); EXCEPTION WHEN invalid_parameter_value THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'idempotency key misuse'; END IF;
 t:=public.write_field_service_day(day,w,'2',gen_random_uuid(),2.125,refs,'web stale');
 IF t->>'outcome'<>'conflict' OR t#>>'{record,hours}'<>'3.125' THEN RAISE EXCEPTION 'stale save accepted'; END IF;
 t:=public.write_field_service_day(day,w,'3',gen_random_uuid(),3.125,refs,'web reviewed');
 IF t->>'revision'<>'4' THEN RAISE EXCEPTION 'reviewed edit missed'; END IF;
 t:=public.write_field_service_day(day,w,'4',gen_random_uuid(),0,'{}',NULL,true);
 IF t->>'outcome'<>'linked_studies_locked' THEN RAISE EXCEPTION 'linked studies lost'; END IF;
 t:=public.write_field_service_day('2026-12-21',w,'0',gen_random_uuid(),1,ARRAY['Plain text'],'note');
 IF t->>'revision'<>'1' THEN RAISE EXCEPTION 'create failed'; END IF;
 t:=public.write_field_service_day('2026-12-21',w,'1',gen_random_uuid(),0,'{}',NULL,true);
 IF t->>'revision'<>'2' OR t->'record'<>'null'::jsonb THEN RAISE EXCEPTION 'delete failed'; END IF;
 t:=public.write_field_service_day('2026-12-21',w,'1',gen_random_uuid(),2,'{}',NULL);
 IF t->>'outcome'<>'conflict' THEN RAISE EXCEPTION 'stale recreate accepted'; END IF;
 denied:=false;
 BEGIN PERFORM public.read_field_service_day(day,'dddddddd-dddd-4ddd-8ddd-dddddddddddd'); EXCEPTION WHEN insufficient_privilege THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'workspace mismatch bypass'; END IF;
END $$;
DO $$
DECLARE w uuid:='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'; day date:='2026-12-22'; c uuid:='eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee'; other uuid:='ffffffff-ffff-4fff-8fff-ffffffffffff'; v uuid:=gen_random_uuid(); rid uuid:=gen_random_uuid(); s jsonb; t jsonb; denied boolean:=false;
BEGIN
 s:=public.write_field_service_visit(day,w,'0',rid,v,c,NULL,false);
 IF s->>'outcome'<>'saved' OR s->>'revision'<>'1' OR s#>>'{record,bible_studies,0}'<>'visit:'||v::text THEN RAISE EXCEPTION 'visit create failed %',s; END IF;
 t:=public.write_field_service_visit(day,w,'0',rid,v,c,NULL,false);
 IF t<>s THEN RAISE EXCEPTION 'visit retry mismatch'; END IF;
 t:=public.write_field_service_visit(day,w,'0',gen_random_uuid(),v,NULL,NULL,true);
 IF t->>'outcome'<>'conflict' THEN RAISE EXCEPTION 'stale visit delete accepted'; END IF;
 t:=public.write_field_service_day(day,w,'1',gen_random_uuid(),3.25,ARRAY['visit:'||v::text],'keep');
 IF t->>'revision'<>'2' THEN RAISE EXCEPTION 'day scalar update failed'; END IF;
 t:=public.write_field_service_visit(day,w,'2',gen_random_uuid(),v,NULL,NULL,true);
 IF t->>'revision'<>'3' OR t#>>'{record,hours}'<>'3.25' OR t#>>'{record,note}'<>'keep' OR t#>'{record,bible_studies}'<>'[]'::jsonb THEN RAISE EXCEPTION 'visit delete lost scalar data %',t; END IF;
 BEGIN PERFORM public.write_field_service_visit(day,w,'3',gen_random_uuid(),gen_random_uuid(),other,NULL,false); EXCEPTION WHEN insufficient_privilege THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'another publisher contact accepted'; END IF;
 t:=public.write_field_service_visit(day,w,'3',gen_random_uuid(),gen_random_uuid(),gen_random_uuid(),NULL,false,'Synthetic typed contact');
 IF t->>'outcome'<>'saved' OR t->>'revision'<>'4' THEN RAISE EXCEPTION 'atomic typed contact/visit create failed'; END IF;
END $$;
RESET ROLE;
-- Shared BWI permission checked inside linked transaction; revoke it and
-- ensure a fresh same-owner request cannot create another linked visit.
UPDATE public.congregations SET business_witnessing_enabled=true;
INSERT INTO public.business_participants VALUES('11111111-1111-4111-8111-111111111111','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',true);
INSERT INTO public.business_establishments VALUES('abababab-abab-4bab-8bab-abababababab','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',false,false);
INSERT INTO public.householders(id,congregation_id,establishment_id,publisher_id) VALUES('bcbcbcbc-bcbc-4cbc-8cbc-bcbcbcbcbcbc','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','abababab-abab-4bab-8bab-abababababab','22222222-2222-4222-8222-222222222222');
SET LOCAL ROLE authenticated;
DO $$ DECLARE s jsonb; BEGIN
 s:=public.write_field_service_visit('2026-12-24','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','0',gen_random_uuid(),'cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd','bcbcbcbc-bcbc-4cbc-8cbc-bcbcbcbcbcbc','abababab-abab-4bab-8bab-abababababab',false);
 IF s->>'outcome'<>'saved' THEN RAISE EXCEPTION 'authorized business contact rejected'; END IF;
END $$;
RESET ROLE;
-- General Calls deletion also atomically removes exact reference even by a
-- role that can delete the call. Verify no stale replacement of other fields.
DELETE FROM public.calls WHERE id='cdcdcdcd-cdcd-4dcd-8dcd-cdcdcdcdcdcd';
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.daily_records WHERE date='2026-12-24' AND cardinality(bible_studies)<>0) THEN RAISE EXCEPTION 'general call deletion left a linked reference'; END IF;
END $$;
UPDATE public.business_participants SET active=false;
SET LOCAL ROLE authenticated;
DO $$ DECLARE denied boolean:=false; BEGIN
 BEGIN PERFORM public.write_field_service_visit('2026-12-24','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','2',gen_random_uuid(),gen_random_uuid(),'bcbcbcbc-bcbc-4cbc-8cbc-bcbcbcbcbcbc','abababab-abab-4bab-8bab-abababababab',false); EXCEPTION WHEN insufficient_privilege THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'revoked BWI membership accepted'; END IF;
END $$;
RESET ROLE;
UPDATE cong_field_private.config SET writes_enabled=false;
SET LOCAL ROLE authenticated;
DO $$ DECLARE denied boolean:=false; BEGIN
 IF NOT public.field_service_pilot_enabled() OR (public.read_field_service_day('2026-12-20')->>'writes_enabled')::boolean THEN RAISE EXCEPTION 'paused mode capability wrong'; END IF;
 BEGIN UPDATE public.daily_records SET note='stale rollback attempt' WHERE date='2026-12-20'; EXCEPTION WHEN insufficient_privilege THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'master off reopened stale writer'; END IF;
END $$;
RESET ROLE;
UPDATE cong_field_private.config SET writes_enabled=true;
INSERT INTO auth.mfa_factors VALUES('11111111-1111-4111-8111-111111111111','verified');
SET LOCAL ROLE authenticated;
DO $$
DECLARE denied boolean:=false;
BEGIN
 BEGIN PERFORM public.read_field_service_day('2026-12-20'); EXCEPTION WHEN insufficient_privilege THEN denied:=true; END;
 IF NOT denied THEN RAISE EXCEPTION 'MFA bypass'; END IF;
END $$;
SELECT set_config('test.claims','{"role":"authenticated","aal":"aal2","session_id":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"}',true);
DO $$ BEGIN IF public.read_field_service_day('2026-12-20')->>'revision'<>'4' THEN RAISE EXCEPTION 'AAL2 denied'; END IF; END $$;
SELECT set_config('test.uid','22222222-2222-4222-8222-222222222222',true);
SELECT set_config('test.claims','{"role":"authenticated","aal":"aal1","session_id":"cccccccc-cccc-4ccc-8ccc-cccccccccccc"}',true);
DO $$ BEGIN IF public.read_field_service_day('2026-12-20')->'record'<>'null'::jsonb THEN RAISE EXCEPTION 'cross owner disclosure'; END IF; END $$;
RESET ROLE;
DELETE FROM auth.sessions WHERE user_id='22222222-2222-4222-8222-222222222222';
SET LOCAL ROLE authenticated;
DO $$ DECLARE denied boolean:=false; BEGIN BEGIN PERFORM public.read_field_service_day('2026-12-20'); EXCEPTION WHEN insufficient_privilege THEN denied:=true; END; IF NOT denied THEN RAISE EXCEPTION 'revoked session accepted'; END IF; END $$;
RESET ROLE;
SELECT 'PASS: per-owner capability, unchanged legacy/direct/definer grants for other owner, opted-in legacy/direct/definer/privileged DML and truncate rejection, exact decimal and linked refs, compound visit add/delete, conflict, tombstone, idempotency, owner/workspace/MFA/session checks';
ROLLBACK;
