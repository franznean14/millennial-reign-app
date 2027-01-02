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
CREATE TABLE public.congregations(id uuid PRIMARY KEY);
CREATE TABLE public.profiles(id uuid PRIMARY KEY,congregation_id uuid REFERENCES public.congregations,is_congregation_guest bool NOT NULL DEFAULT false);
CREATE TYPE public.householder_status_t AS ENUM ('potential','interested','return_visit','bible_study','do_not_call','moved_branch','resigned');
CREATE TABLE public.householders(id uuid PRIMARY KEY,congregation_id uuid NOT NULL REFERENCES public.congregations,publisher_id uuid REFERENCES public.profiles,establishment_id uuid,name text NOT NULL,statuses public.householder_status_t[] NOT NULL,note text,lat numeric(9,6),lng numeric(11,8),is_archived bool NOT NULL DEFAULT false,is_deleted bool NOT NULL DEFAULT false,deleted_at timestamptz,deleted_by uuid);
CREATE TABLE public.calls(id uuid PRIMARY KEY,congregation_id uuid NOT NULL REFERENCES public.congregations,establishment_id uuid,householder_id uuid REFERENCES public.householders ON DELETE SET NULL,publisher_id uuid REFERENCES public.profiles,partner_id uuid REFERENCES public.profiles,publisher_guest_name text,partner_guest_name text,visit_date date NOT NULL DEFAULT CURRENT_DATE,note text);
CREATE TABLE public.call_todos(id uuid PRIMARY KEY,congregation_id uuid REFERENCES public.congregations,establishment_id uuid,householder_id uuid REFERENCES public.householders ON DELETE SET NULL,call_id uuid REFERENCES public.calls ON DELETE CASCADE,publisher_id uuid REFERENCES public.profiles,partner_id uuid REFERENCES public.profiles,publisher_guest_name text,partner_guest_name text,body text,is_done bool NOT NULL DEFAULT false,deadline_date date,created_at timestamptz NOT NULL DEFAULT now());
CREATE TABLE public.daily_records(id uuid PRIMARY KEY,user_id uuid,bible_studies text[] NOT NULL DEFAULT '{}');
-- The current production verification helper, included verbatim via runner.
\i :verify_owner_fixture
\ir ../supabase/migrations/20270102082730_personal_ministry_offline_candidate.sql

CREATE FUNCTION public.assert_true(ok bool,context text) RETURNS void LANGUAGE plpgsql AS $$BEGIN IF ok IS DISTINCT FROM true THEN RAISE EXCEPTION 'failed: %',context; END IF; END$$;
CREATE FUNCTION public.assert_error(sqltext text,expected text,label text) RETURNS void LANGUAGE plpgsql AS $$BEGIN
  EXECUTE sqltext; RAISE EXCEPTION 'expected error: %',label;
EXCEPTION WHEN OTHERS THEN IF SQLSTATE<>expected THEN RAISE EXCEPTION 'wrong error % for % (%): %',SQLSTATE,label,expected,SQLERRM; END IF; END$$;
CREATE FUNCTION public.actor(a uuid) RETURNS void LANGUAGE sql AS $$SELECT set_config('test.uid',a::text,false),set_config('test.jwt',jsonb_build_object('role','authenticated','aal','aal1','session_id',a,'is_anonymous',false)::text,false)$$;
INSERT INTO public.congregations VALUES ('00000000-0000-0000-0000-000000000010'),('00000000-0000-0000-0000-000000000020');
INSERT INTO auth.users VALUES ('00000000-0000-0000-0000-000000000001',now(),false),('00000000-0000-0000-0000-000000000002',now(),false),('00000000-0000-0000-0000-000000000003',now(),false);
INSERT INTO auth.sessions SELECT id,id FROM auth.users;
INSERT INTO public.profiles VALUES ('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000010',false),('00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000010',false),('00000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000020',false);
SELECT public.assert_true(NOT has_function_privilege('anon','public.apply_personal_ministry_intent(uuid,text,uuid,uuid,jsonb,jsonb)','execute'),'anon deny');
SELECT public.assert_true(NOT has_table_privilege('authenticated','cong_ministry_private.receipts','select'),'receipt private');
SELECT public.actor('00000000-0000-0000-0000-000000000001');
\set ws '00000000-0000-0000-0000-000000000010'
\set contact '00000000-0000-0000-0000-000000000101'
\set call '00000000-0000-0000-0000-000000000102'
\set todo '00000000-0000-0000-0000-000000000103'
\set op1 '00000000-0000-0000-0000-000000000201'
\set op2 '00000000-0000-0000-0000-000000000202'
\set op3 '00000000-0000-0000-0000-000000000203'
\set op4 '00000000-0000-0000-0000-000000000204'
\set op5 '00000000-0000-0000-0000-000000000205'
\set op6 '00000000-0000-0000-0000-000000000206'
\set base '{"name":"Example","statuses":["interested"],"note":"","lat":null,"lng":null}'
\set revised '{"name":"Example Revised","statuses":["return_visit"],"note":"local","lat":null,"lng":null}'
SET ROLE authenticated;
SELECT public.assert_error(format('SELECT public.apply_personal_ministry_intent(%L,%L,%L,%L,NULL,%L)',:'ws','contact',:'contact',:'op1',:'base'),'42501','default disabled');
RESET ROLE;
INSERT INTO cong_ministry_private.enabled_owners VALUES ('00000000-0000-0000-0000-000000000001',:'ws');
SET ROLE authenticated;
SELECT public.assert_true((public.apply_personal_ministry_intent(:'ws','contact',:'contact',:'op1',NULL,:'base')->>'outcome')='saved','create');
SELECT public.assert_true((public.apply_personal_ministry_intent(:'ws','contact',:'contact',:'op1',NULL,:'base')->>'record_id')=:'contact','idempotent same payload');
SELECT public.assert_error(format('SELECT public.apply_personal_ministry_intent(%L,%L,%L,%L,NULL,%L)',:'ws','contact',:'contact',:'op1',:'revised'),'22023','request reuse');
SELECT public.assert_true((public.apply_personal_ministry_intent(:'ws','contact',:'contact',:'op2',:'base',:'revised')->>'outcome')='saved','edit contact');
SELECT public.assert_error(format('SELECT public.apply_personal_ministry_intent(%L,%L,%L,%L,%L,NULL)',:'ws','contact',:'contact',:'op3',:'base'),'40001','stale cached base');
SELECT public.assert_true((public.apply_personal_ministry_intent(:'ws','visit',:'call',:'op3',NULL,jsonb_build_object('contact_id',:'contact','visit_date','2027-01-02','note','visit'))->>'outcome')='saved','create call');
SELECT public.assert_true((public.apply_personal_ministry_intent(:'ws','todo',:'todo',:'op4',NULL,jsonb_build_object('contact_id',:'contact','call_id',:'call','body','task','is_done',false,'deadline_date',NULL))->>'outcome')='saved','create linked todo');
SELECT public.assert_error(format('SELECT public.apply_personal_ministry_intent(%L,%L,%L,%L,%L,NULL)',:'ws','contact',:'contact',:'op5',:'revised'),'23503','contact linked records');
SELECT public.assert_error(format('SELECT public.apply_personal_ministry_intent(%L,%L,%L,%L,%L,NULL)',:'ws','visit',:'call',:'op5',jsonb_build_object('contact_id',:'contact','visit_date','2027-01-02','note','visit')),'23503','call linked todo');
SELECT public.assert_true((public.apply_personal_ministry_intent(:'ws','todo',:'todo',:'op5',jsonb_build_object('contact_id',:'contact','call_id',:'call','body','task','is_done',false,'deadline_date',NULL),NULL)->>'outcome')='saved','delete todo');
SELECT public.assert_true((public.apply_personal_ministry_intent(:'ws','visit',:'call',:'op6',jsonb_build_object('contact_id',:'contact','visit_date','2027-01-02','note','visit'),NULL)->>'outcome')='saved','delete call');
SELECT public.assert_true((public.apply_personal_ministry_intent(:'ws','contact',:'contact','00000000-0000-0000-0000-000000000207',:'revised',NULL)->>'outcome')='saved','soft delete contact');
RESET ROLE;
SELECT public.assert_true((SELECT is_deleted AND deleted_by='00000000-0000-0000-0000-000000000001'::uuid FROM public.householders WHERE id=:'contact'),'soft delete owner retained');
SELECT public.assert_true((SELECT count(*)=7 FROM cong_ministry_private.receipts),'seven unique receipts');
-- Reject existing (even same congregation) non-owner and shared records.
INSERT INTO public.householders(id,congregation_id,publisher_id,name,statuses) VALUES ('00000000-0000-0000-0000-000000000111',:'ws','00000000-0000-0000-0000-000000000002','Example',ARRAY['interested'::public.householder_status_t]);
INSERT INTO public.householders(id,congregation_id,publisher_id,establishment_id,name,statuses) VALUES ('00000000-0000-0000-0000-000000000112',:'ws','00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000999','Example',ARRAY['interested'::public.householder_status_t]);
SET ROLE authenticated;
SELECT public.assert_error(format('SELECT public.apply_personal_ministry_intent(%L,%L,%L,%L,%L,%L)',:'ws','contact','00000000-0000-0000-0000-000000000111','00000000-0000-0000-0000-000000000208',:'base',:'revised'),'40001','foreign contact');
SELECT public.assert_error(format('SELECT public.apply_personal_ministry_intent(%L,%L,%L,%L,%L,%L)',:'ws','contact','00000000-0000-0000-0000-000000000112','00000000-0000-0000-0000-000000000208',:'base',:'revised'),'40001','BWI contact');
SELECT public.assert_error(format('SELECT public.apply_personal_ministry_intent(%L,%L,%L,%L,NULL,%L)',:'ws','visit','00000000-0000-0000-0000-000000000115','00000000-0000-0000-0000-000000000208',jsonb_build_object('contact_id','00000000-0000-0000-0000-000000000111','visit_date','2027-01-02','note','visit')),'42501','foreign parent');
SELECT public.assert_error(format('SELECT public.apply_personal_ministry_intent(%L,%L,%L,%L,NULL,%L)','00000000-0000-0000-0000-000000000020','contact',:'contact',:'op1',:'base'),'42501','wrong scope receipt');
RESET ROLE;
UPDATE public.profiles SET congregation_id='00000000-0000-0000-0000-000000000020' WHERE id='00000000-0000-0000-0000-000000000001';
UPDATE public.profiles SET congregation_id=:'ws' WHERE id='00000000-0000-0000-0000-000000000001';
SET ROLE authenticated;
SELECT public.assert_error(format('SELECT public.apply_personal_ministry_intent(%L,%L,%L,%L,NULL,%L)',:'ws','contact',:'contact',:'op1',:'base'),'42501','returning scope cannot replay receipt');
RESET ROLE;
INSERT INTO cong_ministry_private.enabled_owners VALUES ('00000000-0000-0000-0000-000000000001',:'ws');
INSERT INTO auth.mfa_factors VALUES ('00000000-0000-0000-0000-000000000001','verified');
SET ROLE authenticated;
SELECT public.assert_error(format('SELECT public.apply_personal_ministry_intent(%L,%L,%L,%L,NULL,%L)',:'ws','contact',:'contact',:'op1',:'base'),'42501','verified MFA requires AAL2');
RESET ROLE;
DELETE FROM auth.mfa_factors;
UPDATE auth.users SET email_confirmed_at=NULL WHERE id='00000000-0000-0000-0000-000000000001';
UPDATE auth.users SET email_confirmed_at=now() WHERE id='00000000-0000-0000-0000-000000000001';
SET ROLE authenticated;
SELECT public.assert_error(format('SELECT public.apply_personal_ministry_intent(%L,%L,%L,%L,NULL,%L)',:'ws','contact',:'contact',:'op1',:'base'),'42501','deconfirmation revokes pilot');
RESET ROLE;
SELECT 'personal ministry offline contract tests passed';
