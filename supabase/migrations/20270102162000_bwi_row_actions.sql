-- Existing BWI authorization, narrow native online row actions. No direct
-- table grants, reassignment, deletion, coordinate or cross-scope writes.
CREATE SCHEMA cong_bwi_private;
REVOKE ALL ON SCHEMA cong_bwi_private FROM PUBLIC,anon,authenticated;
GRANT USAGE ON SCHEMA cong_bwi_private TO authenticated;
CREATE TABLE cong_bwi_private.receipts(
  owner_id uuid NOT NULL,workspace_id uuid NOT NULL,request_id uuid NOT NULL,
  fingerprint bytea NOT NULL,record_id uuid NOT NULL,kind text NOT NULL,
  committed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
  PRIMARY KEY(owner_id,workspace_id,request_id)
);
ALTER TABLE cong_bwi_private.receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON cong_bwi_private.receipts FROM PUBLIC,anon,authenticated;
CREATE FUNCTION cong_bwi_private.owner(p_workspace uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE actor uuid;
BEGIN
  IF p_workspace IS NULL THEN RAISE EXCEPTION 'Current membership required' USING ERRCODE='42501'; END IF;
  actor:=cong_field_private.verify_owner(p_workspace);
  PERFORM 1 FROM auth.users WHERE id=actor AND email_confirmed_at IS NOT NULL AND is_anonymous IS NOT TRUE FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Verified session required' USING ERRCODE='42501'; END IF;
  PERFORM 1 FROM public.congregations WHERE id=p_workspace AND business_witnessing_enabled IS TRUE FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'bwi_access_denied' USING ERRCODE='42501'; END IF;
  PERFORM 1 FROM public.business_participants WHERE congregation_id=p_workspace AND user_id=actor AND active IS TRUE FOR SHARE;
  IF NOT FOUND THEN RAISE EXCEPTION 'bwi_access_denied' USING ERRCODE='42501'; END IF;
  RETURN actor;
END $$;
REVOKE ALL ON FUNCTION cong_bwi_private.owner(uuid) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION cong_bwi_private.apply(
 p_workspace uuid,p_kind text,p_record_id uuid,p_request_id uuid,p_establishment uuid,p_contact uuid,p_base jsonb,p_next jsonb
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE actor uuid; current_value jsonb; fp bytea; prior cong_bwi_private.receipts%ROWTYPE;
  est public.business_establishments%ROWTYPE; hh public.householders%ROWTYPE;
  fields text[]; new_statuses text[]; old_statuses text[]; dt date;
BEGIN
  actor:=cong_bwi_private.owner(p_workspace);
  IF p_kind IS NULL OR p_kind NOT IN ('establishment','contact','visit','todo') OR p_record_id IS NULL OR p_establishment IS NULL OR p_request_id IS NULL THEN
    RAISE EXCEPTION 'bwi_invalid_intent' USING ERRCODE='22023'; END IF;
  IF p_base='null'::jsonb THEN p_base:=NULL; END IF;
  IF p_next IS NULL OR jsonb_typeof(p_next)<>'object' OR length(coalesce(p_base::text,''))+length(p_next::text)>32000 THEN
    RAISE EXCEPTION 'bwi_invalid_intent' USING ERRCODE='22023'; END IF;
  IF (p_kind='establishment' AND (p_record_id<>p_establishment OR p_contact IS NOT NULL OR p_base IS NULL))
    OR (p_kind='contact' AND (p_contact IS DISTINCT FROM CASE WHEN p_base IS NULL THEN NULL ELSE p_record_id END))
    OR (p_kind IN ('visit','todo') AND p_base IS NOT NULL) THEN
    RAISE EXCEPTION 'bwi_invalid_intent' USING ERRCODE='22023'; END IF;
  fields:=CASE p_kind WHEN 'establishment' THEN ARRAY['name','area','floor','description','note','statuses']
      WHEN 'contact' THEN ARRAY['name','note','statuses'] WHEN 'visit' THEN ARRAY['visit_date','note'] ELSE ARRAY['body','deadline_date'] END;
  IF NOT p_next ?& fields OR EXISTS(SELECT 1 FROM jsonb_object_keys(p_next) f(k) WHERE NOT f.k=ANY(fields)) THEN
    RAISE EXCEPTION 'bwi_invalid_intent' USING ERRCODE='22023'; END IF;
  PERFORM pg_advisory_xact_lock(hashtextextended('bwi/receipt/'||actor::text||'/'||p_workspace::text||'/'||p_request_id::text,0));
  PERFORM pg_advisory_xact_lock(hashtextextended('bwi/record/'||p_kind||'/'||p_record_id::text,0));
  fp:=sha256(convert_to(jsonb_build_array(p_kind,p_record_id,p_establishment,p_contact,p_base,p_next)::text,'UTF8'));
  SELECT * INTO prior FROM cong_bwi_private.receipts WHERE owner_id=actor AND workspace_id=p_workspace AND request_id=p_request_id;
  IF FOUND THEN
    IF prior.fingerprint<>fp THEN RAISE EXCEPTION 'bwi_request_reused' USING ERRCODE='22023'; END IF;
    RETURN jsonb_build_object('owner_id',actor,'workspace_id',p_workspace,'request_id',p_request_id,'kind',p_kind,'record_id',p_record_id,'outcome','saved');
  END IF;
  -- Parent-first row lock also prevents concurrent archive/deletion/transfer
  -- during child insert or edit. No user-supplied relationship can cross scope.
  SELECT * INTO est FROM public.business_establishments WHERE id=p_establishment AND congregation_id=p_workspace
    AND is_archived IS FALSE AND is_deleted IS FALSE FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'bwi_parent_unavailable' USING ERRCODE='42501'; END IF;
  IF p_contact IS NOT NULL THEN
    SELECT * INTO hh FROM public.householders WHERE id=p_contact AND congregation_id=p_workspace
      AND establishment_id=p_establishment AND is_archived IS FALSE AND is_deleted IS FALSE FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'bwi_parent_unavailable' USING ERRCODE='42501'; END IF;
  END IF;
  IF p_kind='establishment' THEN
    current_value:=jsonb_build_object('name',est.name,'area',coalesce(est.area,''),'floor',coalesce(est.floor,''),
      'description',coalesce(est.description,''),'note',coalesce(est.note,''),'statuses',est.statuses);
    old_statuses:=est.statuses;
  ELSIF p_kind='contact' AND p_base IS NOT NULL THEN
    current_value:=jsonb_build_object('name',hh.name,'note',coalesce(hh.note,''),'statuses',hh.statuses);
    old_statuses:=hh.statuses::text[];
  END IF;
  IF current_value IS DISTINCT FROM p_base THEN RAISE EXCEPTION 'bwi_record_changed' USING ERRCODE='40001'; END IF;
  IF p_kind IN ('establishment','contact') THEN
    IF jsonb_typeof(p_next->'name')<>'string' OR length(btrim(p_next->>'name')) NOT BETWEEN 1 AND 200
      OR jsonb_typeof(p_next->'note')<>'string' OR length(p_next->>'note')>4000
      OR jsonb_typeof(p_next->'statuses')<>'array' OR jsonb_array_length(p_next->'statuses') NOT BETWEEN 1 AND 20
      OR EXISTS(SELECT 1 FROM jsonb_array_elements(p_next->'statuses') v WHERE jsonb_typeof(v)<>'string') THEN
      RAISE EXCEPTION 'bwi_invalid_intent' USING ERRCODE='22023'; END IF;
    SELECT array_agg(v ORDER BY ord) INTO new_statuses FROM jsonb_array_elements_text(p_next->'statuses') WITH ORDINALITY t(v,ord);
    IF new_statuses IS DISTINCT FROM old_statuses AND (
      cardinality(new_statuses)<>(SELECT count(DISTINCT v) FROM unnest(new_statuses) v)
      OR EXISTS(SELECT 1 FROM unnest(new_statuses) v WHERE NOT (v=ANY(
        CASE p_kind WHEN 'establishment' THEN ARRAY['for_scouting','for_follow_up','accepted_rack','for_replenishment','declined_rack','rack_pulled_out','closed','inappropriate','has_bible_studies','on_hold','personal_territory']
        ELSE ARRAY['potential','interested','return_visit','bible_study','do_not_call','moved_branch','resigned'] END) OR v=ANY(coalesce(old_statuses,'{}'))))
      OR (p_kind='establishment' AND ('personal_territory'=ANY(new_statuses)) IS DISTINCT FROM coalesce('personal_territory'=ANY(old_statuses),false))) THEN
      RAISE EXCEPTION 'bwi_invalid_status' USING ERRCODE='22023'; END IF;
    IF p_kind='establishment' THEN
      IF jsonb_typeof(p_next->'area')<>'string' OR length(p_next->>'area')>200
       OR jsonb_typeof(p_next->'floor')<>'string' OR length(p_next->>'floor')>100
       OR jsonb_typeof(p_next->'description')<>'string' OR length(p_next->>'description')>4000 THEN RAISE EXCEPTION 'bwi_invalid_intent' USING ERRCODE='22023'; END IF;
      UPDATE public.business_establishments SET name=btrim(p_next->>'name'),area=nullif(p_next->>'area',''),floor=nullif(p_next->>'floor',''),
        description=nullif(p_next->>'description',''),note=nullif(p_next->>'note',''),statuses=new_statuses,updated_at=now() WHERE id=p_record_id;
    ELSIF p_base IS NOT NULL THEN
      UPDATE public.householders SET name=btrim(p_next->>'name'),note=nullif(p_next->>'note',''),statuses=new_statuses::public.householder_status_t[] WHERE id=p_record_id;
    ELSE
      -- OG BWI contacts are shared, not personal-territory assignments.
      -- Actor remains in the immutable receipt, not the publisher_id.
      INSERT INTO public.householders(id,congregation_id,establishment_id,publisher_id,name,note,statuses)
        VALUES(p_record_id,p_workspace,p_establishment,NULL,btrim(p_next->>'name'),nullif(p_next->>'note',''),new_statuses::public.householder_status_t[]);
    END IF;
  ELSIF p_kind='visit' THEN
    IF jsonb_typeof(p_next->'note')<>'string' OR length(p_next->>'note')>4000 OR jsonb_typeof(p_next->'visit_date')<>'string' OR (p_next->>'visit_date') !~ '^\d{4}-\d{2}-\d{2}$' THEN
      RAISE EXCEPTION 'bwi_invalid_intent' USING ERRCODE='22023'; END IF;
    dt:=(p_next->>'visit_date')::date;
    IF dt NOT BETWEEN '1900-01-01' AND '2200-12-31' THEN RAISE EXCEPTION 'bwi_invalid_intent' USING ERRCODE='22023'; END IF;
    INSERT INTO public.calls(id,congregation_id,establishment_id,householder_id,publisher_id,visit_date,note)
      VALUES(p_record_id,p_workspace,p_establishment,p_contact,actor,dt,nullif(p_next->>'note',''));
  ELSE
    IF jsonb_typeof(p_next->'body')<>'string' OR length(btrim(p_next->>'body')) NOT BETWEEN 1 AND 500
      OR (p_next->'deadline_date'<>'null'::jsonb AND (jsonb_typeof(p_next->'deadline_date')<>'string' OR (p_next->>'deadline_date') !~ '^\d{4}-\d{2}-\d{2}$')) THEN
      RAISE EXCEPTION 'bwi_invalid_intent' USING ERRCODE='22023'; END IF;
    dt:=(p_next->>'deadline_date')::date;
    IF dt NOT BETWEEN '1900-01-01' AND '2200-12-31' THEN RAISE EXCEPTION 'bwi_invalid_intent' USING ERRCODE='22023'; END IF;
    INSERT INTO public.call_todos(id,congregation_id,establishment_id,householder_id,call_id,publisher_id,body,is_done,deadline_date)
      VALUES(p_record_id,p_workspace,p_establishment,p_contact,NULL,actor,btrim(p_next->>'body'),false,dt);
  END IF;
  INSERT INTO cong_bwi_private.receipts(owner_id,workspace_id,request_id,fingerprint,record_id,kind) VALUES(actor,p_workspace,p_request_id,fp,p_record_id,p_kind);
  RETURN jsonb_build_object('owner_id',actor,'workspace_id',p_workspace,'request_id',p_request_id,'kind',p_kind,'record_id',p_record_id,'outcome','saved');
END $$;
-- Only the scoped implementation can be reached by a signed-in user.
CREATE FUNCTION public.apply_bwi_row_action(p_workspace uuid,p_kind text,p_record_id uuid,p_request_id uuid,p_establishment uuid,p_contact uuid,p_base jsonb,p_next jsonb)
RETURNS jsonb LANGUAGE sql SECURITY INVOKER SET search_path='' AS $$
  SELECT cong_bwi_private.apply(p_workspace,p_kind,p_record_id,p_request_id,p_establishment,p_contact,p_base,p_next)
$$;
REVOKE ALL ON FUNCTION cong_bwi_private.apply(uuid,text,uuid,uuid,uuid,uuid,jsonb,jsonb),public.apply_bwi_row_action(uuid,text,uuid,uuid,uuid,uuid,jsonb,jsonb) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION cong_bwi_private.apply(uuid,text,uuid,uuid,uuid,uuid,jsonb,jsonb),public.apply_bwi_row_action(uuid,text,uuid,uuid,uuid,uuid,jsonb,jsonb) TO authenticated;
