-- Read-only cache hydration: one bounded request uses the existing scoped
-- planner read functions, never creates meetings or grants eligibility.
CREATE FUNCTION public.read_primary_planner_window(scope uuid, weeks date[])
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path='' AS $$
DECLARE day date; week_data jsonb; program_data jsonb; duty_data jsonb;
  occurrence jsonb; slot jsonb; duty_meeting jsonb; candidates jsonb;
  programs jsonb; eligible jsonb; duty_names jsonb; result jsonb := '[]'::jsonb;
BEGIN
  IF scope IS NULL OR weeks IS NULL OR cardinality(weeks) NOT BETWEEN 1 AND 8
     OR EXISTS (SELECT 1 FROM unnest(weeks) x(day) WHERE x.day IS NULL OR extract(isodow FROM x.day)<>1)
     OR cardinality(weeks)<>(SELECT count(DISTINCT x.day) FROM unnest(weeks) x(day)) THEN
    RAISE EXCEPTION 'program_invalid' USING ERRCODE='22023';
  END IF;
  FOREACH day IN ARRAY weeks LOOP
    week_data:=public.list_primary_program_week(scope,day);
    programs:='[]'::jsonb; duty_data:=NULL; duty_names:='[]'::jsonb;
    IF (week_data->>'can_manage_nonstudent')::boolean THEN
      duty_data:=public.list_primary_duty_meetings(scope,day);
      FOR duty_meeting IN SELECT value FROM jsonb_array_elements(duty_data->'meetings') LOOP
        FOR slot IN SELECT value FROM jsonb_array_elements(duty_meeting->'slots') LOOP
          IF (slot->>'draft_active')::boolean AND slot->>'assignee_id' IS NOT NULL THEN
            SELECT COALESCE(jsonb_agg(jsonb_build_object(
              'meeting_id',duty_meeting->>'id','template_id',slot->>'template_id',
              'slot_number',slot->'slot_number','member_id',p->>'member_id','label',p->>'label'
            )), '[]'::jsonb) INTO candidates
            FROM jsonb_array_elements(public.list_primary_duty_eligible(scope,(slot->>'template_id')::uuid)) x(p)
            WHERE p->>'member_id'=slot->>'assignee_id';
            duty_names:=duty_names||candidates;
          END IF;
        END LOOP;
      END LOOP;
    END IF;
    FOR occurrence IN SELECT value FROM jsonb_array_elements(week_data->'meetings') LOOP
      IF (occurrence->>'program_active')::boolean THEN
        program_data:=public.list_primary_program_plan(scope,(occurrence->>'meeting_id')::uuid);
        eligible:='[]'::jsonb;
        FOR slot IN SELECT value FROM jsonb_array_elements(program_data->'slots') LOOP
          IF (slot->>'draft_active')::boolean AND slot->'definition'->>'linked_weekly_role' IS NULL THEN
            -- The existing read itself authorizes this exact role and filters
            -- currently eligible publishers. No approval candidates or roster.
            candidates:=public.list_primary_program_eligible(scope,(occurrence->>'meeting_id')::uuid,slot->>'slot_key');
            IF jsonb_array_length(candidates)>250 THEN
              -- Preserve only the already-assigned label for exceptionally
              -- large lists; a normal online role picker remains available.
              SELECT COALESCE(jsonb_agg(p),'[]'::jsonb) INTO candidates FROM jsonb_array_elements(candidates) x(p)
              WHERE p->>'member_id'=slot->>'member_id';
              eligible:=eligible||jsonb_build_array(jsonb_build_object('slot_key',slot->>'slot_key','people',candidates,'complete',false));
            ELSE
              eligible:=eligible||jsonb_build_array(jsonb_build_object('slot_key',slot->>'slot_key','people',candidates,'complete',true));
            END IF;
          END IF;
        END LOOP;
        programs:=programs||jsonb_build_array(jsonb_build_object('program',program_data,'eligible',eligible));
      END IF;
    END LOOP;
    result:=result||jsonb_build_array(jsonb_build_object('week_start',day,'week',week_data,
      'programs',programs,'duties',duty_data,'duty_names',duty_names));
    IF octet_length(result::text)>1800000 THEN RAISE EXCEPTION 'program_limit' USING ERRCODE='54000'; END IF;
  END LOOP;
  RETURN result;
END $$;
REVOKE ALL ON FUNCTION public.read_primary_planner_window(uuid,date[]) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.read_primary_planner_window(uuid,date[]) TO authenticated;
