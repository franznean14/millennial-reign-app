-- Prepare an authorized planner's selected week from the congregation's
-- verified recurring meeting schedule. No background fan-out or publication.
create function cong_private.ensure_primary_program_week(scope uuid, week date)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  c public.congregations; zone text; local_week date; kind text; wall timestamp; starts timestamptz;
  o cong_private.duty_occurrences; occurrence uuid; preparation_status text:='ready';
  whole_week_exception boolean;
begin
  -- Also serializes with manual generation, exception changes, authority
  -- changes and draft revisions. Each existing operation rechecks authority.
  perform cong_private.program_lock(scope,true);
  if week is null or extract(isodow from week)<>1 then
    raise exception 'program_invalid' using errcode='22023';
  end if;
  select * into c from public.congregations where id=scope;
  select s.time_zone into zone from cong_private.duty_settings s where s.congregation_id=scope;
  -- The existing verified Mandurriao pilot's timezone is confirmed as
  -- Asia/Manila. No other scope may infer its timezone from an actor/device.
  if zone is null and scope='86325b59-6dfa-462a-9a29-bba0402d767b'::uuid then zone:='Asia/Manila'; end if;
  if zone is null then
    return cong_private.list_primary_program_week(scope,week)||jsonb_build_object('preparation_status','timezone_required');
  end if;
  local_week:=date_trunc('week',clock_timestamp() at time zone zone)::date;
  if week<local_week or week>local_week+112 then
    return cong_private.list_primary_program_week(scope,week)||jsonb_build_object('preparation_status','outside_window');
  end if;
  -- Any recorded exception signals this week needs human attention, not
  -- automatic creation of another missing occurrence.
  select exists(select 1 from cong_private.duty_occurrences a where a.congregation_id=scope and a.week_start=week
    and (a.cancelled or a.exception_kind<>'regular')) into whole_week_exception;
  if whole_week_exception then
    return cong_private.list_primary_program_week(scope,week)||jsonb_build_object('preparation_status','exception_review');
  end if;
  -- Persist the known timezone only when first preparing an eligible week.
  if not exists(select 1 from cong_private.duty_settings s where s.congregation_id=scope) then
    perform cong_private.configure_primary_duty_timezone(scope,zone);
  end if;
  foreach kind in array array['midweek','weekend'] loop
    select * into o from cong_private.duty_occurrences a where a.congregation_id=scope and a.week_start=week and a.meeting_type=kind;
    if not found then
      -- Use the existing occurrence generator's canonical wall clock, DST
      -- and future bounds. In the current week, one meeting may be past.
      if (kind='midweek' and (c.midweek_day is null or c.midweek_day not between 1 and 5 or c.midweek_start is null))
        or (kind='weekend' and (c.weekend_day is null or c.weekend_day not in (0,6) or c.weekend_start is null))
        or c.meeting_duration_minutes is null or c.meeting_duration_minutes not between 1 and 240 then
        preparation_status:='schedule_required'; continue;
      end if;
      wall:=week+case when kind='midweek' then (c.midweek_day+6)%7 else (c.weekend_day+6)%7 end
        +case when kind='midweek' then c.midweek_start else c.weekend_start end;
      starts:=wall at time zone zone;
      if starts<=clock_timestamp() then
        if preparation_status='ready' then preparation_status:='partly_elapsed'; end if;
        continue;
      end if;
      if starts at time zone zone is distinct from wall then preparation_status:='schedule_required'; continue; end if;
      occurrence:=cong_private.generate_primary_duty_meeting(scope,week,kind);
      select * into o from cong_private.duty_occurrences a where a.congregation_id=scope and a.id=occurrence;
    end if;
    -- Only initialize fresh/ordinary unreviewed drafts. Never reopen a
    -- reviewed/published duty-only occurrence or mutate an activated plan.
    if o.stage='draft' and o.published_revision is null and o.meeting_at>clock_timestamp()
      and not o.cancelled and o.exception_kind='regular'
      and not exists(select 1 from cong_private.program_plans p where p.congregation_id=scope and p.occurrence_id=o.id) then
      perform cong_private.activate_primary_program_plan(scope,o.id,o.revision);
    end if;
  end loop;
  return cong_private.list_primary_program_week(scope,week)||jsonb_build_object('preparation_status',preparation_status);
end $$;
create function public.ensure_primary_program_week(scope uuid,week date)
returns jsonb language sql security invoker set search_path='' as $$
  select cong_private.ensure_primary_program_week(scope,week)
$$;
revoke all on function cong_private.ensure_primary_program_week(uuid,date),public.ensure_primary_program_week(uuid,date) from public,anon,authenticated;
grant execute on function cong_private.ensure_primary_program_week(uuid,date),public.ensure_primary_program_week(uuid,date) to authenticated;

-- Explicit all-issue save: only populate new, regular, upcoming midweek
-- drafts with a reviewed saved workbook. Existing imports/part history are
-- not replaced, nor are any fixed role assignments altered.
create function cong_private.prepare_primary_workbook_issue(scope uuid,importer uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
  doc jsonb; w record; o cong_private.duty_occurrences; current_import uuid;
  prepared jsonb; result jsonb:='[]'::jsonb; status text; has_plan boolean;
begin
  perform cong_private.program_lock(scope,true);
  select i.payload into doc from cong_private.program_imports i where i.congregation_id=scope and i.id=importer;
  if doc is null or cong_private.program_validate_import(doc) is null or jsonb_array_length(doc->'weeks')>10 then
    raise exception 'program_import_invalid' using errcode='22023';
  end if;
  for w in select cong_private.program_day(value->'start') as week
    from jsonb_array_elements(doc->'weeks') order by 1 loop
    prepared:=cong_private.ensure_primary_program_week(scope,w.week);
    select * into o from cong_private.duty_occurrences a where a.congregation_id=scope and a.week_start=w.week and a.meeting_type='midweek';
    if not found or o.cancelled or o.meeting_at<=clock_timestamp() or o.exception_kind<>'regular'
      or (prepared->>'preparation_status') in ('exception_review','outside_window','timezone_required') then
      status:='unavailable';
    else
      select p.import_id into current_import from cong_private.program_plans p where p.congregation_id=scope and p.occurrence_id=o.id;
      has_plan:=found;
      if has_plan and current_import=importer then status:='already_saved';
      elsif not has_plan or current_import is not null or o.stage<>'draft' or o.published_revision is not null
        or exists(select 1 from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=o.id and s.slot_key like 'part:%') then
        status:='preserved';
      else
        perform cong_private.apply_primary_program_import(scope,o.id,o.revision,null,importer);
        status:='saved';
      end if;
    end if;
    result:=result||jsonb_build_array(jsonb_build_object('week_start',w.week,'status',status));
  end loop;
  return jsonb_build_object('account_id',auth.uid(),'congregation_id',scope,'import_id',importer,'weeks',result);
end $$;
create function public.prepare_primary_workbook_issue(scope uuid,importer uuid)
returns jsonb language sql security invoker set search_path='' as $$
  select cong_private.prepare_primary_workbook_issue(scope,importer)
$$;
revoke all on function cong_private.prepare_primary_workbook_issue(uuid,uuid),public.prepare_primary_workbook_issue(uuid,uuid) from public,anon,authenticated;
grant execute on function cong_private.prepare_primary_workbook_issue(uuid,uuid),public.prepare_primary_workbook_issue(uuid,uuid) to authenticated;
