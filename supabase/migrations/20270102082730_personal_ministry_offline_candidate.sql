-- Native personal ministry offline write contract. Disabled for every account
-- until an explicit account+primary-congregation pilot grant is installed.
-- No legacy policy is widened. Never accepts a BWI/partner/foreign record.
CREATE SCHEMA IF NOT EXISTS cong_ministry_private;
REVOKE ALL ON SCHEMA cong_ministry_private FROM PUBLIC,anon,authenticated;
GRANT USAGE ON SCHEMA cong_ministry_private TO authenticated;
CREATE TABLE cong_ministry_private.enabled_owners (
  owner_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  workspace_id uuid NOT NULL REFERENCES public.congregations(id) ON DELETE CASCADE,
  PRIMARY KEY(owner_id,workspace_id)
);
CREATE TABLE cong_ministry_private.receipts (
  owner_id uuid NOT NULL, workspace_id uuid NOT NULL, request_id uuid NOT NULL,
  -- SHA256 of normalized request. Do not duplicate sensitive notes in ledger.
  fingerprint bytea NOT NULL, kind text NOT NULL, record_id uuid NOT NULL,
  committed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(owner_id,workspace_id,request_id)
);
ALTER TABLE cong_ministry_private.enabled_owners ENABLE ROW LEVEL SECURITY;
ALTER TABLE cong_ministry_private.receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON ALL TABLES IN SCHEMA cong_ministry_private FROM PUBLIC,anon,authenticated;
-- Transfer/deconfirmation revokes the pilot so a returning member cannot
-- accidentally resume old offline intents against a prior membership.
CREATE FUNCTION cong_ministry_private.revoke_membership() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF TG_OP='DELETE' THEN
    DELETE FROM cong_ministry_private.enabled_owners WHERE owner_id=OLD.id;
    RETURN OLD;
  ELSIF (OLD.congregation_id,OLD.is_congregation_guest) IS DISTINCT FROM (NEW.congregation_id,NEW.is_congregation_guest) THEN
    DELETE FROM cong_ministry_private.enabled_owners WHERE owner_id=NEW.id;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER ministry_offline_membership_epoch AFTER UPDATE OF congregation_id,is_congregation_guest OR DELETE ON public.profiles
FOR EACH ROW EXECUTE FUNCTION cong_ministry_private.revoke_membership();
CREATE FUNCTION cong_ministry_private.revoke_account() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF (OLD.email_confirmed_at IS NOT NULL AND NEW.email_confirmed_at IS NULL)
      OR NEW.is_anonymous IS TRUE THEN
    DELETE FROM cong_ministry_private.enabled_owners WHERE owner_id=NEW.id;
  END IF;
  RETURN NEW;
END $$;
CREATE TRIGGER ministry_offline_account_epoch AFTER UPDATE OF email_confirmed_at,is_anonymous ON auth.users
FOR EACH ROW EXECUTE FUNCTION cong_ministry_private.revoke_account();
REVOKE ALL ON FUNCTION cong_ministry_private.revoke_membership(),cong_ministry_private.revoke_account() FROM PUBLIC,anon,authenticated;
CREATE FUNCTION cong_ministry_private.owner(p_workspace uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE actor uuid;
BEGIN
  IF p_workspace IS NULL THEN RAISE EXCEPTION 'ministry_scope_required' USING ERRCODE='42501'; END IF;
  actor:=cong_field_private.verify_owner(p_workspace);
  PERFORM 1 FROM auth.users WHERE id=actor AND email_confirmed_at IS NOT NULL AND is_anonymous IS NOT TRUE FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ministry_scope_required' USING ERRCODE='42501'; END IF;
  PERFORM 1 FROM cong_ministry_private.enabled_owners WHERE owner_id=actor AND workspace_id=p_workspace FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ministry_pilot_disabled' USING ERRCODE='42501'; END IF;
  RETURN actor;
END $$;
REVOKE ALL ON FUNCTION cong_ministry_private.owner(uuid) FROM PUBLIC,anon,authenticated;
CREATE FUNCTION cong_ministry_private.require_personal_contact(p_actor uuid,p_workspace uuid,p_contact uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF p_contact IS NULL THEN RETURN; END IF;
  -- Lock referenced parent against concurrent owner transfer/soft-delete.
  PERFORM 1 FROM public.householders WHERE id=p_contact AND congregation_id=p_workspace
    AND publisher_id=p_actor AND establishment_id IS NULL AND is_archived IS FALSE AND is_deleted IS FALSE FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'ministry_parent_unavailable' USING ERRCODE='42501'; END IF;
END $$;
REVOKE ALL ON FUNCTION cong_ministry_private.require_personal_contact(uuid,uuid,uuid) FROM PUBLIC,anon,authenticated;
CREATE FUNCTION cong_ministry_private.require_personal_call(p_actor uuid,p_workspace uuid,p_call uuid,p_contact uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE parent_contact uuid;
BEGIN
  IF p_call IS NULL THEN RETURN; END IF;
  SELECT householder_id INTO parent_contact FROM public.calls WHERE id=p_call AND congregation_id=p_workspace AND publisher_id=p_actor
    AND partner_id IS NULL AND publisher_guest_name IS NULL AND partner_guest_name IS NULL AND establishment_id IS NULL FOR SHARE;
  IF NOT FOUND OR parent_contact IS DISTINCT FROM p_contact THEN
    RAISE EXCEPTION 'ministry_parent_unavailable' USING ERRCODE='42501';
  END IF;
END $$;
REVOKE ALL ON FUNCTION cong_ministry_private.require_personal_call(uuid,uuid,uuid,uuid) FROM PUBLIC,anon,authenticated;
-- jsonb numeric equality and arrays preserve exact editable baseline values.
-- Null p_base denotes creation; null p_next denotes deletion. A retry with
-- the same request and fingerprint returns its original acknowledgement,
-- but only after a new scoped server authorization check.
CREATE FUNCTION cong_ministry_private.apply(
 p_workspace uuid,p_kind text,p_record_id uuid,p_request_id uuid,p_base jsonb,p_next jsonb
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE actor uuid; current_value jsonb; fp bytea; prior cong_ministry_private.receipts%ROWTYPE;
  old_contact public.householders%ROWTYPE; old_call public.calls%ROWTYPE; old_todo public.call_todos%ROWTYPE;
  new_contact uuid; new_call uuid; fields text[]; new_statuses public.householder_status_t[];
  new_lat numeric; new_lng numeric; new_date date; new_deadline date;
BEGIN
  actor:=cong_ministry_private.owner(p_workspace);
  IF p_kind NOT IN ('contact','visit','todo') OR p_kind IS NULL OR p_record_id IS NULL OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'ministry_invalid_intent' USING ERRCODE='22023';
  END IF;
  IF p_base='null'::jsonb THEN p_base:=NULL; END IF;
  IF p_next='null'::jsonb THEN p_next:=NULL; END IF;
  IF (p_base IS NULL AND p_next IS NULL) OR length(coalesce(p_base::text,''))+length(coalesce(p_next::text,''))>24000 THEN
    RAISE EXCEPTION 'ministry_invalid_intent' USING ERRCODE='22023';
  END IF;
  -- Serializes duplicate operation IDs and creation races. Actual target
  -- ROW locks below protect comparison and write against legacy web edits.
  PERFORM pg_advisory_xact_lock(hashtextextended('ministry/receipt/'||actor::text||'/'||p_workspace::text||'/'||p_request_id::text,0));
  PERFORM pg_advisory_xact_lock(hashtextextended('ministry/record/'||p_kind||'/'||p_record_id::text,0));
  fp:=sha256(convert_to(jsonb_build_array(p_kind,p_record_id,p_base,p_next)::text,'UTF8'));
  SELECT * INTO prior FROM cong_ministry_private.receipts WHERE owner_id=actor AND workspace_id=p_workspace AND request_id=p_request_id;
  IF FOUND THEN
    IF prior.fingerprint<>fp THEN RAISE EXCEPTION 'ministry_request_reused' USING ERRCODE='22023'; END IF;
    RETURN jsonb_build_object('owner_id',actor,'workspace_id',p_workspace,'request_id',p_request_id,'kind',p_kind,'record_id',p_record_id,'outcome','saved');
  END IF;
  -- Validate shape precisely; unknown keys cannot smuggle shared ownership,
  -- guest labels, territory assignments, linked service hours, or metadata.
  fields:=CASE p_kind WHEN 'contact' THEN ARRAY['name','statuses','note','lat','lng']
    WHEN 'visit' THEN ARRAY['contact_id','visit_date','note']
    ELSE ARRAY['contact_id','call_id','body','is_done','deadline_date'] END;
  IF p_base IS NOT NULL AND (jsonb_typeof(p_base)<>'object' OR NOT p_base ?& fields OR
     EXISTS(SELECT 1 FROM jsonb_object_keys(p_base) AS f(k) WHERE NOT f.k=ANY(fields))) THEN
    RAISE EXCEPTION 'ministry_invalid_intent' USING ERRCODE='22023';
  END IF;
  IF p_next IS NOT NULL AND (jsonb_typeof(p_next)<>'object' OR NOT p_next ?& fields OR
     EXISTS(SELECT 1 FROM jsonb_object_keys(p_next) AS f(k) WHERE NOT f.k=ANY(fields))) THEN
    RAISE EXCEPTION 'ministry_invalid_intent' USING ERRCODE='22023';
  END IF;
  -- Existing field-service call-delete trigger takes this table lock.
  -- Lock before the call row, also protecting the reference check below.
  IF p_kind='visit' AND p_next IS NULL THEN LOCK TABLE public.daily_records IN SHARE ROW EXCLUSIVE MODE; END IF;
  IF p_kind='contact' THEN
    SELECT * INTO old_contact FROM public.householders WHERE id=p_record_id AND congregation_id=p_workspace AND publisher_id=actor
       AND establishment_id IS NULL AND is_archived IS FALSE AND is_deleted IS FALSE FOR UPDATE;
    IF FOUND THEN
      current_value:=jsonb_build_object('name',old_contact.name,'statuses',old_contact.statuses,'note',coalesce(old_contact.note,''),'lat',old_contact.lat,'lng',old_contact.lng);
    END IF;
    IF current_value IS DISTINCT FROM p_base THEN RAISE EXCEPTION 'ministry_record_changed' USING ERRCODE='40001'; END IF;
    IF p_next IS NULL THEN
      -- Do not hide or cascade related records as a side effect of an offline
      -- contact deletion. Explicit online cleanup of dependencies comes first.
      IF EXISTS(SELECT 1 FROM public.calls WHERE householder_id=p_record_id) OR
         EXISTS(SELECT 1 FROM public.call_todos WHERE householder_id=p_record_id) THEN
         RAISE EXCEPTION 'ministry_linked_records' USING ERRCODE='23503';
      END IF;
      UPDATE public.householders SET is_deleted=true,deleted_at=now(),deleted_by=actor WHERE id=p_record_id;
    ELSE
      IF jsonb_typeof(p_next->'name')<>'string' OR length(btrim(p_next->>'name')) NOT BETWEEN 1 AND 200
        OR jsonb_typeof(p_next->'note')<>'string' OR length(p_next->>'note')>4000
        OR jsonb_typeof(p_next->'statuses')<>'array' OR jsonb_array_length(p_next->'statuses') NOT BETWEEN 1 AND 7
        OR jsonb_typeof(p_next->'lat') NOT IN ('number','null') OR jsonb_typeof(p_next->'lng') NOT IN ('number','null')
        THEN RAISE EXCEPTION 'ministry_invalid_intent' USING ERRCODE='22023'; END IF;
      SELECT array_agg(v::public.householder_status_t ORDER BY n) INTO new_statuses FROM jsonb_array_elements_text(p_next->'statuses') WITH ORDINALITY AS x(v,n);
      IF cardinality(new_statuses)<>(SELECT count(DISTINCT s) FROM unnest(new_statuses) s) OR array_position(new_statuses,NULL) IS NOT NULL THEN
        RAISE EXCEPTION 'ministry_invalid_intent' USING ERRCODE='22023';
      END IF;
      new_lat:=(p_next->>'lat')::numeric; new_lng:=(p_next->>'lng')::numeric;
      IF (new_lat IS NULL)<>(new_lng IS NULL) OR new_lat NOT BETWEEN -90 AND 90 OR new_lng NOT BETWEEN -180 AND 180 THEN
        RAISE EXCEPTION 'ministry_invalid_intent' USING ERRCODE='22023';
      END IF;
      -- The legacy pin fields are retained exactly. Native geographic
      -- territory assignment is its own audited contract, not inferred here.
      IF p_base IS NULL THEN
        IF new_lat IS NOT NULL OR new_lng IS NOT NULL THEN RAISE EXCEPTION 'ministry_pin_online_only' USING ERRCODE='22023'; END IF;
        INSERT INTO public.householders(id,congregation_id,publisher_id,establishment_id,name,statuses,note,lat,lng,is_archived,is_deleted)
        VALUES(p_record_id,p_workspace,actor,NULL,p_next->>'name',new_statuses,nullif(p_next->>'note',''),new_lat,new_lng,false,false);
      ELSE
        IF (new_lat,new_lng) IS DISTINCT FROM (old_contact.lat,old_contact.lng) THEN RAISE EXCEPTION 'ministry_pin_online_only' USING ERRCODE='22023'; END IF;
        UPDATE public.householders SET name=p_next->>'name',statuses=new_statuses,note=nullif(p_next->>'note','') WHERE id=p_record_id;
      END IF;
    END IF;
  ELSIF p_kind='visit' THEN
    SELECT * INTO old_call FROM public.calls WHERE id=p_record_id AND congregation_id=p_workspace AND publisher_id=actor
      AND partner_id IS NULL AND publisher_guest_name IS NULL AND partner_guest_name IS NULL AND establishment_id IS NULL FOR UPDATE;
    IF FOUND THEN
      current_value:=jsonb_build_object('contact_id',old_call.householder_id,'visit_date',old_call.visit_date,'note',coalesce(old_call.note,''));
      PERFORM cong_ministry_private.require_personal_contact(actor,p_workspace,old_call.householder_id);
    END IF;
    IF current_value IS DISTINCT FROM p_base THEN RAISE EXCEPTION 'ministry_record_changed' USING ERRCODE='40001'; END IF;
    IF p_next IS NULL THEN
      IF EXISTS(SELECT 1 FROM public.call_todos WHERE call_id=p_record_id) OR
         EXISTS(SELECT 1 FROM public.daily_records WHERE bible_studies @> ARRAY['visit:'||p_record_id::text]) THEN
         RAISE EXCEPTION 'ministry_linked_records' USING ERRCODE='23503';
      END IF;
      DELETE FROM public.calls WHERE id=p_record_id;
    ELSE
      IF jsonb_typeof(p_next->'contact_id') NOT IN ('string','null') OR jsonb_typeof(p_next->'visit_date')<>'string'
      OR jsonb_typeof(p_next->'note')<>'string' OR length(p_next->>'note')>4000 THEN
        RAISE EXCEPTION 'ministry_invalid_intent' USING ERRCODE='22023';
      END IF;
      new_contact:=(p_next->>'contact_id')::uuid; new_date:=(p_next->>'visit_date')::date;
      IF NOT isfinite(new_date) OR new_date NOT BETWEEN DATE '1900-01-01' AND DATE '2200-12-31'
        OR (p_base IS NOT NULL AND (new_contact,new_date) IS DISTINCT FROM (old_call.householder_id,old_call.visit_date))
        OR (p_base IS NULL AND new_contact IS NULL) THEN
        -- Existing call dates/targets may affect linked service visit tokens;
        -- without a coordinated versioned field-service change keep fixed.
        RAISE EXCEPTION 'ministry_invalid_intent' USING ERRCODE='22023';
      END IF;
      PERFORM cong_ministry_private.require_personal_contact(actor,p_workspace,new_contact);
      IF p_base IS NULL THEN
        INSERT INTO public.calls(id,congregation_id,publisher_id,householder_id,visit_date,note)
          VALUES(p_record_id,p_workspace,actor,new_contact,new_date,nullif(p_next->>'note',''));
      ELSE UPDATE public.calls SET note=nullif(p_next->>'note','') WHERE id=p_record_id;
      END IF;
    END IF;
  ELSE
    SELECT * INTO old_todo FROM public.call_todos WHERE id=p_record_id AND congregation_id=p_workspace AND publisher_id=actor
      AND partner_id IS NULL AND publisher_guest_name IS NULL AND partner_guest_name IS NULL AND establishment_id IS NULL FOR UPDATE;
    IF FOUND THEN
      current_value:=jsonb_build_object('contact_id',old_todo.householder_id,'call_id',old_todo.call_id,'body',old_todo.body,'is_done',old_todo.is_done,'deadline_date',old_todo.deadline_date);
      PERFORM cong_ministry_private.require_personal_contact(actor,p_workspace,old_todo.householder_id);
      PERFORM cong_ministry_private.require_personal_call(actor,p_workspace,old_todo.call_id,old_todo.householder_id);
    END IF;
    IF current_value IS DISTINCT FROM p_base THEN RAISE EXCEPTION 'ministry_record_changed' USING ERRCODE='40001'; END IF;
    IF p_next IS NULL THEN DELETE FROM public.call_todos WHERE id=p_record_id;
    ELSE
      IF jsonb_typeof(p_next->'contact_id') NOT IN ('string','null') OR jsonb_typeof(p_next->'call_id') NOT IN ('string','null')
        OR jsonb_typeof(p_next->'body')<>'string' OR length(btrim(p_next->>'body')) NOT BETWEEN 1 AND 500
        OR jsonb_typeof(p_next->'is_done')<>'boolean' OR jsonb_typeof(p_next->'deadline_date') NOT IN ('string','null') THEN
        RAISE EXCEPTION 'ministry_invalid_intent' USING ERRCODE='22023';
      END IF;
      new_contact:=(p_next->>'contact_id')::uuid; new_call:=(p_next->>'call_id')::uuid; new_deadline:=(p_next->>'deadline_date')::date;
      IF (new_deadline IS NOT NULL AND (NOT isfinite(new_deadline) OR new_deadline NOT BETWEEN DATE '1900-01-01' AND DATE '2200-12-31'))
        OR (p_base IS NOT NULL AND (new_contact,new_call) IS DISTINCT FROM (old_todo.householder_id,old_todo.call_id)) THEN
        RAISE EXCEPTION 'ministry_invalid_intent' USING ERRCODE='22023';
      END IF;
      PERFORM cong_ministry_private.require_personal_contact(actor,p_workspace,new_contact);
      PERFORM cong_ministry_private.require_personal_call(actor,p_workspace,new_call,new_contact);
      IF p_base IS NULL THEN
        INSERT INTO public.call_todos(id,congregation_id,establishment_id,publisher_id,householder_id,call_id,body,is_done,deadline_date)
        VALUES(p_record_id,p_workspace,NULL,actor,new_contact,new_call,p_next->>'body',(p_next->>'is_done')::boolean,new_deadline);
      ELSE UPDATE public.call_todos SET body=p_next->>'body',is_done=(p_next->>'is_done')::boolean,deadline_date=new_deadline WHERE id=p_record_id;
      END IF;
    END IF;
  END IF;
  INSERT INTO cong_ministry_private.receipts(owner_id,workspace_id,request_id,fingerprint,kind,record_id)
    VALUES(actor,p_workspace,p_request_id,fp,p_kind,p_record_id);
  RETURN jsonb_build_object('owner_id',actor,'workspace_id',p_workspace,'request_id',p_request_id,'kind',p_kind,'record_id',p_record_id,'outcome','saved');
EXCEPTION WHEN unique_violation THEN
  -- No distinction between a hidden foreign ID and an already occupied ID.
  RAISE EXCEPTION 'ministry_record_changed' USING ERRCODE='40001';
END $$;
REVOKE ALL ON FUNCTION cong_ministry_private.apply(uuid,text,uuid,uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION cong_ministry_private.apply(uuid,text,uuid,uuid,jsonb,jsonb) TO authenticated;
CREATE FUNCTION public.apply_personal_ministry_intent(p_workspace uuid,p_kind text,p_record_id uuid,p_request_id uuid,p_base jsonb,p_next jsonb)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$
 SELECT cong_ministry_private.apply(p_workspace,p_kind,p_record_id,p_request_id,p_base,p_next);
$$;
REVOKE ALL ON FUNCTION public.apply_personal_ministry_intent(uuid,text,uuid,uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.apply_personal_ministry_intent(uuid,text,uuid,uuid,jsonb,jsonb) TO authenticated;
