\set ON_ERROR_STOP on
CREATE ROLE anon;
CREATE ROLE authenticated;
CREATE SCHEMA auth;
CREATE SCHEMA cong_field_private;
CREATE TABLE auth.users(id uuid PRIMARY KEY,email_confirmed_at timestamptz,is_anonymous bool);
CREATE TABLE auth.sessions(id uuid PRIMARY KEY,user_id uuid NOT NULL REFERENCES auth.users);
CREATE TABLE auth.mfa_factors(user_id uuid,status text);
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$SELECT nullif(current_setting('test.uid',true),'')::uuid$$;
CREATE FUNCTION auth.jwt() RETURNS jsonb LANGUAGE sql STABLE AS $$SELECT coalesce(nullif(current_setting('test.jwt',true),'')::jsonb,'{}')$$;
CREATE TABLE public.congregations(id uuid PRIMARY KEY,business_witnessing_enabled boolean NOT NULL DEFAULT true);
CREATE TABLE public.profiles(id uuid PRIMARY KEY,congregation_id uuid REFERENCES public.congregations,is_congregation_guest bool NOT NULL DEFAULT false);
CREATE TYPE public.householder_status_t AS ENUM ('potential','interested','return_visit','bible_study','do_not_call','moved_branch','resigned');
CREATE TABLE public.householders(id uuid PRIMARY KEY,congregation_id uuid NOT NULL REFERENCES public.congregations,publisher_id uuid REFERENCES public.profiles,establishment_id uuid,name text NOT NULL,statuses public.householder_status_t[] NOT NULL,note text,lat numeric(9,6),lng numeric(11,8),is_archived bool NOT NULL DEFAULT false,is_deleted bool NOT NULL DEFAULT false,deleted_at timestamptz,deleted_by uuid);
CREATE TABLE public.calls(id uuid PRIMARY KEY,congregation_id uuid NOT NULL REFERENCES public.congregations,establishment_id uuid,householder_id uuid REFERENCES public.householders ON DELETE SET NULL,publisher_id uuid REFERENCES public.profiles,partner_id uuid REFERENCES public.profiles,publisher_guest_name text,partner_guest_name text,visit_date date NOT NULL DEFAULT CURRENT_DATE,note text);
CREATE TABLE public.call_todos(id uuid PRIMARY KEY,congregation_id uuid REFERENCES public.congregations,establishment_id uuid,householder_id uuid REFERENCES public.householders ON DELETE SET NULL,call_id uuid REFERENCES public.calls ON DELETE CASCADE,publisher_id uuid REFERENCES public.profiles,partner_id uuid REFERENCES public.profiles,publisher_guest_name text,partner_guest_name text,body text,is_done bool NOT NULL DEFAULT false,deadline_date date,created_at timestamptz NOT NULL DEFAULT now());

CREATE TABLE public.business_establishments(id uuid PRIMARY KEY,congregation_id uuid NOT NULL REFERENCES public.congregations,name text NOT NULL,area text,floor text,description text,note text,statuses text[] NOT NULL,publisher_id uuid,lat numeric,lng numeric,is_archived bool NOT NULL DEFAULT false,is_deleted bool NOT NULL DEFAULT false,updated_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE public.business_participants(congregation_id uuid REFERENCES public.congregations,user_id uuid REFERENCES public.profiles,active bool NOT NULL DEFAULT true,PRIMARY KEY(congregation_id,user_id));
\i :verify_owner_fixture
\ir ../supabase/migrations/20270102162000_bwi_row_actions.sql
CREATE FUNCTION public.assert_true(ok bool,context text) RETURNS void LANGUAGE plpgsql AS $$BEGIN IF ok IS DISTINCT FROM true THEN RAISE EXCEPTION 'failed: %',context; END IF; END$$;
CREATE FUNCTION public.assert_error(sqltext text,expected text,label text) RETURNS void LANGUAGE plpgsql AS $$BEGIN
  EXECUTE sqltext; RAISE EXCEPTION 'expected error: %',label;
EXCEPTION WHEN OTHERS THEN IF SQLSTATE<>expected THEN RAISE EXCEPTION 'wrong error % for % (%): %',SQLSTATE,label,expected,SQLERRM; END IF; END$$;
CREATE FUNCTION public.actor(a uuid) RETURNS void LANGUAGE sql AS $$SELECT set_config('test.uid',a::text,false),set_config('test.jwt',jsonb_build_object('role','authenticated','aal','aal1','session_id',a,'is_anonymous',false)::text,false)$$;
INSERT INTO public.congregations(id) VALUES ('00000000-0000-0000-0000-000000000010'),('00000000-0000-0000-0000-000000000020');
INSERT INTO auth.users VALUES ('00000000-0000-0000-0000-000000000001',now(),false),('00000000-0000-0000-0000-000000000002',now(),false),('00000000-0000-0000-0000-000000000003',now(),false);
INSERT INTO auth.sessions SELECT id,id FROM auth.users;
INSERT INTO public.profiles VALUES ('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000010',false),('00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000010',false),('00000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000020',false);

\set ws '00000000-0000-0000-0000-000000000010'
\set foreign '00000000-0000-0000-0000-000000000020'
\set actor '00000000-0000-0000-0000-000000000001'
\set est '00000000-0000-0000-0000-000000000101'
\set foreign_est '00000000-0000-0000-0000-000000000102'
\set contact '00000000-0000-0000-0000-000000000111'
\set other_contact '00000000-0000-0000-0000-000000000112'
\set call '00000000-0000-0000-0000-000000000121'
\set todo '00000000-0000-0000-0000-000000000122'
\set op1 '00000000-0000-0000-0000-000000000201'
\set op2 '00000000-0000-0000-0000-000000000202'
\set op3 '00000000-0000-0000-0000-000000000203'
\set op4 '00000000-0000-0000-0000-000000000204'
\set op5 '00000000-0000-0000-0000-000000000205'
\set base '{"name":"Example","area":"","floor":"","description":"","note":"","statuses":["for_scouting","personal_territory"]}'
\set revised '{"name":"New Name","area":"Mall","floor":"2","description":"Description","note":"note","statuses":["for_scoring","personal_territory"]}'
\set good '{"name":"New Name","area":"Mall","floor":"2","description":"Description","note":"note","statuses":["for_follow_up","personal_territory"]}'
\set hh '{"name":"Contact","note":"","statuses":["interested"]}'
\set changed '{"name":"Renamed Contact","note":"note","statuses":["return_visit"]}'
INSERT INTO public.business_establishments(id,congregation_id,name,statuses,publisher_id,lat,lng) VALUES(:'est',:'ws','Example',ARRAY['for_scouting','personal_territory'],:'actor',1,2),(:'foreign_est',:'foreign','Foreign',ARRAY['for_scouting'],NULL,NULL,NULL);
INSERT INTO public.householders(id,congregation_id,establishment_id,name,statuses,publisher_id) VALUES(:'other_contact',:'foreign',:'foreign_est','Foreign contact',ARRAY['potential'::public.householder_status_t],NULL);
SELECT public.assert_true(NOT has_function_privilege('anon','public.apply_bwi_row_action(uuid,text,uuid,uuid,uuid,uuid,jsonb,jsonb)','execute'),'anon denied');
SELECT public.assert_true(NOT has_table_privilege('authenticated','cong_bwi_private.receipts','select'),'receipts private');
SELECT public.actor(:'actor');
SET ROLE authenticated;
SELECT public.assert_error(format('SELECT public.apply_bwi_row_action(%L,%L,%L,%L,%L,NULL,%L,%L)',:'ws','establishment',:'est',:'op1',:'est',:'base',:'good'),'42501','nonparticipant denied');
RESET ROLE;
INSERT INTO public.business_participants VALUES(:'ws',:'actor',true);
SET ROLE authenticated;
SELECT public.assert_error(format('SELECT public.apply_bwi_row_action(%L,%L,%L,%L,%L,NULL,%L,%L)',:'ws','establishment',:'est',:'op1',:'est',:'base',:'revised'),'22023','unknown status denied');
SELECT public.assert_true(public.apply_bwi_row_action(:'ws','establishment',:'est',:'op1',:'est',NULL,:'base',:'good')->>'outcome'='saved','edit establishment');
SELECT public.assert_true(public.apply_bwi_row_action(:'ws','establishment',:'est',:'op1',:'est',NULL,:'base',:'good')->>'outcome'='saved','same request retry');
SELECT public.assert_error(format('SELECT public.apply_bwi_row_action(%L,%L,%L,%L,%L,NULL,%L,%L)',:'ws','establishment',:'est',:'op1',:'est',:'base',:'revised'),'22023','request ID cannot be reused with another payload');
SELECT public.assert_error(format('SELECT public.apply_bwi_row_action(%L,%L,%L,%L,%L,NULL,%L,%L)',:'ws','establishment',:'est',:'op2',:'est',:'base',:'good'),'40001','stale edit');
SELECT public.assert_true(public.apply_bwi_row_action(:'ws','contact',:'contact',:'op2',:'est',NULL,NULL,:'hh')->>'outcome'='saved','new contact');
SELECT public.assert_true(public.apply_bwi_row_action(:'ws','contact',:'contact',:'op3',:'est',:'contact',:'hh',:'changed')->>'outcome'='saved','edit contact');
SELECT public.assert_true(public.apply_bwi_row_action(:'ws','visit',:'call',:'op4',:'est',:'contact',NULL,'{"visit_date":"2027-01-02","note":"call"}')->>'outcome'='saved','new linked call');
SELECT public.assert_true(public.apply_bwi_row_action(:'ws','todo',:'todo',:'op5',:'est',NULL,NULL,'{"body":"task","deadline_date":null}')->>'outcome'='saved','new standalone todo');
SELECT public.assert_error(format('SELECT public.apply_bwi_row_action(%L,%L,gen_random_uuid(),gen_random_uuid(),%L,%L,NULL,%L)',:'ws','visit',:'est',:'other_contact','{"visit_date":"2027-01-02","note":"call"}'),'42501','foreign contact denied');
SELECT public.assert_error(format('SELECT public.apply_bwi_row_action(%L,%L,gen_random_uuid(),gen_random_uuid(),%L,NULL,NULL,%L)',:'ws','contact',:'foreign_est',:'hh'),'42501','foreign establishment denied');
SELECT public.assert_error(format('SELECT public.apply_bwi_row_action(%L,%L,gen_random_uuid(),gen_random_uuid(),%L,NULL,NULL,%L)',:'foreign','contact',:'foreign_est',:'hh'),'42501','foreign congregation denied');
SELECT public.assert_error(format('SELECT public.apply_bwi_row_action(%L,%L,gen_random_uuid(),gen_random_uuid(),%L,NULL,NULL,%L)',:'ws','contact',:'est','{"name":"No reassignment","note":"","statuses":["interested"],"publisher_id":"00000000-0000-0000-0000-000000000002"}'),'22023','ownership smuggling denied');
RESET ROLE;
SELECT public.assert_true((SELECT name='New Name' AND publisher_id=:'actor' AND lat=1 AND lng=2 FROM public.business_establishments WHERE id=:'est'),'metadata retained');
SELECT public.assert_true((SELECT name='Renamed Contact' AND congregation_id=:'ws' AND establishment_id=:'est' AND publisher_id=:'actor' FROM public.householders WHERE id=:'contact'),'contact linked');
SELECT public.assert_true((SELECT establishment_id=:'est' AND householder_id=:'contact' AND publisher_id=:'actor' AND partner_id IS NULL FROM public.calls WHERE id=:'call'),'call linked');
SELECT public.assert_true((SELECT establishment_id=:'est' AND householder_id IS NULL AND publisher_id=:'actor' AND call_id IS NULL FROM public.call_todos WHERE id=:'todo'),'todo linked');
SELECT public.assert_true((SELECT count(*)=5 FROM cong_bwi_private.receipts),'unique receipts');
UPDATE public.business_participants SET active=false WHERE user_id=:'actor';
SET ROLE authenticated;
SELECT public.assert_error(format('SELECT public.apply_bwi_row_action(%L,%L,%L,%L,%L,NULL,%L,%L)',:'ws','establishment',:'est',:'op1',:'est',:'base',:'good'),'42501','revoked retry denied');
RESET ROLE;
UPDATE public.business_participants SET active=true WHERE user_id=:'actor';
UPDATE public.profiles SET is_congregation_guest=true WHERE id=:'actor';
SET ROLE authenticated;
SELECT public.assert_error(format('SELECT public.apply_bwi_row_action(%L,%L,%L,%L,%L,NULL,%L,%L)',:'ws','establishment',:'est',:'op1',:'est',:'base',:'good'),'42501','guest denied');
RESET ROLE;
UPDATE public.profiles SET is_congregation_guest=false WHERE id=:'actor';
UPDATE public.congregations SET business_witnessing_enabled=false WHERE id=:'ws';
SET ROLE authenticated;
SELECT public.assert_error(format('SELECT public.apply_bwi_row_action(%L,%L,%L,%L,%L,NULL,%L,%L)',:'ws','establishment',:'est',:'op1',:'est',:'base',:'good'),'42501','disabled feature denied');
RESET ROLE;
UPDATE public.congregations SET business_witnessing_enabled=true WHERE id=:'ws';
UPDATE public.business_establishments SET is_archived=true WHERE id=:'est';
SET ROLE authenticated;
SELECT public.assert_error(format('SELECT public.apply_bwi_row_action(%L,%L,gen_random_uuid(),gen_random_uuid(),%L,NULL,NULL,%L)',:'ws','contact',:'est',:'hh'),'42501','archived parent denied');
RESET ROLE;
UPDATE public.business_establishments SET is_archived=false WHERE id=:'est';
INSERT INTO auth.mfa_factors VALUES(:'actor','verified');
SET ROLE authenticated;
SELECT public.assert_error(format('SELECT public.apply_bwi_row_action(%L,%L,%L,%L,%L,NULL,%L,%L)',:'ws','establishment',:'est',:'op1',:'est',:'base',:'good'),'42501','MFA verified requires stronger session');
RESET ROLE;
DELETE FROM auth.mfa_factors;
SELECT 'BWI row action tests passed';
