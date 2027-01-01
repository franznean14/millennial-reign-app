-- Additive stage only. No write path activated or direct grants revoked.
-- Enablement requires separately verified web/offline cutover.
CREATE SCHEMA IF NOT EXISTS cong_field_private;
REVOKE ALL ON SCHEMA cong_field_private FROM PUBLIC, anon, authenticated;
CREATE TABLE cong_field_private.config (
  singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
  writes_enabled boolean NOT NULL DEFAULT false
);
INSERT INTO cong_field_private.config(singleton) VALUES(true);
-- Explicit pilot allowlist, empty by default. No client role can mutate it.
CREATE TABLE cong_field_private.enabled_owners (
  owner_id uuid PRIMARY KEY REFERENCES public.profiles(id) ON DELETE CASCADE
);
ALTER TABLE cong_field_private.enabled_owners ENABLE ROW LEVEL SECURITY;
CREATE TABLE cong_field_private.revisions (
  owner_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  day date NOT NULL,
  revision bigint NOT NULL CHECK(revision>0),
  PRIMARY KEY(owner_id,day)
);
CREATE TABLE cong_field_private.receipts (
  owner_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  request_id uuid NOT NULL,
  digest bytea NOT NULL,
  result jsonb NOT NULL,
  PRIMARY KEY(owner_id,request_id)
);
-- A private transaction-scoped admission is required for *every* row
-- mutation while the gate is on, including indirect/privileged DML.
CREATE TABLE cong_field_private.admissions (
  xid xid8 NOT NULL, owner_id uuid NOT NULL, day date NOT NULL,
  PRIMARY KEY(xid,owner_id,day)
);
ALTER TABLE cong_field_private.admissions ENABLE ROW LEVEL SECURITY;
ALTER TABLE cong_field_private.config ENABLE ROW LEVEL SECURITY;
ALTER TABLE cong_field_private.revisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE cong_field_private.receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA cong_field_private FROM PUBLIC, anon, authenticated;
CREATE FUNCTION cong_field_private.guard_legacy_write() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE enabled boolean; actor uuid; target_day date;
BEGIN
  SELECT writes_enabled INTO enabled FROM cong_field_private.config WHERE singleton FOR SHARE;
  actor:=CASE WHEN TG_OP='DELETE' THEN OLD.user_id ELSE NEW.user_id END;
  target_day:=CASE WHEN TG_OP='DELETE' THEN OLD.date ELSE NEW.date END;
  -- Preserve owner deletion cascades while ensuring no orphan revision.
  IF EXISTS(SELECT 1 FROM cong_field_private.enabled_owners WHERE owner_id=actor) AND NOT (TG_OP='DELETE' AND NOT EXISTS(SELECT 1 FROM public.profiles WHERE id=actor))
    AND NOT EXISTS(SELECT 1 FROM cong_field_private.admissions WHERE xid=pg_current_xact_id() AND owner_id=actor AND day=target_day)
  THEN RAISE EXCEPTION 'Use the versioned Field Service write contract' USING ERRCODE='42501'; END IF;
  RETURN CASE WHEN TG_OP='DELETE' THEN OLD ELSE NEW END;
END;
$$;
REVOKE ALL ON FUNCTION cong_field_private.guard_legacy_write() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER cong_field_admission_before_write BEFORE INSERT OR UPDATE OR DELETE ON public.daily_records
FOR EACH ROW EXECUTE FUNCTION cong_field_private.guard_legacy_write();
CREATE FUNCTION cong_field_private.guard_truncate() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF EXISTS(SELECT 1 FROM cong_field_private.enabled_owners)
  THEN RAISE EXCEPTION 'Cannot truncate versioned Field Service records' USING ERRCODE='42501'; END IF;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION cong_field_private.guard_truncate() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER cong_field_before_truncate BEFORE TRUNCATE ON public.daily_records
FOR EACH STATEMENT EXECUTE FUNCTION cong_field_private.guard_truncate();
-- Existing rows can start at revision zero. Record every committed change,
-- including legacy writers and delete tombstones, during additive staging.
CREATE FUNCTION cong_field_private.bump_revision() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF TG_OP = 'UPDATE' AND (OLD.user_id, OLD.date) IS DISTINCT FROM (NEW.user_id, NEW.date) THEN
    RAISE EXCEPTION 'Daily record ownership/date is immutable';
  END IF;
  -- A profile cascade can delete both tables; avoid recreating orphan state.
  IF EXISTS(SELECT 1 FROM public.profiles WHERE id=CASE WHEN TG_OP='DELETE' THEN OLD.user_id ELSE NEW.user_id END) THEN
    INSERT INTO cong_field_private.revisions(owner_id,day,revision)
    VALUES(CASE WHEN TG_OP='DELETE' THEN OLD.user_id ELSE NEW.user_id END,
           CASE WHEN TG_OP='DELETE' THEN OLD.date ELSE NEW.date END,1)
    ON CONFLICT(owner_id,day) DO UPDATE SET revision=cong_field_private.revisions.revision+1;
  END IF;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION cong_field_private.bump_revision() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER cong_field_revision_after_write AFTER INSERT OR UPDATE OR DELETE ON public.daily_records
FOR EACH ROW EXECUTE FUNCTION cong_field_private.bump_revision();
-- No caller-supplied owner. Require an active authenticated non-guest account,
-- matching workspace if supplied, existing congregation and current MFA.
CREATE FUNCTION cong_field_private.verify_owner(p_workspace uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE actor uuid:=auth.uid(); claims jsonb:=auth.jwt(); workspace uuid;
BEGIN
  IF actor IS NULL OR claims->>'role' IS DISTINCT FROM 'authenticated'
     OR coalesce(claims->>'is_anonymous','false') <> 'false'
     OR claims->>'session_id' IS NULL
     OR coalesce(claims->>'aal','aal1') NOT IN ('aal1','aal2')
     OR (coalesce(claims->>'aal','aal1')='aal1' AND EXISTS
           (SELECT 1 FROM auth.mfa_factors WHERE user_id=actor AND status='verified'))
  THEN RAISE EXCEPTION 'Verified session required' USING ERRCODE='42501'; END IF;
  PERFORM 1 FROM auth.sessions WHERE id=(claims->>'session_id')::uuid AND user_id=actor FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Verified session required' USING ERRCODE='42501'; END IF;
  SELECT p.congregation_id INTO workspace FROM public.profiles p
    JOIN public.congregations c ON c.id=p.congregation_id
    WHERE p.id=actor AND p.is_congregation_guest IS FALSE
    FOR SHARE OF p;
  IF workspace IS NULL OR (p_workspace IS NOT NULL AND p_workspace<>workspace) THEN
    RAISE EXCEPTION 'Current membership required' USING ERRCODE='42501';
  END IF;
  RETURN actor;
END;
$$;
REVOKE ALL ON FUNCTION cong_field_private.verify_owner(uuid) FROM PUBLIC,anon,authenticated;
-- Owner-scoped pilot capability: others continue to use existing web
-- writers and existing grants without disruption. The admission trigger,
-- not client behavior or role revocation, enforces opted-in owner safety.
CREATE FUNCTION cong_field_private.owner_writes_enabled(p_actor uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT EXISTS(SELECT 1 FROM cong_field_private.config WHERE singleton AND writes_enabled)
    AND EXISTS(SELECT 1 FROM cong_field_private.enabled_owners WHERE owner_id=p_actor);
$$;
REVOKE ALL ON FUNCTION cong_field_private.owner_writes_enabled(uuid) FROM PUBLIC,anon,authenticated;
CREATE FUNCTION cong_field_private.day_state(p_actor uuid,p_day date) RETURNS jsonb
LANGUAGE sql VOLATILE SECURITY DEFINER SET search_path='' AS $$
  SELECT jsonb_build_object('owner_id',p_actor,'workspace_id',(SELECT congregation_id FROM public.profiles WHERE id=p_actor),'day',p_day,
    'revision',coalesce(v.revision,0)::text,
    'writes_enabled',cong_field_private.owner_writes_enabled(p_actor),
    'record',CASE WHEN d.id IS NULL THEN NULL ELSE jsonb_build_object(
      'id',d.id,'user_id',d.user_id,'date',d.date,'hours',d.hours,'hours_exact',d.hours::text,'bible_studies',d.bible_studies,'note',d.note) END)
  FROM (SELECT 1) anchor
  LEFT JOIN cong_field_private.revisions v ON v.owner_id=p_actor AND v.day=p_day
  LEFT JOIN public.daily_records d ON d.user_id=p_actor AND d.date=p_day;
$$;
REVOKE ALL ON FUNCTION cong_field_private.day_state(uuid,date) FROM PUBLIC,anon,authenticated;
CREATE FUNCTION public.field_service_pilot_enabled() RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE actor uuid:=auth.uid(); claims jsonb:=auth.jwt();
BEGIN
  -- The capability itself is nonsecret. Legacy guests or nonmember accounts
  -- must still be able to learn that their existing path is not opted in.
  IF actor IS NULL OR claims->>'role' IS DISTINCT FROM 'authenticated'
    OR coalesce(claims->>'is_anonymous','false')<>'false'
    OR claims->>'session_id' IS NULL
  THEN RAISE EXCEPTION 'Verified session required' USING ERRCODE='42501'; END IF;
  PERFORM 1 FROM auth.sessions WHERE id=(claims->>'session_id')::uuid AND user_id=actor FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Verified session required' USING ERRCODE='42501'; END IF;
  -- True means versioned contract owns this account even if master writes
  -- are paused. Browser must never fall back to legacy direct writes.
  RETURN EXISTS(SELECT 1 FROM cong_field_private.enabled_owners WHERE owner_id=actor);
END;
$$;
REVOKE ALL ON FUNCTION public.field_service_pilot_enabled() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.field_service_pilot_enabled() TO authenticated;
CREATE FUNCTION public.read_field_service_day(p_day date,p_workspace uuid DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE actor uuid;
BEGIN
  actor:=cong_field_private.verify_owner(p_workspace);
  IF p_day IS NULL OR NOT isfinite(p_day) THEN RAISE EXCEPTION 'Invalid date' USING ERRCODE='22023'; END IF;
  RETURN cong_field_private.day_state(actor,p_day);
END;
$$;
REVOKE ALL ON FUNCTION public.read_field_service_day(date,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.read_field_service_day(date,uuid) TO authenticated;
CREATE FUNCTION public.write_field_service_day(
  p_day date,p_workspace uuid,p_revision text,p_request_id uuid,p_hours numeric,
  p_studies text[],p_note text,p_remove boolean DEFAULT false
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE actor uuid; state jsonb; digest bytea; receipt cong_field_private.receipts%ROWTYPE; prior text[];
BEGIN
  actor:=cong_field_private.verify_owner(p_workspace);
  IF p_workspace IS NULL OR p_day IS NULL OR NOT isfinite(p_day)
      OR p_revision IS NULL OR p_revision !~ '^(0|[1-9][0-9]{0,18})$'
      OR p_request_id IS NULL OR p_remove IS NULL OR p_hours IS NULL
      OR p_hours::text IN ('NaN','Infinity','-Infinity') OR p_hours<0 OR p_hours>24
      OR p_studies IS NULL OR cardinality(p_studies)>1000
      OR array_ndims(p_studies)>1 OR array_position(p_studies,NULL) IS NOT NULL
      OR EXISTS (SELECT 1 FROM unnest(p_studies) s WHERE char_length(s)>1000)
      OR char_length(coalesce(p_note,''))>20000
      OR (p_remove AND (p_hours<>0 OR cardinality(p_studies)<>0 OR coalesce(trim(p_note),'')<>''))
  THEN RAISE EXCEPTION 'Invalid field service entry' USING ERRCODE='22023'; END IF;
  -- No admitted RPC can race an absent-day insert or privileged DML:
  -- serialize all daily table writers in this low-volume personal workflow.
  -- Check disabled cheaply first, then re-check after locking the table.
  IF NOT cong_field_private.owner_writes_enabled(actor) THEN
    RAISE EXCEPTION 'Field service writes not enabled' USING ERRCODE='42501';
  END IF;
  LOCK TABLE public.daily_records IN SHARE ROW EXCLUSIVE MODE;
  -- Hold configuration shared lock so cutover/disable can't race an admitted write.
  PERFORM 1 FROM cong_field_private.config WHERE singleton AND writes_enabled FOR SHARE;
  IF NOT FOUND OR NOT cong_field_private.owner_writes_enabled(actor) THEN RAISE EXCEPTION 'Field service writes not enabled' USING ERRCODE='42501'; END IF;
  digest:=sha256(convert_to(jsonb_build_array(p_day,p_workspace,p_revision,p_hours,p_studies,p_note,p_remove)::text,'UTF8'));
  -- Serialize all this owner's versioned writes and receipt checks (no shared
  -- role/owner mutation race; rare hash collisions only serialize more users).
  PERFORM pg_advisory_xact_lock(hashtextextended('cong-field-service:'||actor::text,0));
  SELECT * INTO receipt FROM cong_field_private.receipts WHERE owner_id=actor AND request_id=p_request_id;
  IF FOUND THEN
    IF receipt.digest<>digest THEN RAISE EXCEPTION 'Request ID reused with different payload' USING ERRCODE='22023'; END IF;
    RETURN receipt.result;
  END IF;
  state:=cong_field_private.day_state(actor,p_day);
  IF state->>'revision' IS DISTINCT FROM p_revision THEN
    RETURN state||jsonb_build_object('outcome','conflict');
  END IF;
  SELECT bible_studies INTO prior FROM public.daily_records WHERE user_id=actor AND date=p_day;
  -- Direct personal editor must preserve opaque linked study identifiers.
  -- Removing/adding a linked visit requires a separately authorized atomic
  -- visit transaction. Plain text remains possible without contact mutation.
  IF ARRAY(SELECT x FROM unnest(coalesce(prior,'{}')) x WHERE x ~* '^visit:' ORDER BY x)
     IS DISTINCT FROM ARRAY(SELECT x FROM unnest(p_studies) x WHERE x ~* '^visit:' ORDER BY x)
  OR EXISTS(SELECT x FROM unnest(p_studies) x WHERE x ~* '^(contact|householder):' EXCEPT ALL SELECT x FROM unnest(coalesce(prior,'{}')) x WHERE x ~* '^(contact|householder):')
  THEN RETURN state||jsonb_build_object('outcome','linked_studies_locked'); END IF;
  INSERT INTO cong_field_private.admissions VALUES(pg_current_xact_id(),actor,p_day);
  IF p_remove THEN
    DELETE FROM public.daily_records WHERE user_id=actor AND date=p_day;
  ELSE
    INSERT INTO public.daily_records(user_id,date,hours,bible_studies,note)
    VALUES(actor,p_day,p_hours,p_studies,p_note)
    ON CONFLICT(user_id,date) DO UPDATE SET hours=EXCLUDED.hours,bible_studies=EXCLUDED.bible_studies,note=EXCLUDED.note;
  END IF;
  DELETE FROM cong_field_private.admissions WHERE xid=pg_current_xact_id() AND owner_id=actor AND day=p_day;
  state:=cong_field_private.day_state(actor,p_day)||jsonb_build_object('outcome','saved');
  INSERT INTO cong_field_private.receipts(owner_id,request_id,digest,result) VALUES(actor,p_request_id,digest,state);
  RETURN state;
END;
$$;
REVOKE ALL ON FUNCTION public.write_field_service_day(date,uuid,text,uuid,numeric,text[],text,boolean) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.write_field_service_day(date,uuid,text,uuid,numeric,text[],text,boolean) TO authenticated;
-- Intentionally absent: enabling the master gate or adding any opted-in owner, remote deployment.
-- Preserve daily-record referential cleanup for the existing general Calls
-- delete path. This removes only the exact deleted call reference, atomically,
-- and deliberately does not accept arbitrary target owner or replacement arrays.
-- Lock daily before touching any call rows (statement trigger runs
-- before row locks). Versioned linked writes take the same daily-table
-- lock first. No call-row -> daily-table inversion in normal delete path.
CREATE FUNCTION cong_field_private.lock_daily_before_call_delete() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF EXISTS(SELECT 1 FROM cong_field_private.enabled_owners)
  THEN LOCK TABLE public.daily_records IN SHARE ROW EXCLUSIVE MODE; END IF;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION cong_field_private.lock_daily_before_call_delete() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER cong_field_lock_before_call_delete BEFORE DELETE ON public.calls
FOR EACH STATEMENT EXECUTE FUNCTION cong_field_private.lock_daily_before_call_delete();
CREATE FUNCTION cong_field_private.remove_deleted_call_reference() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE entry record; enabled boolean;
BEGIN
  IF OLD.publisher_id IS NULL THEN RETURN NULL; END IF;
  -- Additive-stage behavior remains unchanged until coordinated cutover.
  SELECT writes_enabled INTO enabled FROM cong_field_private.config WHERE singleton;
  IF NOT EXISTS(SELECT 1 FROM cong_field_private.enabled_owners WHERE owner_id=OLD.publisher_id) THEN RETURN NULL; END IF;
  LOCK TABLE public.daily_records IN SHARE ROW EXCLUSIVE MODE;
  FOR entry IN SELECT user_id,date FROM public.daily_records
    WHERE user_id=OLD.publisher_id AND bible_studies @> ARRAY['visit:'||OLD.id::text]
    ORDER BY date
  LOOP
    INSERT INTO cong_field_private.admissions VALUES(pg_current_xact_id(),entry.user_id,entry.date) ON CONFLICT DO NOTHING;
    UPDATE public.daily_records SET bible_studies=array_remove(bible_studies,'visit:'||OLD.id::text)
      WHERE user_id=entry.user_id AND date=entry.date;
    DELETE FROM cong_field_private.admissions WHERE xid=pg_current_xact_id() AND owner_id=entry.user_id AND day=entry.date;
  END LOOP;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION cong_field_private.remove_deleted_call_reference() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER cong_field_cleanup_deleted_call AFTER DELETE ON public.calls
FOR EACH ROW EXECUTE FUNCTION cong_field_private.remove_deleted_call_reference();

-- Linked study creation/deletion is an atomic call + exact daily reference
-- transaction; no arbitrary linked reference can be manufactured in daily_save.
CREATE FUNCTION public.write_field_service_visit(
  p_day date,p_workspace uuid,p_revision text,p_request_id uuid,
  p_visit_id uuid,p_contact_id uuid,p_establishment_id uuid,p_remove boolean,p_contact_name text DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE actor uuid; state jsonb; digest bytea; receipt cong_field_private.receipts%ROWTYPE;
  reference text:='visit:'||p_visit_id::text; contact_row public.householders%ROWTYPE;
  call_row public.calls%ROWTYPE;
BEGIN
  actor:=cong_field_private.verify_owner(p_workspace);
  IF p_workspace IS NULL OR p_day IS NULL OR NOT isfinite(p_day) OR p_revision IS NULL
    OR p_revision !~ '^(0|[1-9][0-9]{0,18})$' OR p_request_id IS NULL
    OR p_visit_id IS NULL OR p_remove IS NULL
    OR (NOT p_remove AND p_contact_id IS NULL)
    OR (p_remove AND (p_contact_id IS NOT NULL OR p_establishment_id IS NOT NULL OR p_contact_name IS NOT NULL))
    OR (p_contact_name IS NOT NULL AND (char_length(trim(p_contact_name)) NOT BETWEEN 1 AND 200 OR p_establishment_id IS NOT NULL))
  THEN RAISE EXCEPTION 'Invalid linked study' USING ERRCODE='22023'; END IF;
  IF NOT cong_field_private.owner_writes_enabled(actor)
  THEN RAISE EXCEPTION 'Field service writes not enabled' USING ERRCODE='42501'; END IF;
  LOCK TABLE public.daily_records IN SHARE ROW EXCLUSIVE MODE;
  PERFORM 1 FROM cong_field_private.config WHERE singleton AND writes_enabled FOR SHARE;
  IF NOT FOUND OR NOT cong_field_private.owner_writes_enabled(actor)
  THEN RAISE EXCEPTION 'Field service writes not enabled' USING ERRCODE='42501'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('cong-field-service:'||actor::text,0));
  digest:=sha256(convert_to(jsonb_build_array('visit',p_day,p_workspace,p_revision,p_visit_id,p_contact_id,p_establishment_id,p_remove,p_contact_name)::text,'UTF8'));
  SELECT * INTO receipt FROM cong_field_private.receipts WHERE owner_id=actor AND request_id=p_request_id;
  IF FOUND THEN
    IF receipt.digest<>digest THEN RAISE EXCEPTION 'Request ID reused with different payload' USING ERRCODE='22023'; END IF;
    RETURN receipt.result;
  END IF;
  state:=cong_field_private.day_state(actor,p_day);
  IF state->>'revision' IS DISTINCT FROM p_revision THEN
    RETURN state||jsonb_build_object('outcome','conflict');
  END IF;
  IF p_remove THEN
    SELECT * INTO call_row FROM public.calls
      WHERE id=p_visit_id AND publisher_id=actor AND congregation_id=p_workspace AND visit_date=p_day
      FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Own linked visit not found' USING ERRCODE='42501'; END IF;
    IF NOT EXISTS(SELECT 1 FROM public.daily_records WHERE user_id=actor AND date=p_day AND bible_studies @> ARRAY[reference])
    THEN RAISE EXCEPTION 'Visit is not linked to this record' USING ERRCODE='42501'; END IF;
    IF call_row.establishment_id IS NOT NULL THEN
      PERFORM 1 FROM public.business_participants bp JOIN public.congregations c ON c.id=bp.congregation_id
        WHERE bp.user_id=actor AND bp.congregation_id=p_workspace AND bp.active AND c.business_witnessing_enabled
        FOR SHARE OF bp,c;
      IF NOT FOUND THEN RAISE EXCEPTION 'Business visit access denied' USING ERRCODE='42501'; END IF;
    END IF;
    -- Atomic cleanup via the trigger, including historical alternate dates.
    DELETE FROM public.calls WHERE id=p_visit_id;
  ELSE
    IF p_contact_name IS NOT NULL THEN
      INSERT INTO public.householders(id,congregation_id,establishment_id,publisher_id,name,statuses)
      VALUES(p_contact_id,p_workspace,NULL,actor,trim(p_contact_name),ARRAY['bible_study']::public.householder_status_t[]);
    END IF;
    SELECT * INTO contact_row FROM public.householders
      WHERE id=p_contact_id AND congregation_id=p_workspace AND NOT is_deleted AND NOT is_archived
        AND establishment_id IS NOT DISTINCT FROM p_establishment_id
      FOR SHARE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Contact not found' USING ERRCODE='42501'; END IF;
    IF p_establishment_id IS NULL THEN
      IF contact_row.publisher_id IS DISTINCT FROM actor THEN RAISE EXCEPTION 'Contact access denied' USING ERRCODE='42501'; END IF;
    ELSE
      PERFORM 1 FROM public.business_participants bp
        JOIN public.congregations c ON c.id=bp.congregation_id
        JOIN public.business_establishments e ON e.congregation_id=c.id
        WHERE bp.user_id=actor AND bp.congregation_id=p_workspace AND bp.active AND c.business_witnessing_enabled
          AND e.id=p_establishment_id AND NOT e.is_deleted AND NOT e.is_archived
        FOR SHARE OF bp,c,e;
      IF NOT FOUND THEN RAISE EXCEPTION 'Business contact access denied' USING ERRCODE='42501'; END IF;
    END IF;
    IF NOT ('bible_study'::public.householder_status_t=ANY(contact_row.statuses)) THEN
      UPDATE public.householders SET statuses=array_append(statuses,'bible_study'::public.householder_status_t)
      WHERE id=p_contact_id;
    END IF;
    INSERT INTO public.calls(id,congregation_id,establishment_id,householder_id,note,publisher_id,visit_date)
      VALUES(p_visit_id,p_workspace,p_establishment_id,p_contact_id,'Bible Study',actor,p_day);
    INSERT INTO cong_field_private.admissions VALUES(pg_current_xact_id(),actor,p_day);
    INSERT INTO public.daily_records(user_id,date,hours,bible_studies,note)
      VALUES(actor,p_day,0,ARRAY[reference],NULL)
      ON CONFLICT(user_id,date) DO UPDATE SET bible_studies=array_append(public.daily_records.bible_studies,reference);
    DELETE FROM cong_field_private.admissions WHERE xid=pg_current_xact_id() AND owner_id=actor AND day=p_day;
  END IF;
  state:=cong_field_private.day_state(actor,p_day)||jsonb_build_object('outcome','saved','visit_id',p_visit_id);
  INSERT INTO cong_field_private.receipts(owner_id,request_id,digest,result) VALUES(actor,p_request_id,digest,state);
  RETURN state;
END;
$$;
REVOKE ALL ON FUNCTION public.write_field_service_visit(date,uuid,text,uuid,uuid,uuid,uuid,boolean,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.write_field_service_visit(date,uuid,text,uuid,uuid,uuid,uuid,boolean,text) TO authenticated;
