-- Native meeting editor: one scoped, CAS-guarded mutation. Stable part numbers
-- remain identity keys; presentation ordering and title changes are separate
-- from the role and qualification contract. Existing published snapshots stay
-- immutable until the existing combined publication workflow runs.
create table cong_private.program_editor_receipts (
  congregation_id uuid not null references public.congregations(id),
  actor_id uuid not null references auth.users(id) on delete cascade,
  request_id uuid not null,
  request_payload jsonb not null,
  resulting_revision integer not null check(resulting_revision>0),
  created_at timestamptz not null default statement_timestamp(),
  primary key(congregation_id,actor_id,request_id)
);
alter table cong_private.program_editor_receipts enable row level security;
revoke all on cong_private.program_editor_receipts from public,anon,authenticated;
create function cong_private.edit_primary_program_parts(
  scope uuid, meeting uuid, want_revision integer, operation text,
  section text default null, part_number integer default null,
  title text default null, role_mode text default null, duration_minutes integer default null,
  order_numbers integer[] default null, request_id uuid default null
) returns integer language plpgsql security definer set search_path='' as $$
declare
  o cong_private.duty_occurrences; oldrow cong_private.program_slots;
  newdef jsonb; rules jsonb; rule jsonb; k text; n integer; pos integer;
  expected integer[]; changed boolean:=false; safe_title text;
  receipt cong_private.program_editor_receipts; payload jsonb; resulting integer;
begin
  perform cong_private.program_lock(scope,true);
  -- Reconcile the identical request only after current authority is verified.
  payload:=jsonb_build_object('meeting',meeting,'revision',want_revision,'operation',operation,'section',section,
    'part_number',part_number,'title',title,'role_mode',role_mode,'duration',duration_minutes,'order',order_numbers);
  if request_id is not null then
    if pg_column_size(payload)>8192 then raise exception 'program_editor_invalid' using errcode='22023';end if;
    select * into receipt from cong_private.program_editor_receipts r where r.congregation_id=scope and r.actor_id=auth.uid() and r.request_id=edit_primary_program_parts.request_id;
    if found then
      if receipt.request_payload is distinct from payload then raise exception 'program_editor_request_conflict' using errcode='40001';end if;
      return receipt.resulting_revision;
    end if;
  end if;
  o:=cong_private.duty_current_meeting(scope,meeting,want_revision);
  if o.exception_kind<>'regular' or not exists(
    select 1 from cong_private.program_plans p where p.congregation_id=scope and p.occurrence_id=meeting
  ) then raise exception 'program_editor_invalid' using errcode='22023';end if;
  if operation not in ('add','rename','reorder') or operation is null then
    raise exception 'program_editor_invalid' using errcode='22023';end if;
  if operation in ('add','rename') then
    safe_title:=cong_private.safe_territory_label(title,200);
    if safe_title is null or safe_title is distinct from btrim(title) or octet_length(safe_title)>800 then
      raise exception 'program_editor_invalid_title' using errcode='22023';end if;
  end if;
  if operation='add' then
    if part_number is not null or order_numbers is not null or duration_minutes is null or duration_minutes not between 1 and 60 then
      raise exception 'program_editor_invalid' using errcode='22023';end if;
    if o.meeting_type='midweek' then
      k:=case
        when section='treasures' and role_mode='presenter' then 'treasuresTalk'
        when section='treasures' and role_mode='student' then 'bibleReading'
        when section='fieldMinistry' and role_mode='presenter' then 'fieldMinistryDiscussion'
        when section='fieldMinistry' and role_mode='student' then 'studentTalk'
        when section='fieldMinistry' and role_mode='studentAssistant' then 'explainingBeliefsDemonstration'
        when section='living' and role_mode='presenter' then 'livingPart'
        when section='living' and role_mode='conductorReader' then 'congregationBibleStudy'
        else null end;
      rules:=cong_private.program_part_rules(k);
    elsif o.meeting_type='weekend' and role_mode='presenter' then
      k:=case section when 'publicMeeting' then 'weekendPublicPart' when 'watchtower' then 'weekendWatchtowerPart' end;
      rules:=case section when 'publicMeeting' then jsonb_build_array(cong_private.program_rule_slot('presenter','approvedPublicTalkSpeaker',0))
                when 'watchtower' then jsonb_build_array(cong_private.program_rule_slot('presenter','approvedWatchtowerConductor',0)) end;
    end if;
    if rules is null or k is null then raise exception 'program_editor_invalid_role' using errcode='22023';end if;
    -- Cap total retained rows, not merely active rows, to keep the read contract
    -- feasible. Never recycle a part identity or delete historical evidence.
    if (select count(*) from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting)+jsonb_array_length(rules)>64 then
      raise exception 'program_limit' using errcode='54000';end if;
    select greatest(999,coalesce(max((s.definition->>'number')::integer),999))+1 into n
      from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting;
    select greatest(999,coalesce(max(coalesce((s.definition->>'displayOrder')::integer,(s.definition->>'number')::integer)),999))+1 into pos
      from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting and s.draft_active and s.definition->>'section'=section;
    for rule in select value from jsonb_array_elements(rules) loop
      newdef:=jsonb_build_object('number',n,'section',section,'kind',k,'title',safe_title,
        'durationMinutes',duration_minutes,'role',rule->>'role','qualification',rule->>'qualification',
        'student',(rule->>'role') in ('student','assistant'),'rule',rule,'editorCustom',true,'displayOrder',pos);
      insert into cong_private.program_slots(congregation_id,occurrence_id,slot_key,definition)
        values(scope,meeting,'part:'||n||':'||(rule->>'role'),newdef);
      insert into cong_private.program_events(congregation_id,occurrence_id,revision,action,actor_id,slot_key,new_definition)
        values(scope,meeting,want_revision+1,'slot_added',auth.uid(),'part:'||n||':'||(rule->>'role'),newdef);
    end loop;
    changed:=true;
  elsif operation='rename' then
    if part_number is null or section is not null or role_mode is not null or duration_minutes is not null or order_numbers is not null then raise exception 'program_editor_invalid' using errcode='22023';end if;
    if not exists(select 1 from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting
      and s.draft_active and (s.definition->>'number')::integer=part_number) then raise exception 'program_editor_invalid_part' using errcode='22023';end if;
    for oldrow in select * from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting
      and s.draft_active and (s.definition->>'number')::integer=part_number loop
      newdef:=jsonb_set(oldrow.definition,'{title}',to_jsonb(safe_title));
      if newdef=oldrow.definition then continue;end if;
      -- Only a label changes. Retain exact role, qualification, approval and
      -- assignee. Published definition remains the prior label until publication.
      update cong_private.program_slots s set definition=newdef
        where s.congregation_id=scope and s.occurrence_id=meeting and s.slot_key=oldrow.slot_key;
      insert into cong_private.program_events(congregation_id,occurrence_id,revision,action,actor_id,slot_key,old_definition,new_definition)
        values(scope,meeting,want_revision+1,'slot_reconfigured',auth.uid(),oldrow.slot_key,oldrow.definition,newdef);
      changed:=true;
    end loop;
  else
    if section is null or part_number is not null or title is not null or role_mode is not null or duration_minutes is not null
      or order_numbers is null or cardinality(order_numbers) not between 1 and 64 or array_position(order_numbers,null) is not null
      or (o.meeting_type='midweek' and section not in ('treasures','fieldMinistry','living'))
      or (o.meeting_type='weekend' and section not in ('publicMeeting','watchtower')) then
      raise exception 'program_editor_invalid_order' using errcode='22023';end if;
    select array_agg(distinct (s.definition->>'number')::integer order by (s.definition->>'number')::integer) into expected
      from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting and s.draft_active
        and s.definition->>'section'=section and s.definition ? 'number';
    if expected is null or expected is distinct from (select array_agg(x order by x) from unnest(order_numbers) x) then
      raise exception 'program_editor_invalid_order' using errcode='22023';end if;
    -- Exact set/permutation scoped to one section. Stable keys and pairing
    -- references are untouched; all roles for a part share the same order.
    for oldrow in select * from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting
      and s.draft_active and s.definition->>'section'=section and s.definition ? 'number' loop
      pos:=array_position(order_numbers,(oldrow.definition->>'number')::integer);
      newdef:=jsonb_set(oldrow.definition,'{displayOrder}',to_jsonb(pos),true);
      if newdef=oldrow.definition then continue;end if;
      update cong_private.program_slots s set definition=newdef where s.congregation_id=scope and s.occurrence_id=meeting and s.slot_key=oldrow.slot_key;
      insert into cong_private.program_events(congregation_id,occurrence_id,revision,action,actor_id,slot_key,old_definition,new_definition)
        values(scope,meeting,want_revision+1,'slot_reconfigured',auth.uid(),oldrow.slot_key,oldrow.definition,newdef);
      changed:=true;
    end loop;
  end if;
  resulting:=want_revision;
  if changed then
    update cong_private.duty_occurrences set revision=revision+1,stage='draft',reviewed_by=null where congregation_id=scope and id=meeting;
    resulting:=want_revision+1;
  end if;
  if request_id is not null then
    insert into cong_private.program_editor_receipts(congregation_id,actor_id,request_id,request_payload,resulting_revision)
      values(scope,auth.uid(),request_id,payload,resulting);
  end if;
  return resulting;
end $$;
create function public.edit_primary_program_parts(scope uuid,meeting uuid,want_revision integer,operation text,
 section text default null,part_number integer default null,title text default null,role_mode text default null,duration_minutes integer default null,order_numbers integer[] default null,request_id uuid default null)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.edit_primary_program_parts(scope,meeting,want_revision,operation,section,part_number,title,role_mode,duration_minutes,order_numbers,request_id)
$$;
revoke all on function cong_private.edit_primary_program_parts(uuid,uuid,integer,text,text,integer,text,text,integer,integer[],uuid),
 public.edit_primary_program_parts(uuid,uuid,integer,text,text,integer,text,text,integer,integer[],uuid) from public,anon,authenticated;
grant execute on function cong_private.edit_primary_program_parts(uuid,uuid,integer,text,text,integer,text,text,integer,integer[],uuid),
 public.edit_primary_program_parts(uuid,uuid,integer,text,text,integer,text,text,integer,integer[],uuid) to authenticated;

create or replace function cong_private.preview_primary_program_import(scope uuid,meeting uuid,importer uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare o cong_private.duty_occurrences; prior uuid; result jsonb;
begin
  if not coalesce(cong_private.program_can_manage(scope,true),false) then raise exception 'program_forbidden' using errcode='42501';end if;
  select * into o from cong_private.duty_occurrences where congregation_id=scope and id=meeting;
  select p.import_id into prior from cong_private.program_plans p where p.congregation_id=scope and p.occurrence_id=meeting;
  if not found or o.meeting_type<>'midweek' or not exists(select 1 from cong_private.program_import_slots(scope,importer,o.week_start))
    then raise exception 'program_import_invalid' using errcode='22023';end if;
  select jsonb_build_object('meeting_revision',o.revision,'previous_import_id',prior,'proposed_import_id',importer,
    'source_fingerprint',(select i.source_fingerprint from cong_private.program_imports i where i.congregation_id=scope and i.id=importer),
    'diff',coalesce(jsonb_agg(jsonb_build_object('slot_key',coalesce(a.slot_key,b.slot_key),
      'change',case when a.slot_key is null then 'added' when b.slot_key is null then 'removed' else 'changed' end,
      'previous',a.definition,'proposed',b.definition) order by coalesce(a.slot_key,b.slot_key)),'[]'::jsonb))
    into result from (select s.slot_key,s.definition-'displayOrder' as definition from cong_private.program_slots s where s.congregation_id=scope
      and s.occurrence_id=meeting and s.slot_key like 'part:%' and s.draft_active and coalesce(s.definition->>'editorCustom','false')<>'true') a
    full join cong_private.program_import_slots(scope,importer,o.week_start) b using(slot_key)
    where a.definition is distinct from b.definition;
  return result;
end $$;

create or replace function cong_private.apply_primary_program_import(scope uuid,meeting uuid,want_revision integer,reviewed_previous_import uuid,importer uuid)
returns integer language plpgsql security definer set search_path='' as $$
declare o cong_private.duty_occurrences; previous uuid; oldrow cong_private.program_slots; candidate record;
begin
  perform cong_private.program_lock(scope,true);
  o:=cong_private.duty_current_meeting(scope,meeting,want_revision);
  select p.import_id into previous from cong_private.program_plans p where p.congregation_id=scope and p.occurrence_id=meeting;
  if not found or previous is distinct from reviewed_previous_import then raise exception 'program_revision_conflict' using errcode='40001';end if;
  if o.meeting_type<>'midweek' or not exists(select 1 from cong_private.program_import_slots(scope,importer,o.week_start))
    then raise exception 'program_import_invalid' using errcode='22023';end if;
  if previous is not distinct from importer then return want_revision;end if;
  if (select count(*) from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting)
     +(select count(*) from cong_private.program_import_slots(scope,importer,o.week_start) incoming_slot where not exists(
        select 1 from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting and s.slot_key=incoming_slot.slot_key))>64
    then raise exception 'program_limit' using errcode='54000';end if;
  for oldrow in select s.* from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting
    and s.slot_key like 'part:%' and s.draft_active and coalesce(s.definition->>'editorCustom','false')<>'true' and not exists(select 1 from cong_private.program_import_slots(scope,importer,o.week_start) c where c.slot_key=s.slot_key)
  loop
    update cong_private.program_slots s set draft_active=false,definition_revision=definition_revision+1,assignment_revision=assignment_revision+1,
      member_id=null,selection_origin=null,accepted_source_revision=null where s.congregation_id=scope and s.occurrence_id=meeting and s.slot_key=oldrow.slot_key;
    insert into cong_private.program_events(congregation_id,occurrence_id,revision,action,actor_id,slot_key,old_member_id,old_definition)
      values(scope,meeting,want_revision+1,'slot_removed',auth.uid(),oldrow.slot_key,oldrow.member_id,oldrow.definition);
  end loop;
  for candidate in select * from cong_private.program_import_slots(scope,importer,o.week_start) loop
    select s.* into oldrow from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting and s.slot_key=candidate.slot_key;
    if found then
      if oldrow.draft_active and (oldrow.definition-'displayOrder')=candidate.definition then continue;end if;
      update cong_private.program_slots s set draft_active=true,definition=candidate.definition,definition_revision=definition_revision+1,
        assignment_revision=assignment_revision+1,member_id=null,selection_origin=null,accepted_source_revision=null
        where s.congregation_id=scope and s.occurrence_id=meeting and s.slot_key=candidate.slot_key;
      insert into cong_private.program_events(congregation_id,occurrence_id,revision,action,actor_id,slot_key,old_member_id,old_definition,new_definition)
        values(scope,meeting,want_revision+1,case when oldrow.draft_active then 'slot_reconfigured' else 'slot_added' end,
          auth.uid(),candidate.slot_key,oldrow.member_id,oldrow.definition,candidate.definition);
    else
      insert into cong_private.program_slots(congregation_id,occurrence_id,slot_key,definition)
        values(scope,meeting,candidate.slot_key,candidate.definition);
      insert into cong_private.program_events(congregation_id,occurrence_id,revision,action,actor_id,slot_key,new_definition)
        values(scope,meeting,want_revision+1,'slot_added',auth.uid(),candidate.slot_key,candidate.definition);
    end if;
  end loop;
  update cong_private.program_plans p set import_id=importer where p.congregation_id=scope and p.occurrence_id=meeting;
  update cong_private.duty_occurrences set revision=revision+1,stage='draft',reviewed_by=null where congregation_id=scope and id=meeting;
  insert into cong_private.program_events(congregation_id,occurrence_id,revision,action,actor_id,old_import_id,new_import_id)
    values(scope,meeting,want_revision+1,'import',auth.uid(),previous,importer);
  return want_revision+1;
end $$;

create or replace function cong_private.prepare_primary_workbook_issue(scope uuid,importer uuid)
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
        or exists(select 1 from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=o.id and s.slot_key like 'part:%' and coalesce(s.definition->>'editorCustom','false')<>'true') then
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
