-- Local stacked proposal. One existing meeting occurrence and CAS for duties
-- and program. No direct table grants, assignment automation, roster expansion,
-- affiliated visitor permission, or production activation.
create table cong_private.program_authorities (
  congregation_id uuid not null references public.congregations(id),
  member_id uuid not null,
  capability text not null check(capability in ('overseer','student_helper')),
  granted_by uuid not null,
  active boolean not null,
  revision integer not null check(revision>0),
  primary key(congregation_id,member_id,capability)
);
create table cong_private.program_settings (
  congregation_id uuid primary key references public.congregations(id),
  regular_conductor_id uuid,
  revision integer not null check(revision>0)
);
create table cong_private.program_imports (
  congregation_id uuid not null references public.congregations(id),
  id uuid not null default gen_random_uuid(),
  issue_start date not null,
  parser_version text not null check(parser_version='english-s38-2026-08-v2'),
  source_fingerprint text not null check(source_fingerprint ~ '^[0-9a-f]{64}$'),
  metadata_digest text not null,
  payload jsonb not null,
  registered_by uuid not null,
  registered_at timestamptz not null default statement_timestamp(),
  primary key(congregation_id,id),
  unique(congregation_id,source_fingerprint)
);
create table cong_private.program_plans (
  congregation_id uuid not null,
  occurrence_id uuid not null,
  import_id uuid,
  review_authority_revision integer,
  primary key(congregation_id,occurrence_id),
  foreign key(congregation_id,occurrence_id) references cong_private.duty_occurrences(congregation_id,id),
  foreign key(congregation_id,import_id) references cong_private.program_imports(congregation_id,id)
);
create table cong_private.program_slots (
  congregation_id uuid not null,
  occurrence_id uuid not null,
  slot_key text not null,
  definition jsonb not null,
  definition_revision integer not null default 1 check(definition_revision>0),
  draft_active boolean not null default true,
  member_id uuid,
  pending_visitor boolean not null default false,
  selection_origin text check(selection_origin in ('manual_override','accepted_suggestion')),
  accepted_source_revision integer,
  assignment_revision integer not null default 1 check(assignment_revision>0),
  published_member_id uuid,
  published_definition jsonb,
  published_definition_revision integer,
  primary key(congregation_id,occurrence_id,slot_key),
  foreign key(congregation_id,occurrence_id) references cong_private.program_plans(congregation_id,occurrence_id),
  check(not pending_visitor or (member_id is null and slot_key='role:public_talk_speaker')),
  check((selection_origin='accepted_suggestion') is not true or (accepted_source_revision is not null and member_id is not null)),
  check((selection_origin='accepted_suggestion') is true or accepted_source_revision is null),
  check((published_definition is null)=(published_definition_revision is null))
);
create index program_slot_member_idx on cong_private.program_slots(congregation_id,member_id);
create index program_slot_published_idx on cong_private.program_slots(congregation_id,published_member_id);
-- Approval is bound to the exact slot definition, not a free-form qualification
-- label or a client-supplied role. A changed part never inherits old approval.
create table cong_private.program_eligibility (
  congregation_id uuid not null,
  occurrence_id uuid not null,
  slot_key text not null,
  definition_revision integer not null,
  member_id uuid not null,
  approved boolean not null,
  revision integer not null check(revision>0),
  approved_by uuid not null,
  primary key(congregation_id,occurrence_id,slot_key,definition_revision,member_id),
  foreign key(congregation_id,occurrence_id,slot_key) references cong_private.program_slots(congregation_id,occurrence_id,slot_key)
);
create table cong_private.program_pair_reviews (
  congregation_id uuid not null,
  occurrence_id uuid not null,
  part_number integer not null,
  student_assignment_revision integer not null,
  assistant_assignment_revision integer not null,
  reviewed_by uuid not null,
  authority_revision integer not null,
  reviewed_at timestamptz not null default statement_timestamp(),
  primary key(congregation_id,occurrence_id,part_number),
  foreign key(congregation_id,occurrence_id) references cong_private.program_plans(congregation_id,occurrence_id)
);
-- Separate scope-protected event storage, same canonical occurrence revision.
-- Operational-only coordinator cannot read program participant events.
create table cong_private.program_events (
  id uuid primary key default gen_random_uuid(),
  congregation_id uuid not null,
  occurrence_id uuid not null,
  revision integer not null check(revision>0),
  action text not null check(action in ('activate','import','slot_added','slot_removed','slot_reconfigured','eligibility','assign','pair_review','review','publish','published_assignment')),
  actor_id uuid not null,
  changed_at timestamptz not null default statement_timestamp(),
  slot_key text, old_member_id uuid,new_member_id uuid,
  old_pending_visitor boolean,new_pending_visitor boolean,
  old_definition jsonb,new_definition jsonb,
  old_import_id uuid,new_import_id uuid,
  old_origin text,new_origin text, old_source_revision integer,new_source_revision integer,
  foreign key(congregation_id,occurrence_id) references cong_private.program_plans(congregation_id,occurrence_id)
);
create index program_events_occurrence_idx on cong_private.program_events(congregation_id,occurrence_id,revision);
alter table cong_private.program_authorities enable row level security;
alter table cong_private.program_settings enable row level security;
alter table cong_private.program_imports enable row level security;
alter table cong_private.program_plans enable row level security;
alter table cong_private.program_slots enable row level security;
alter table cong_private.program_eligibility enable row level security;
alter table cong_private.program_pair_reviews enable row level security;
alter table cong_private.program_events enable row level security;
revoke all on cong_private.program_authorities,cong_private.program_settings,cong_private.program_imports,cong_private.program_plans,cong_private.program_slots,cong_private.program_eligibility,cong_private.program_pair_reviews,cong_private.program_events from public,anon,authenticated;

-- Immutable scope authority audit covers role/eligibility grant and revocation,
-- including trigger-driven invalidation. Raw authority evidence never exposed.
create table cong_private.planner_authority_events (
  id bigint generated always as identity primary key,
  congregation_id uuid not null references public.congregations(id),
  source text not null check(source in ('program_authorities','program_settings','program_eligibility','duty_coordinators','duty_eligibility')),
  actor_id uuid,
  member_id uuid, old_member_id uuid, new_member_id uuid,
  capability text, template_id uuid, occurrence_id uuid, slot_key text, definition_revision integer,
  old_revision integer, new_revision integer not null,
  old_active boolean,new_active boolean,
  changed_at timestamptz not null default statement_timestamp()
);
create index planner_authority_scope_idx on cong_private.planner_authority_events(congregation_id,id);
alter table cong_private.planner_authority_events enable row level security;
revoke all on cong_private.planner_authority_events from public,anon,authenticated;
create function cong_private.log_planner_authority()
returns trigger language plpgsql security definer set search_path='' as $$
declare a jsonb; b jsonb:=to_jsonb(new);
begin
  if tg_op='UPDATE' then a:=to_jsonb(old); if a=b then return null;end if;end if;
  insert into cong_private.planner_authority_events(congregation_id,source,actor_id,member_id,old_member_id,new_member_id,
    capability,template_id,occurrence_id,slot_key,definition_revision,old_revision,new_revision,old_active,new_active)
  values ((b->>'congregation_id')::uuid,tg_table_name,auth.uid(),(b->>'member_id')::uuid,
    (a->>'regular_conductor_id')::uuid,(b->>'regular_conductor_id')::uuid,b->>'capability',(b->>'template_id')::uuid,
    (b->>'occurrence_id')::uuid,b->>'slot_key',(b->>'definition_revision')::integer,(a->>'revision')::integer,(b->>'revision')::integer,
    coalesce((a->>'active')::boolean,(a->>'approved')::boolean),coalesce((b->>'active')::boolean,(b->>'approved')::boolean));
  return null;
end $$;
create trigger trg_program_authorities_audit after insert or update on cong_private.program_authorities for each row execute function cong_private.log_planner_authority();
create trigger trg_program_settings_audit after insert or update on cong_private.program_settings for each row execute function cong_private.log_planner_authority();
create trigger trg_program_eligibility_audit after insert or update on cong_private.program_eligibility for each row execute function cong_private.log_planner_authority();
create trigger trg_duty_coordinators_audit after insert or update on cong_private.duty_coordinators for each row execute function cong_private.log_planner_authority();
create trigger trg_duty_eligibility_audit after insert or update on cong_private.duty_eligibility for each row execute function cong_private.log_planner_authority();
create function cong_private.program_overseer(scope uuid,member uuid)
returns boolean language sql stable set search_path='' as $$
  select cong_private.duty_elder(scope,member) and exists(
    select 1 from cong_private.program_authorities a where a.congregation_id=scope and a.member_id=member
      and a.capability='overseer' and a.active and cong_private.duty_elder(scope,a.granted_by))
$$;
create function cong_private.program_student_helper(scope uuid,member uuid)
returns boolean language sql stable set search_path='' as $$
  select cong_private.duty_member(scope,member) and exists(
    select 1 from public.profiles p where p.id=member and p.privileges && array['Elder','Ministerial Servant']::text[])
    and exists(select 1 from cong_private.program_authorities a where a.congregation_id=scope and a.member_id=member
      and a.capability='student_helper' and a.active and cong_private.program_overseer(scope,a.granted_by))
$$;
create function cong_private.program_can_manage(scope uuid,nonstudent boolean)
returns boolean language sql stable set search_path='' as $$
  select cong_private.duty_token_valid(true)
    and (cong_private.program_overseer(scope,auth.uid())
      or (not nonstudent and cong_private.program_student_helper(scope,auth.uid())))
$$;
create function cong_private.program_lock(scope uuid,nonstudent boolean)
returns void language plpgsql set search_path='' as $$
begin
  if not coalesce(cong_private.program_can_manage(scope,nonstudent),false)
    then raise exception 'program_forbidden' using errcode='42501';end if;
  perform 1 from public.congregations c where c.id=scope for update;
  if not found then raise exception 'program_forbidden' using errcode='42501';end if;
  perform 1 from cong_private.planner_rollout r where r.congregation_id=scope and r.enabled for share;
  if not found then raise exception 'program_forbidden' using errcode='42501';end if;
  -- Lock actor, granting Overseer/Elder and the latter's grantor; congregation
  -- serialization prevents concurrent delegation edits, current profile and
  -- MFA locks prevent transfer/role/factor changes during the mutation.
  perform 1 from public.profiles p join auth.users u on u.id=p.id
    where p.id=auth.uid() or p.id in (
      select a.granted_by from cong_private.program_authorities a
      where a.congregation_id=scope and a.member_id=auth.uid() and a.active
      union
      select a.granted_by from cong_private.program_authorities a
      join cong_private.program_authorities h on h.congregation_id=a.congregation_id and h.granted_by=a.member_id
      where a.congregation_id=scope and a.active and h.active and h.member_id=auth.uid())
    order by p.id for share of p,u;
  perform 1 from auth.mfa_factors f where f.user_id=auth.uid() and f.status='verified' for share;
  perform 1 from auth.sessions s where s.id=(auth.jwt()->>'session_id')::uuid and s.user_id=auth.uid() for share;
  if not found then raise exception 'program_forbidden' using errcode='42501';end if;
  if not coalesce(cong_private.program_can_manage(scope,nonstudent),false)
    then raise exception 'program_forbidden' using errcode='42501';end if;
end $$;
create function cong_private.program_profile_changed()
returns trigger language plpgsql security definer set search_path='' as $$
declare left_scope boolean; lost_elder boolean; lost_helper boolean; lost_qualification boolean;
begin
  if tg_op='DELETE' then left_scope:=true;lost_elder:=true;lost_helper:=true;lost_qualification:=true;
  else
    left_scope:=new.congregation_id is distinct from old.congregation_id or new.is_congregation_guest is true;
    lost_elder:=not coalesce(new.privileges @> array['Elder']::text[],false);
    lost_helper:=not coalesce(new.privileges && array['Elder','Ministerial Servant']::text[],false);
    lost_qualification:=(old.privileges @> array['Elder']::text[] and lost_elder) or (old.privileges && array['Elder','Ministerial Servant']::text[] and lost_helper);
  end if;
  if left_scope or lost_qualification then
    update cong_private.program_eligibility set approved=false,revision=revision+1 where member_id=old.id and approved;
    update cong_private.program_settings set regular_conductor_id=null,revision=revision+1 where regular_conductor_id=old.id;
  end if;
  if left_scope or lost_elder or lost_helper then
    -- Revoke all affected Overseer grants first; helpers issued by any such
    -- Overseer also remain revoked even if that Overseer is later reappointed.
    with dead as (
      update cong_private.program_authorities a set active=false,revision=revision+1
      where a.active and a.capability='overseer' and (a.member_id=old.id and (left_scope or lost_elder)
        or a.granted_by=old.id and (left_scope or lost_elder))
      returning a.congregation_id,a.member_id
    )
    update cong_private.program_authorities h set active=false,revision=revision+1
    where h.active and h.capability='student_helper'
      and ((h.member_id=old.id and (left_scope or lost_helper))
        or (h.granted_by=old.id and (left_scope or lost_elder))
        or exists(select 1 from dead d where d.congregation_id=h.congregation_id and d.member_id=h.granted_by));
  end if;
  return null;
end $$;
create trigger trg_program_profile_changed after update of congregation_id,is_congregation_guest,privileges or delete on public.profiles
  for each row execute function cong_private.program_profile_changed();

-- Overseer must be explicitly appointed by a different current verified Elder.
-- A student helper is explicitly authorized by an already appointed Overseer.
-- No self-grant, inherited platform powers, or generic student-assignment access.
create function cong_private.set_primary_program_authority(scope uuid,member uuid,cap text,want_revision integer,enabled boolean)
returns integer language plpgsql security definer set search_path='' as $$
declare previous cong_private.program_authorities;
begin
  perform cong_private.duty_lock(scope,true);
  if cap is null or cap not in ('overseer','student_helper') or member is null or member=auth.uid()
    or want_revision is null or want_revision<0 or enabled is null then raise exception 'program_invalid' using errcode='22023'; end if;
  if cap='student_helper' and enabled and not cong_private.program_overseer(scope,auth.uid())
    then raise exception 'program_forbidden' using errcode='42501'; end if;
  if enabled then
    perform 1 from public.profiles p join auth.users u on u.id=p.id where p.id=member for share of p,u;
    if not cong_private.duty_member(scope,member)
       or not exists(select 1 from public.profiles p where p.id=member and
        case when cap='overseer' then p.privileges @> array['Elder']::text[] else p.privileges && array['Elder','Ministerial Servant']::text[] end)
       then raise exception 'program_invalid' using errcode='22023';end if;
  end if;
  select * into previous from cong_private.program_authorities a where a.congregation_id=scope and a.member_id=member and a.capability=cap;
  if coalesce(previous.revision,0)<>want_revision or (want_revision=0 and not enabled)
    then raise exception 'program_revision_conflict' using errcode='40001'; end if;
  -- Limit active Overseer to explicit one primary designated appointment;
  -- revoke existing appointment before creating a different one.
  if enabled and cap='overseer' and exists(select 1 from cong_private.program_authorities a where a.congregation_id=scope
    and a.capability='overseer' and a.active and a.member_id<>member)
    then raise exception 'program_overseer_already_appointed' using errcode='22023';end if;
  if want_revision=0 and (select count(*) from cong_private.program_authorities a where a.congregation_id=scope)>=1000
    then raise exception 'program_limit' using errcode='54000';end if;
  insert into cong_private.program_authorities values(scope,member,cap,auth.uid(),enabled,want_revision+1)
    on conflict(congregation_id,member_id,capability) do update set granted_by=excluded.granted_by,active=excluded.active,revision=excluded.revision;
  if cap='overseer' and not enabled then
    update cong_private.program_authorities h set active=false,revision=revision+1
      where h.congregation_id=scope and h.capability='student_helper' and h.active and h.granted_by=member;
  end if;
  return want_revision+1;
end $$;

-- The importer validates the exact bounded Swift Codable contract. Review
-- diagnostics and unresolved exception flags are not accepted into planner
-- persistence. Elder must resolve in the import editor/review workflow first.
create function cong_private.program_day(value jsonb)
returns date language plpgsql immutable set search_path='' as $$
declare y integer;m integer;d integer;
begin
  if jsonb_typeof(value)<>'object' or value - 'year' - 'month' - 'day'<>'{}'::jsonb
    or jsonb_typeof(value->'year') is distinct from 'number' or jsonb_typeof(value->'month') is distinct from 'number'
    or jsonb_typeof(value->'day') is distinct from 'number'
    or (value->>'year') !~ '^[0-9]{1,4}$' or (value->>'month') !~ '^[0-9]{1,2}$' or (value->>'day') !~ '^[0-9]{1,2}$'
    then return null; end if;
  y:=(value->>'year')::integer;m:=(value->>'month')::integer;d:=(value->>'day')::integer;
  if y not between 1900 and 2200 then return null;end if;
  return make_date(y,m,d);
exception when others then return null;
end $$;
create function cong_private.program_rule_slot(r text,q text,paragraph integer,pairing text default null)
returns jsonb language sql immutable set search_path='' as $$
  select jsonb_strip_nulls(jsonb_build_object('role',r,'qualification',q,'pairingWithStudent',pairing,
    'requiresLocalApproval',true,'conditionalOnLocalSchedule',false,'ruleReference','S-38-E 8/26 ¶'||paragraph))
$$;
create function cong_private.program_part_rules(k text)
returns jsonb language sql immutable set search_path='' as $$
  select case k
    when 'treasuresTalk' then jsonb_build_array(cong_private.program_rule_slot('presenter','elderOrQualifiedMinisterialServant',3))
    when 'spiritualGems' then jsonb_build_array(cong_private.program_rule_slot('presenter','elderOrQualifiedMinisterialServant',4))
    when 'bibleReading' then jsonb_build_array(cong_private.program_rule_slot('student','approvedMaleStudent',5))
    when 'startingConversation' then jsonb_build_array(cong_private.program_rule_slot('student','approvedStudent',7),cong_private.program_rule_slot('assistant','approvedAssistant',7,'sameGenderOrFamilyMember'))
    when 'followingUp' then jsonb_build_array(cong_private.program_rule_slot('student','approvedStudent',8),cong_private.program_rule_slot('assistant','approvedAssistant',8,'sameGender'))
    when 'whatWouldYouSay' then jsonb_build_array(cong_private.program_rule_slot('presenter','elderOrQualifiedMinisterialServant',9))
    when 'makingDisciples' then jsonb_build_array(cong_private.program_rule_slot('student','approvedStudent',10),cong_private.program_rule_slot('assistant','approvedAssistant',10,'sameGender'))
    when 'explainingBeliefsTalk' then jsonb_build_array(cong_private.program_rule_slot('student','approvedMaleStudent',11))
    when 'explainingBeliefsDemonstration' then jsonb_build_array(cong_private.program_rule_slot('student','approvedStudent',11),cong_private.program_rule_slot('assistant','approvedAssistant',11,'sameGenderOrFamilyMember'))
    when 'studentTalk' then jsonb_build_array(cong_private.program_rule_slot('student','approvedMaleStudent',12))
    when 'fieldMinistryDiscussion' then jsonb_build_array(cong_private.program_rule_slot('presenter','elderOrQualifiedMinisterialServant',6))
    when 'chairmanTalk' then jsonb_build_array(cong_private.program_rule_slot('chairman','approvedChairman',25)||jsonb_build_object('ruleReference','Workbook explicit instruction · S-38-E 8/26 ¶25'))
    when 'serviceOverseerTalk' then jsonb_build_array(cong_private.program_rule_slot('presenter','approvedServiceOverseer',16)||jsonb_build_object('ruleReference','Workbook explicit instruction · S-38-E 8/26 ¶16'))
    when 'livingPart' then jsonb_build_array(cong_private.program_rule_slot('presenter','elderOrQualifiedMinisterialServant',16))
    when 'localNeeds' then jsonb_build_array(cong_private.program_rule_slot('presenter','elder',16))
    when 'congregationBibleStudy' then jsonb_build_array(cong_private.program_rule_slot('conductor','approvedBibleStudyConductor',17),cong_private.program_rule_slot('reader','approvedBibleStudyReader',17))
    else null end
$$;
create function cong_private.program_validate_import(doc jsonb)
returns date language plpgsql stable set search_path='' as $$
declare issue jsonb; w jsonb; p jsonb; expected jsonb; r jsonb; issue_date date; wstart date; wend date; prev date:=null;
  actual_starts date[]:='{}'; expected_starts date[]:='{}'; canonical_starts date[];
  n integer; duration integer; field_time integer; living_time integer; field_parts integer; living_parts integer; section_order integer; section_rank integer;
  k text; fmt text; section text; rules jsonb; first_kind text; last_kind text;
begin
  if doc is null or pg_column_size(doc)>250000 or jsonb_typeof(doc)<>'object'
    or doc-'sourceFingerprint'-'issue'-'weeks'-'reviewIssues'<>'{}'::jsonb
    or jsonb_typeof(doc->'sourceFingerprint') is distinct from 'string' or (doc->>'sourceFingerprint') !~ '^[0-9a-f]{64}$'
    or doc->'reviewIssues' is distinct from '[]'::jsonb or jsonb_typeof(doc->'weeks') is distinct from 'array'
    or jsonb_array_length(doc->'weeks') not between 1 and 10 then return null;end if;
  issue:=doc->'issue';expected:=issue->'expectedWeekStarts';
  if jsonb_typeof(issue) is distinct from 'object' or issue-'startYear'-'startMonth'-'expectedWeekStarts'<>'{}'::jsonb
    or jsonb_typeof(issue->'startYear') is distinct from 'number' or jsonb_typeof(issue->'startMonth') is distinct from 'number'
    or (issue->>'startYear') !~ '^[0-9]{4}$' or (issue->>'startMonth') !~ '^[0-9]{1,2}$'
    or (issue->>'startYear')::integer not between 1900 and 2199 or (issue->>'startMonth')::integer not between 1 and 12
    or jsonb_typeof(expected) is distinct from 'array' or jsonb_array_length(expected) not between 1 and 10 then return null;end if;
  issue_date:=make_date((issue->>'startYear')::integer,(issue->>'startMonth')::integer,1);
  select array_agg(d::date order by d) into canonical_starts from generate_series(issue_date,(issue_date+interval '2 months'-interval '1 day')::date,'1 day'::interval) d where extract(isodow from d)=1;
  for w in select value from jsonb_array_elements(expected) loop
    wstart:=cong_private.program_day(w);if wstart is null then return null;end if;expected_starts:=array_append(expected_starts,wstart);
  end loop;
  if expected_starts is distinct from canonical_starts then return null;end if;
  for w in select value from jsonb_array_elements(doc->'weeks') loop
    if jsonb_typeof(w)<>'object' or w-'start'-'end'-'parts'-'possibleExceptions'<>'{}'::jsonb
      or w->'possibleExceptions' is distinct from '[]'::jsonb or jsonb_typeof(w->'parts') is distinct from 'array'
      or jsonb_array_length(w->'parts') not between 6 and 15 then return null;end if;
    wstart:=cong_private.program_day(w->'start');wend:=cong_private.program_day(w->'end');
    if wstart is null or wend is distinct from wstart+6 or extract(isodow from wstart)<>1
      or (prev is not null and wstart<>prev+7) then return null;end if;
    actual_starts:=array_append(actual_starts,wstart);prev:=wstart;
    n:=0;field_time:=0;living_time:=0;field_parts:=0;living_parts:=0;section_order:=0;last_kind:=null;
    for p in select value from jsonb_array_elements(w->'parts') loop
      n:=n+1;
      if jsonb_typeof(p)<>'object' or p-'number'-'section'-'title'-'durationMinutes'-'kind'-'format'-'theme'-'ministrySetting'-'references'-'slots'<>'{}'::jsonb
        or jsonb_typeof(p->'number') is distinct from 'number' or (p->>'number') !~ '^[0-9]{1,2}$' or (p->>'number')::integer<>n
        or jsonb_typeof(p->'title') is distinct from 'string' or octet_length(p->>'title')>200
        or cong_private.safe_territory_label(p->>'title',200) is null
        or jsonb_typeof(p->'durationMinutes') is distinct from 'number' or (p->>'durationMinutes') !~ '^[0-9]{1,2}$'
        or (p->>'durationMinutes')::integer not between 1 and 30
        or jsonb_typeof(p->'section') is distinct from 'string' or jsonb_typeof(p->'kind') is distinct from 'string' or jsonb_typeof(p->'format') is distinct from 'string'
        or jsonb_typeof(p->'references') is distinct from 'array' or jsonb_array_length(p->'references')>12
        or (p ? 'theme' and not (jsonb_typeof(p->'theme')='string' and octet_length(p->>'theme')<=720 and cong_private.safe_territory_label(p->>'theme',180) is not null))
        or (p ? 'ministrySetting' and (jsonb_typeof(p->'ministrySetting') is distinct from 'string' or (p->>'ministrySetting') not in ('houseToHouse','informalWitnessing','publicWitnessing')))
        then return null;end if;
      for r in select value from jsonb_array_elements(p->'references') loop
        if jsonb_typeof(r)<>'string' or octet_length(r#>>'{}')>80 or cong_private.safe_territory_label(r#>>'{}',80) is null
          then return null;end if;
      end loop;
      section:=p->>'section';k:=p->>'kind';fmt:=p->>'format';duration:=(p->>'durationMinutes')::integer;last_kind:=k;
      rules:=cong_private.program_part_rules(k);
      if rules is null or p->'slots' is distinct from rules then return null;end if;
      section_rank:=case section when 'treasures' then 1 when 'fieldMinistry' then 2 when 'living' then 3 else 0 end;
      if section_rank=0 or section_rank<section_order or section_rank>section_order+1 then return null;end if;section_order:=section_rank;
      if section='treasures' then
        if not ((n=1 and k='treasuresTalk' and fmt='talk' and duration=10)
          or (n=2 and k='spiritualGems' and fmt='questionAndAnswer' and duration=10)
          or (n=3 and k='bibleReading' and fmt='reading' and duration=4)) then return null;end if;
      elsif section='fieldMinistry' then
        if n<=3 or not ((k in ('startingConversation','followingUp','makingDisciples','explainingBeliefsDemonstration') and fmt='demonstration')
          or (k in ('explainingBeliefsTalk','studentTalk','chairmanTalk') and fmt='talk')
          or (k in ('whatWouldYouSay','fieldMinistryDiscussion') and fmt='discussion')) then return null;end if;
        field_parts:=field_parts+1;field_time:=field_time+duration;
      else
        if not ((k in ('localNeeds','livingPart') and fmt in ('other','discussion','talk','demonstration'))
          or (k in ('chairmanTalk','serviceOverseerTalk') and fmt='talk')
          or (k='congregationBibleStudy' and fmt='study' and duration=30 and n=jsonb_array_length(w->'parts'))) then return null;end if;
        if k<>'congregationBibleStudy' then living_time:=living_time+duration;living_parts:=living_parts+1;end if;
      end if;
      if p ? 'ministrySetting' and section<>'fieldMinistry' then return null;end if;
    end loop;
    if field_parts<1 or field_time>15 or living_parts not between 1 and 2 or living_time<>15 or section_order<>3 or last_kind<>'congregationBibleStudy' then return null;end if;
  end loop;
  if actual_starts is distinct from expected_starts then return null;end if;
  return issue_date;
exception when others then return null;
end $$;
create function cong_private.register_primary_program_import(scope uuid,parser text,doc jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare start_date date; fingerprint text; digest text; prior cong_private.program_imports; result uuid;
begin
  perform cong_private.program_lock(scope,true);
  if parser is distinct from 'english-s38-2026-08-v2' then raise exception 'program_import_invalid' using errcode='22023';end if;
  start_date:=cong_private.program_validate_import(doc);
  if start_date is null then raise exception 'program_import_review_required' using errcode='22023';end if;
  fingerprint:=doc->>'sourceFingerprint';
  digest:=encode(sha256(convert_to((doc-'sourceFingerprint')::text,'UTF8')),'hex');
  select * into prior from cong_private.program_imports i where i.congregation_id=scope and i.source_fingerprint=fingerprint;
  if found then
    if prior.metadata_digest<>digest or prior.payload is distinct from doc then raise exception 'program_import_fingerprint_conflict' using errcode='22023';end if;
    return prior.id;
  end if;
  if (select count(*) from cong_private.program_imports i where i.congregation_id=scope and i.issue_start=start_date)>=25
    or (select count(*) from cong_private.program_imports i where i.congregation_id=scope)>=2500
    then raise exception 'program_limit' using errcode='54000';end if;
  insert into cong_private.program_imports(congregation_id,issue_start,parser_version,source_fingerprint,metadata_digest,payload,registered_by)
    values(scope,start_date,parser,fingerprint,digest,doc,auth.uid()) returning id into result;
  return result;
end $$;

-- Fixed program slots share the existing occurrence and revisions. Advisory
-- defaults use explicit source keys and local approvals; never auto-assigned.
create function cong_private.program_fixed_slots(kind text)
returns table(slot_key text,definition jsonb) language sql immutable set search_path='' as $$
  select 'role:'||r, jsonb_build_object('role',r,'title',title,'qualification',q,'student',false)
    from (values ('chairman','Chairman','approvedChairman',true),
                 ('public_talk_speaker','Public talk speaker','approvedPublicTalkSpeaker',false),
                 ('watchtower_conductor','Watchtower conductor','approvedWatchtowerConductor',false),
                 ('watchtower_reader','Watchtower reader','approvedWatchtowerReader',false),
                 ('opening_prayer','Opening prayer','locallyApprovedPrayerParticipant',true),
                 ('closing_prayer','Closing prayer','locallyApprovedPrayerParticipant',true)) AS p(r,title,q,midweek)
    where kind='weekend' or (kind='midweek' and midweek)
$$;
create function cong_private.activate_primary_program_plan(scope uuid,meeting uuid,want_revision integer)
returns integer language plpgsql security definer set search_path='' as $$
declare o cong_private.duty_occurrences;
begin
  perform cong_private.program_lock(scope,true);
  o:=cong_private.duty_current_meeting(scope,meeting,want_revision);
  if exists(select 1 from cong_private.program_plans a where a.congregation_id=scope and a.occurrence_id=meeting) then return want_revision;end if;
  insert into cong_private.program_plans(congregation_id,occurrence_id,import_id) values(scope,meeting,null);
  insert into cong_private.program_slots(congregation_id,occurrence_id,slot_key,definition)
    select scope,meeting,s.slot_key,s.definition from cong_private.program_fixed_slots(o.meeting_type) s;
  update cong_private.duty_occurrences set revision=revision+1,stage='draft',reviewed_by=null where congregation_id=scope and id=meeting;
  insert into cong_private.program_events(congregation_id,occurrence_id,revision,action,actor_id)
    values(scope,meeting,want_revision+1,'activate',auth.uid());
  return want_revision+1;
end $$;
create function cong_private.program_import_slots(scope uuid,importer uuid,week_start date)
returns table(slot_key text,definition jsonb) language sql stable set search_path='' as $$
  select 'part:'||(p->>'number')||':'||(r->>'role'),
    (p-'slots')||jsonb_build_object('role',r->>'role','qualification',r->>'qualification','rule',r,
      'student',r->>'role' in ('student','assistant'))||case when p->>'kind'='chairmanTalk' then jsonb_build_object('linked_weekly_role','role:chairman') else '{}'::jsonb end
  from cong_private.program_imports i cross join lateral jsonb_array_elements(i.payload->'weeks') w
    cross join lateral jsonb_array_elements(w->'parts') p
    cross join lateral jsonb_array_elements(cong_private.program_part_rules(p->>'kind')) r
  where i.congregation_id=scope and i.id=importer and cong_private.program_day(w->'start')=week_start
$$;
create function cong_private.preview_primary_program_import(scope uuid,meeting uuid,importer uuid)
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
    into result from (select s.slot_key,s.definition from cong_private.program_slots s where s.congregation_id=scope
      and s.occurrence_id=meeting and s.slot_key like 'part:%' and s.draft_active) a
    full join cong_private.program_import_slots(scope,importer,o.week_start) b using(slot_key)
    where a.definition is distinct from b.definition;
  return result;
end $$;
-- Explicit reviewed import reconciliation. Unchanged semantic slots keep
-- assignments; changed/removed slots clear draft + advance definition and
-- assignment revision. The published snapshot is untouched until re-review.
create function cong_private.apply_primary_program_import(scope uuid,meeting uuid,want_revision integer,reviewed_previous_import uuid,importer uuid)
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
  for oldrow in select s.* from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting
    and s.slot_key like 'part:%' and s.draft_active and not exists(select 1 from cong_private.program_import_slots(scope,importer,o.week_start) c where c.slot_key=s.slot_key)
  loop
    update cong_private.program_slots s set draft_active=false,definition_revision=definition_revision+1,assignment_revision=assignment_revision+1,
      member_id=null,selection_origin=null,accepted_source_revision=null where s.congregation_id=scope and s.occurrence_id=meeting and s.slot_key=oldrow.slot_key;
    insert into cong_private.program_events(congregation_id,occurrence_id,revision,action,actor_id,slot_key,old_member_id,old_definition)
      values(scope,meeting,want_revision+1,'slot_removed',auth.uid(),oldrow.slot_key,oldrow.member_id,oldrow.definition);
  end loop;
  for candidate in select * from cong_private.program_import_slots(scope,importer,o.week_start) loop
    select s.* into oldrow from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting and s.slot_key=candidate.slot_key;
    if found then
      if oldrow.draft_active and oldrow.definition=candidate.definition then continue;end if;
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

-- Explicit slot eligibility, role-specific current primary checks, and
-- separately approved local qualification (no gender/family inference).
create function cong_private.program_role_current(scope uuid,definition jsonb,member uuid)
returns boolean language sql stable set search_path='' as $$
  select cong_private.duty_member(scope,member) and
    case definition->>'qualification'
      when 'elder' then cong_private.duty_elder(scope,member)
      when 'elderOrQualifiedMinisterialServant' then exists(select 1 from public.profiles p where p.id=member and p.privileges && array['Elder','Ministerial Servant']::text[])
      when 'approvedBibleStudyConductor' then exists(select 1 from public.profiles p where p.id=member and p.privileges && array['Elder','Ministerial Servant']::text[])
      when 'approvedChairman' then exists(select 1 from public.profiles p where p.id=member and p.privileges && array['Elder','Ministerial Servant']::text[])
      when 'approvedServiceOverseer' then cong_private.duty_elder(scope,member)
      when 'approvedStudent' then true
      when 'approvedMaleStudent' then true
      when 'approvedAssistant' then true
      when 'approvedBibleStudyReader' then true
      when 'locallyApprovedPrayerParticipant' then true
      when 'approvedPublicTalkSpeaker' then true
      when 'approvedWatchtowerConductor' then true
      when 'approvedWatchtowerReader' then true
      else false end
$$;
create function cong_private.program_slot_eligible(scope uuid,meeting uuid,key text,def_rev integer,definition jsonb,member uuid)
returns boolean language sql stable set search_path='' as $$
  select cong_private.program_role_current(scope,definition,member) and exists(
    select 1 from cong_private.program_eligibility e where e.congregation_id=scope and e.occurrence_id=meeting
      and e.slot_key=key and e.definition_revision=def_rev and e.member_id=member and e.approved)
$$;
-- A workbook "Talk by chairman" is linked to that exact selected weekly
-- chairman. Not an independent student/presenter slot or an advisory default.
create function cong_private.program_effective_member(scope uuid,meeting uuid,key text)
returns uuid language sql stable set search_path='' as $$
  select case when s.definition->>'linked_weekly_role'='role:chairman' then
    (select w.member_id from cong_private.program_slots w where w.congregation_id=scope and w.occurrence_id=meeting and w.slot_key='role:chairman' and w.draft_active)
    else s.member_id end
  from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting and s.slot_key=key and s.draft_active
$$;
create function cong_private.program_published_eligible(scope uuid,meeting uuid,key text,def_rev integer,definition jsonb,member uuid)
returns boolean language sql stable set search_path='' as $$
  select case when definition->>'linked_weekly_role'='role:chairman' then exists(
      select 1 from cong_private.program_slots w where w.congregation_id=scope and w.occurrence_id=meeting and w.slot_key='role:chairman'
        and w.published_member_id=member and cong_private.program_slot_eligible(scope,meeting,w.slot_key,w.published_definition_revision,w.published_definition,member))
      else cong_private.program_slot_eligible(scope,meeting,key,def_rev,definition,member) end
$$;
create function cong_private.set_primary_program_eligibility(scope uuid,meeting uuid,want_revision integer,key text,def_rev integer,member uuid,want_approval_revision integer,approved boolean)
returns integer language plpgsql security definer set search_path='' as $$
declare s cong_private.program_slots; oldrev integer; definition jsonb;
begin
  perform cong_private.program_lock(scope,true);
  perform cong_private.duty_current_meeting(scope,meeting,want_revision);
  select * into s from cong_private.program_slots a where a.congregation_id=scope and a.occurrence_id=meeting and a.slot_key=key;
  if not found or (not s.draft_active or s.definition_revision is distinct from def_rev) and s.published_definition_revision is distinct from def_rev
    then raise exception 'program_revision_conflict' using errcode='40001';end if;
  -- Authorize only the current draft definition; withdrawing an older still
  -- published approval is allowed, but cannot silently regrant a historical role.
  if approved and (not s.draft_active or s.definition_revision is distinct from def_rev)
    then raise exception 'program_invalid' using errcode='22023';end if;
  definition:=case when s.draft_active and s.definition_revision=def_rev then s.definition else s.published_definition end;
  if definition->>'linked_weekly_role' is not null then raise exception 'program_linked_role' using errcode='22023';end if;
  if member is null or want_approval_revision is null or want_approval_revision<0 or approved is null then raise exception 'program_invalid' using errcode='22023';end if;
  if approved then
    perform 1 from public.profiles p join auth.users u on u.id=p.id where p.id=member for share of p,u;
    if not cong_private.program_role_current(scope,definition,member) then raise exception 'program_invalid' using errcode='22023';end if;
  end if;
  select e.revision into oldrev from cong_private.program_eligibility e where e.congregation_id=scope and e.occurrence_id=meeting
    and e.slot_key=key and e.definition_revision=def_rev and e.member_id=member;
  if coalesce(oldrev,0)<>want_approval_revision or (want_approval_revision=0 and not approved) then raise exception 'program_revision_conflict' using errcode='40001';end if;
  if want_approval_revision=0 and (select count(*) from cong_private.program_eligibility e where e.congregation_id=scope and e.occurrence_id=meeting
    and e.slot_key=key and e.definition_revision=def_rev)>=1000 then raise exception 'program_limit' using errcode='54000';end if;
  insert into cong_private.program_eligibility values(scope,meeting,key,def_rev,member,approved,want_approval_revision+1,auth.uid())
    on conflict(congregation_id,occurrence_id,slot_key,definition_revision,member_id) do update set revision=excluded.revision,approved=excluded.approved,approved_by=excluded.approved_by;
  update cong_private.duty_occurrences set revision=revision+1,stage='draft',reviewed_by=null where congregation_id=scope and id=meeting;
  -- The private approval row is authoritative. Ledger stores only action and
  -- involved current member; report no personal qualification evidence.
  insert into cong_private.program_events(congregation_id,occurrence_id,revision,action,actor_id,slot_key,old_member_id,new_member_id)
    values(scope,meeting,want_revision+1,'eligibility',auth.uid(),key,case when not approved then member end,case when approved then member end);
  return want_revision+1;
end $$;
create function cong_private.set_primary_regular_conductor(scope uuid,member uuid,want_revision integer)
returns integer language plpgsql security definer set search_path='' as $$
declare prev integer;
begin
  perform cong_private.program_lock(scope,true);
  if want_revision is null or want_revision<0 then raise exception 'program_invalid' using errcode='22023';end if;
  if member is not null then
    perform 1 from public.profiles p join auth.users u on u.id=p.id where p.id=member for share of p,u;
    if not cong_private.duty_member(scope,member) then raise exception 'program_invalid' using errcode='22023';end if;
  end if;
  select s.revision into prev from cong_private.program_settings s where s.congregation_id=scope;
  if coalesce(prev,0)<>want_revision then raise exception 'program_revision_conflict' using errcode='40001';end if;
  insert into cong_private.program_settings values(scope,member,want_revision+1)
    on conflict(congregation_id) do update set regular_conductor_id=excluded.regular_conductor_id,revision=excluded.revision;
  return want_revision+1;
end $$;

-- Advisory default depends on actual chosen currently eligible source.
-- A pending visitor never suggests closing prayer; separate external visitor
-- verification/approval model not implemented and thus cannot publish.
create function cong_private.program_default(scope uuid,meeting uuid,key text)
returns table(candidate uuid,source_revision integer,source_key text) language sql stable set search_path='' as $$
  select s.member_id,s.assignment_revision,s.slot_key
  from cong_private.program_slots s join cong_private.program_slots target
    on target.congregation_id=s.congregation_id and target.occurrence_id=s.occurrence_id
  join cong_private.duty_occurrences o on o.congregation_id=s.congregation_id and o.id=s.occurrence_id
  where s.congregation_id=scope and s.occurrence_id=meeting and target.slot_key=key and target.draft_active
    and s.draft_active and not s.pending_visitor and s.member_id is not null
    and (key='role:opening_prayer' and s.slot_key='role:chairman'
      or key='role:closing_prayer' and o.meeting_type='weekend' and s.slot_key='role:public_talk_speaker')
    and cong_private.program_slot_eligible(scope,meeting,s.slot_key,s.definition_revision,s.definition,s.member_id)
    and cong_private.program_slot_eligible(scope,meeting,key,target.definition_revision,target.definition,s.member_id)
  union all
  select a.regular_conductor_id,a.revision,'regular_watchtower_conductor'
  from cong_private.program_settings a join cong_private.program_slots target on target.congregation_id=a.congregation_id
  where a.congregation_id=scope and target.occurrence_id=meeting and target.slot_key=key and target.draft_active and key='role:watchtower_conductor'
    and a.regular_conductor_id is not null and cong_private.program_slot_eligible(scope,meeting,key,target.definition_revision,target.definition,a.regular_conductor_id)
$$;
create function cong_private.assign_primary_program_slot(scope uuid,meeting uuid,want_revision integer,key text,member uuid,visitor_pending boolean,origin text,source_rev integer default null)
returns integer language plpgsql security definer set search_path='' as $$
declare s cong_private.program_slots; is_student boolean; candidate uuid; default_rev integer;
begin
  -- Precheck caller scope before even reading an arbitrary slot. Helper
  -- cannot observe or alter nonstudent slots by probing exact versions.
  perform cong_private.program_lock(scope,false);
  select * into s from cong_private.program_slots a where a.congregation_id=scope and a.occurrence_id=meeting and a.slot_key=key and a.draft_active;
  if not found or (s.definition->>'student' is distinct from 'true' and not cong_private.program_overseer(scope,auth.uid()))
    then raise exception 'program_forbidden' using errcode='42501';end if;
  perform cong_private.duty_current_meeting(scope,meeting,want_revision);
  if s.definition->>'linked_weekly_role' is not null then raise exception 'program_linked_role' using errcode='22023';end if;
  if visitor_pending is null or origin is null or origin not in ('manual_override','accepted_suggestion')
    or (origin='accepted_suggestion' and (source_rev is null or member is null or visitor_pending))
    or (origin='manual_override' and source_rev is not null)
    or (visitor_pending and (member is not null or key<>'role:public_talk_speaker'))
    then raise exception 'program_invalid' using errcode='22023';end if;
  if member is not null then
    perform 1 from public.profiles p join auth.users u on u.id=p.id where p.id=member for share of p,u;
    if not cong_private.program_slot_eligible(scope,meeting,key,s.definition_revision,s.definition,member)
      then raise exception 'program_invalid' using errcode='22023';end if;
  end if;
  if origin='accepted_suggestion' then
    select d.candidate,d.source_revision into candidate,default_rev from cong_private.program_default(scope,meeting,key) d;
    if candidate is distinct from member or default_rev is distinct from source_rev then raise exception 'program_default_changed' using errcode='40001';end if;
  end if;
  if member is null and not visitor_pending then origin:=null;end if;
  if s.member_id is not distinct from member and s.pending_visitor=visitor_pending and s.selection_origin is not distinct from origin
    and s.accepted_source_revision is not distinct from source_rev then return want_revision;end if;
  update cong_private.program_slots a set member_id=member,pending_visitor=visitor_pending,selection_origin=origin,accepted_source_revision=source_rev,
    assignment_revision=assignment_revision+1 where a.congregation_id=scope and a.occurrence_id=meeting and a.slot_key=key;
  update cong_private.duty_occurrences set revision=revision+1,stage='draft',reviewed_by=null where congregation_id=scope and id=meeting;
  insert into cong_private.program_events(congregation_id,occurrence_id,revision,action,actor_id,slot_key,old_member_id,new_member_id,
    old_origin,new_origin,old_source_revision,new_source_revision,old_pending_visitor,new_pending_visitor)
    values(scope,meeting,want_revision+1,'assign',auth.uid(),key,s.member_id,member,s.selection_origin,origin,s.accepted_source_revision,source_rev,s.pending_visitor,visitor_pending);
  return want_revision+1;
end $$;
create function cong_private.review_primary_program_pair(scope uuid,meeting uuid,want_revision integer,part integer,student_revision integer,assistant_revision integer)
returns integer language plpgsql security definer set search_path='' as $$
declare student cong_private.program_slots; helper cong_private.program_slots; authrev integer;
begin
  perform cong_private.program_lock(scope,true);
  perform cong_private.duty_current_meeting(scope,meeting,want_revision);
  select * into student from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting and s.slot_key='part:'||part||':student' and s.draft_active;
  select * into helper from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting and s.slot_key='part:'||part||':assistant' and s.draft_active;
  if student.assignment_revision is distinct from student_revision or helper.assignment_revision is distinct from assistant_revision
    or student.member_id is null or helper.member_id is null or student.member_id=helper.member_id
    or helper.definition#>>'{rule,pairingWithStudent}' is null then raise exception 'program_pair_review_required' using errcode='22023';end if;
  perform 1 from public.profiles p join auth.users u on u.id=p.id where p.id in (student.member_id,helper.member_id) order by p.id for share of p,u;
  if not cong_private.program_slot_eligible(scope,meeting,student.slot_key,student.definition_revision,student.definition,student.member_id)
    or not cong_private.program_slot_eligible(scope,meeting,helper.slot_key,helper.definition_revision,helper.definition,helper.member_id)
    then raise exception 'program_pair_review_required' using errcode='22023';end if;
  select a.revision into authrev from cong_private.program_authorities a where a.congregation_id=scope and a.member_id=auth.uid() and a.capability='overseer' and a.active;
  insert into cong_private.program_pair_reviews values(scope,meeting,part,student_revision,assistant_revision,auth.uid(),authrev,statement_timestamp())
    on conflict(congregation_id,occurrence_id,part_number) do update set student_assignment_revision=excluded.student_assignment_revision,
      assistant_assignment_revision=excluded.assistant_assignment_revision,reviewed_by=excluded.reviewed_by,authority_revision=excluded.authority_revision,reviewed_at=excluded.reviewed_at;
  update cong_private.duty_occurrences set revision=revision+1,stage='draft',reviewed_by=null where congregation_id=scope and id=meeting;
  -- Only a positive attestation of the specific rule and exact selection
  -- revisions, never personal gender/family evidence.
  insert into cong_private.program_events(congregation_id,occurrence_id,revision,action,actor_id,slot_key,old_member_id,new_member_id)
    values(scope,meeting,want_revision+1,'pair_review',auth.uid(),helper.slot_key,student.member_id,helper.member_id);
  return want_revision+1;
end $$;

create function cong_private.program_slot_warning(scope uuid,meeting uuid,key text)
returns text language sql stable set search_path='' as $$
  select case
    when not s.draft_active then null
    when s.definition->>'linked_weekly_role'='role:chairman' then
      case when exists(select 1 from cong_private.program_slots w where w.congregation_id=scope and w.occurrence_id=meeting and w.slot_key='role:chairman'
        and w.draft_active and w.member_id is not null and cong_private.program_slot_eligible(scope,meeting,w.slot_key,w.definition_revision,w.definition,w.member_id))
        then null else 'linked_chairman_review_required' end
    when s.pending_visitor then 'visitor_verification_required'
    when s.member_id is null then 'unassigned'
    when not cong_private.program_slot_eligible(scope,meeting,key,s.definition_revision,s.definition,s.member_id) then 'eligibility_changed'
    when s.selection_origin='accepted_suggestion' and not exists(select 1 from cong_private.program_default(scope,meeting,key) a
      where a.candidate=s.member_id and a.source_revision=s.accepted_source_revision) then 'default_changed_review_required'
    when s.definition#>>'{rule,pairingWithStudent}' is not null and not exists(
      select 1 from cong_private.program_pair_reviews r join cong_private.program_slots student
      on student.congregation_id=r.congregation_id and student.occurrence_id=r.occurrence_id and student.slot_key='part:'||r.part_number||':student'
      where r.congregation_id=scope and r.occurrence_id=meeting and r.part_number=(s.definition->>'number')::integer
        and student.draft_active and student.member_id is distinct from s.member_id and student.member_id is not null
        and r.student_assignment_revision=student.assignment_revision and r.assistant_assignment_revision=s.assignment_revision
        and cong_private.program_slot_eligible(scope,meeting,student.slot_key,student.definition_revision,student.definition,student.member_id)
        and cong_private.program_overseer(scope,r.reviewed_by) and exists(select 1 from cong_private.program_authorities a
          where a.congregation_id=scope and a.member_id=r.reviewed_by and a.capability='overseer' and a.revision=r.authority_revision and a.active)) then 'pair_review_required'
    when s.slot_key like 'part:%' and exists(select 1 from cong_private.program_slots x where x.congregation_id=scope and x.occurrence_id=meeting
      and x.draft_active and x.slot_key<>key and x.definition->>'number'=s.definition->>'number' and x.member_id=s.member_id)
      then 'same_part_conflict'
    -- Operational duties conservatively occupy the entire meeting; a person
    -- cannot serve them while delivering a program part. No override.
    when exists(select 1 from cong_private.duty_slots x join cong_private.duty_occurrences q on q.congregation_id=x.congregation_id and q.id=x.occurrence_id
      where x.congregation_id=scope and not q.cancelled
        and ((x.draft_active and x.assignee_id=s.member_id and q.meeting_at<o.end_at and q.end_at>o.meeting_at)
        or (x.occurrence_id<>meeting and x.published_assignee_id=s.member_id and q.published_meeting_at<o.end_at and q.published_end_at>o.meeting_at)))
      then 'cross_track_overlap'
    when exists(select 1 from cong_private.program_slots x join cong_private.duty_occurrences q
      on q.congregation_id=x.congregation_id and q.id=x.occurrence_id
      where x.congregation_id=scope and x.occurrence_id<>meeting and not q.cancelled
        and ((x.draft_active and x.member_id=s.member_id and q.meeting_at<o.end_at and q.end_at>o.meeting_at)
        or (x.published_member_id=s.member_id and q.published_meeting_at<o.end_at and q.published_end_at>o.meeting_at)))
      then 'cross_meeting_overlap'
    else null end
  from cong_private.program_slots s join cong_private.duty_occurrences o on o.congregation_id=s.congregation_id and o.id=s.occurrence_id
  where s.congregation_id=scope and s.occurrence_id=meeting and s.slot_key=key
$$;

-- Old pure-duty review/publish RPC must never publish only half a combined
-- plan. Protect both scope types against overlap with another program.
create function cong_private.duty_program_overlap(scope uuid,meeting uuid)
returns boolean language sql stable set search_path='' as $$
  select exists(select 1 from cong_private.duty_slots d join cong_private.duty_occurrences o on o.congregation_id=d.congregation_id and o.id=d.occurrence_id
    join cong_private.program_slots s on s.congregation_id=d.congregation_id
    join cong_private.duty_occurrences q on q.congregation_id=s.congregation_id and q.id=s.occurrence_id
    where d.congregation_id=scope and d.occurrence_id=meeting and d.draft_active and not q.cancelled
      and ((s.draft_active and s.member_id=d.assignee_id and q.meeting_at<o.end_at and q.end_at>o.meeting_at)
      or (s.occurrence_id<>meeting and s.published_member_id=d.assignee_id and q.published_meeting_at<o.end_at and q.published_end_at>o.meeting_at)))
$$;
create or replace function cong_private.transition_primary_duty_meeting(scope uuid,meeting uuid,want_revision integer,want_stage text)
returns integer language plpgsql security definer set search_path='' as $$
declare o cong_private.duty_occurrences;
begin
  perform cong_private.duty_lock(scope,false);
  o:=cong_private.duty_current_meeting(scope,meeting,want_revision);
  if exists(select 1 from cong_private.program_plans p where p.congregation_id=scope and p.occurrence_id=meeting)
    then raise exception 'combined_program_review_required' using errcode='22023';end if;
  if cong_private.duty_program_overlap(scope,meeting)
    then raise exception 'duty_assignment_review_required' using errcode='22023';end if;
  if want_stage is null or want_stage not in ('review','published')
    or (want_stage='review' and o.stage<>'draft') or (want_stage='published' and o.stage<>'review')
    then raise exception 'duty_invalid_transition' using errcode='22023'; end if;
  -- Lock all referenced assignees and recheck membership/eligibility in current snapshots.
  perform 1 from public.profiles p join auth.users u on u.id=p.id
    where exists(select 1 from cong_private.duty_slots s where s.congregation_id=scope and s.occurrence_id=meeting and s.assignee_id=p.id)
    order by p.id for share of p,u;
  if (o.published_revision is null and not exists(select 1 from cong_private.duty_slots s where s.congregation_id=scope and s.occurrence_id=meeting and s.draft_active))
    or exists(select 1 from cong_private.duty_slots s where s.congregation_id=scope and s.occurrence_id=meeting
      and cong_private.duty_slot_warning(scope,meeting,s.template_id,s.slot_number) is not null)
    then raise exception 'duty_assignment_review_required' using errcode='22023'; end if;
  if want_stage='review' then
    update cong_private.duty_occurrences set revision=revision+1,stage='review',reviewed_by=auth.uid() where congregation_id=scope and id=meeting;
  else
    insert into cong_private.duty_events(congregation_id,occurrence_id,revision,action,actor_id,template_id,slot_number,old_assignee_id,new_assignee_id,old_label,new_label)
      select scope,meeting,want_revision+1,'published_assignment',auth.uid(),s.template_id,s.slot_number,s.published_assignee_id,
        case when s.draft_active then s.assignee_id end,s.published_label,case when s.draft_active then s.label end
      from cong_private.duty_slots s where s.congregation_id=scope and s.occurrence_id=meeting
        and (s.published_assignee_id is distinct from case when s.draft_active then s.assignee_id end
          or s.published_label is distinct from case when s.draft_active then s.label end);
    update cong_private.duty_slots set published_assignee_id=case when draft_active then assignee_id end,
      published_label=case when draft_active then label end where congregation_id=scope and occurrence_id=meeting;
    update cong_private.duty_occurrences set revision=revision+1,stage='published',published_revision=revision+1,
      published_by=auth.uid(),published_at=statement_timestamp(),published_meeting_at=meeting_at,published_end_at=end_at
      where congregation_id=scope and id=meeting;
  end if;
  insert into cong_private.duty_events(congregation_id,occurrence_id,revision,action,actor_id,old_meeting_at,new_meeting_at)
    values(scope,meeting,want_revision+1,case when want_stage='review' then 'review' else 'publish' end,
      auth.uid(),o.published_meeting_at,o.meeting_at);
  return want_revision+1;
end $$;

-- Combined publication: one review+publish CAS, only explicitly appointed
-- current Elder Overseer; locks both sets of assignees, checks all facts twice.
-- There is no bypass for unreviewed visitor, imported exception, or conflicts.
create function cong_private.transition_primary_combined_meeting(scope uuid,meeting uuid,want_revision integer,want_stage text)
returns integer language plpgsql security definer set search_path='' as $$
declare o cong_private.duty_occurrences; importer uuid; review_rev integer; actor_rev integer;
begin
  perform cong_private.program_lock(scope,true);
  o:=cong_private.duty_current_meeting(scope,meeting,want_revision);
  select p.import_id,p.review_authority_revision into importer,review_rev from cong_private.program_plans p where p.congregation_id=scope and p.occurrence_id=meeting;
  if not found or (o.meeting_type='midweek' and (importer is null or o.exception_kind='circuit_overseer'))
    then raise exception 'program_import_review_required' using errcode='22023';end if;
  if want_stage is null or want_stage not in ('review','published') or (want_stage='review' and o.stage not in ('draft','review'))
    or (want_stage='published' and (o.stage<>'review' or not cong_private.program_overseer(scope,o.reviewed_by) or not exists(select 1 from cong_private.program_authorities a where a.congregation_id=scope and a.member_id=o.reviewed_by and a.capability='overseer' and a.active and a.revision=review_rev)))
    then raise exception 'program_invalid_transition' using errcode='22023';end if;
  perform 1 from public.profiles p join auth.users u on u.id=p.id where
    exists(select 1 from cong_private.duty_slots d where d.congregation_id=scope and d.occurrence_id=meeting and d.draft_active and d.assignee_id=p.id)
    or exists(select 1 from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting and s.draft_active and s.member_id=p.id)
    or p.id=o.reviewed_by or exists(select 1 from cong_private.program_pair_reviews r where r.congregation_id=scope and r.occurrence_id=meeting and r.reviewed_by=p.id)
    order by p.id for share of p,u;
  -- Recheck validity of review actor/grantor after their role and auth records
  -- are locked. Current overseer must still hold explicit checked authority.
  if not cong_private.program_can_manage(scope,true) or (want_stage='published' and not cong_private.program_overseer(scope,o.reviewed_by))
    then raise exception 'program_forbidden' using errcode='42501';end if;
  if exists(select 1 from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting
    and s.draft_active and cong_private.program_slot_warning(scope,meeting,s.slot_key) is not null)
    or exists(select 1 from cong_private.duty_slots d where d.congregation_id=scope and d.occurrence_id=meeting
      and cong_private.duty_slot_warning(scope,meeting,d.template_id,d.slot_number) is not null)
    or cong_private.duty_program_overlap(scope,meeting)
    then raise exception 'combined_assignment_review_required' using errcode='22023';end if;
  if want_stage='review' then
    select a.revision into actor_rev from cong_private.program_authorities a where a.congregation_id=scope and a.member_id=auth.uid() and a.capability='overseer' and a.active;
    update cong_private.program_plans set review_authority_revision=actor_rev where congregation_id=scope and occurrence_id=meeting;
    update cong_private.duty_occurrences set revision=revision+1,stage='review',reviewed_by=auth.uid() where congregation_id=scope and id=meeting;
  else
    insert into cong_private.duty_events(congregation_id,occurrence_id,revision,action,actor_id,template_id,slot_number,old_assignee_id,new_assignee_id,old_label,new_label)
      select scope,meeting,want_revision+1,'published_assignment',auth.uid(),s.template_id,s.slot_number,s.published_assignee_id,
        case when s.draft_active then s.assignee_id end,s.published_label,case when s.draft_active then s.label end
      from cong_private.duty_slots s where s.congregation_id=scope and s.occurrence_id=meeting
        and (s.published_assignee_id is distinct from case when s.draft_active then s.assignee_id end
          or s.published_label is distinct from case when s.draft_active then s.label end);
    insert into cong_private.program_events(congregation_id,occurrence_id,revision,action,actor_id,slot_key,old_member_id,new_member_id,old_definition,new_definition)
      select scope,meeting,want_revision+1,'published_assignment',auth.uid(),s.slot_key,s.published_member_id,
        cong_private.program_effective_member(scope,meeting,s.slot_key),s.published_definition,case when s.draft_active then s.definition end
      from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting
        and (s.published_member_id is distinct from cong_private.program_effective_member(scope,meeting,s.slot_key)
          or s.published_definition is distinct from case when s.draft_active then s.definition end);
    update cong_private.duty_slots set published_assignee_id=case when draft_active then assignee_id end,
      published_label=case when draft_active then label end where congregation_id=scope and occurrence_id=meeting;
    update cong_private.program_slots set published_member_id=cong_private.program_effective_member(scope,meeting,slot_key),
      published_definition=case when draft_active then definition end,
      published_definition_revision=case when draft_active then definition_revision end where congregation_id=scope and occurrence_id=meeting;
    update cong_private.duty_occurrences set revision=revision+1,stage='published',published_revision=revision+1,
      published_by=auth.uid(),published_at=statement_timestamp(),published_meeting_at=meeting_at,published_end_at=end_at where congregation_id=scope and id=meeting;
  end if;
  insert into cong_private.program_events(congregation_id,occurrence_id,revision,action,actor_id)
    values(scope,meeting,want_revision+1,case when want_stage='review' then 'review' else 'publish' end,auth.uid());
  insert into cong_private.duty_events(congregation_id,occurrence_id,revision,action,actor_id,old_meeting_at,new_meeting_at)
    values(scope,meeting,want_revision+1,case when want_stage='review' then 'review' else 'publish' end,auth.uid(),o.published_meeting_at,o.meeting_at);
  return want_revision+1;
end $$;

-- Scoped projections: helper sees only student slots/approvals, Overseer all
-- program; operational-only coordinator cannot read any program participants.
create function cong_private.list_primary_planner_authority_history(scope uuid,after_id bigint)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare rows jsonb;
begin
  if not cong_private.duty_token_valid(true) or not cong_private.duty_elder(scope,auth.uid())
    then raise exception 'program_forbidden' using errcode='42501';end if;
  if after_id is null or after_id<0 then raise exception 'program_invalid' using errcode='22023';end if;
  select coalesce(jsonb_agg((to_jsonb(e)-'congregation_id'-'actor_id'-'member_id'-'old_member_id'-'new_member_id')
    ||jsonb_build_object('actor_id',case when cong_private.duty_member(scope,e.actor_id) then e.actor_id end,
      'member_id',case when cong_private.duty_member(scope,e.member_id) then e.member_id end,
      'old_member_id',case when cong_private.duty_member(scope,e.old_member_id) then e.old_member_id end,
      'new_member_id',case when cong_private.duty_member(scope,e.new_member_id) then e.new_member_id end) order by e.id),'[]'::jsonb)
    into rows from (select a.* from cong_private.planner_authority_events a where a.congregation_id=scope and a.id>after_id
      and (a.source not in ('program_settings','program_eligibility') or cong_private.program_overseer(scope,auth.uid())) order by a.id limit 100) e;
  return rows;
end $$;
create function cong_private.list_primary_program_authorities(scope uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
  if not cong_private.duty_token_valid(true) or not cong_private.duty_elder(scope,auth.uid())
    then raise exception 'program_forbidden' using errcode='42501';end if;
  if (select count(*) from public.profiles p where p.congregation_id=scope and cong_private.duty_member(scope,p.id))>1000
    then raise exception 'program_limit' using errcode='54000';end if;
  select coalesce(jsonb_agg(jsonb_build_object('member_id',p.id,'label',cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250),
    'overseer_candidate',p.privileges @> array['Elder']::text[],
    'helper_candidate',p.privileges && array['Elder','Ministerial Servant']::text[],
    'authorities',coalesce((select jsonb_agg(jsonb_build_object('capability',a.capability,'revision',a.revision,
      'active',case when a.capability='overseer' then cong_private.program_overseer(scope,p.id) else cong_private.program_student_helper(scope,p.id) end))
      from cong_private.program_authorities a where a.congregation_id=scope and a.member_id=p.id),'[]'::jsonb))
    order by p.first_name,p.last_name,p.id),'[]'::jsonb) into result from public.profiles p
    where p.congregation_id=scope and cong_private.duty_member(scope,p.id) and cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250) is not null;
  return result;
end $$;
create function cong_private.list_primary_program_eligible(scope uuid,meeting uuid,key text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare s cong_private.program_slots; result jsonb;
begin
  if not coalesce(cong_private.program_can_manage(scope,false),false) then raise exception 'program_forbidden' using errcode='42501';end if;
  select * into s from cong_private.program_slots a where a.congregation_id=scope and a.occurrence_id=meeting and a.slot_key=key and a.draft_active;
  if not found or (s.definition->>'student' is distinct from 'true' and not cong_private.program_overseer(scope,auth.uid()))
    then raise exception 'program_forbidden' using errcode='42501';end if;
  select coalesce(jsonb_agg(jsonb_build_object('member_id',p.id,'label',cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250),'approval_revision',e.revision) order by p.first_name,p.last_name,p.id),'[]'::jsonb)
    into result from public.profiles p join cong_private.program_eligibility e on e.member_id=p.id
    where e.congregation_id=scope and e.occurrence_id=meeting and e.slot_key=key and e.definition_revision=s.definition_revision and e.approved
      and cong_private.program_role_current(scope,s.definition,p.id) and cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250) is not null;
  return result;
end $$;
create function cong_private.list_primary_program_approval_candidates(scope uuid,meeting uuid,key text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare s cong_private.program_slots; rows jsonb;
begin
  if not coalesce(cong_private.program_can_manage(scope,true),false) then raise exception 'program_forbidden' using errcode='42501';end if;
  select * into s from cong_private.program_slots a where a.congregation_id=scope and a.occurrence_id=meeting and a.slot_key=key and a.draft_active;
  if not found then raise exception 'program_forbidden' using errcode='42501';end if;
  if s.definition->>'linked_weekly_role' is not null then raise exception 'program_linked_role' using errcode='22023';end if;
  if (select count(*) from public.profiles p where p.congregation_id=scope and cong_private.duty_member(scope,p.id))>1000
    then raise exception 'program_limit' using errcode='54000';end if;
  select coalesce(jsonb_agg(jsonb_build_object('member_id',p.id,'label',cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250),
    'approval_revision',coalesce(e.revision,0),'approved',coalesce(e.approved,false)) order by p.first_name,p.last_name,p.id),'[]'::jsonb)
    into rows from public.profiles p left join cong_private.program_eligibility e on e.member_id=p.id
      and e.congregation_id=scope and e.occurrence_id=meeting and e.slot_key=key and e.definition_revision=s.definition_revision
    where p.congregation_id=scope and cong_private.program_role_current(scope,s.definition,p.id)
      and cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250) is not null;
  return rows;
end $$;
-- Shared week discovery without granting a helper the operational roster.
create function cong_private.list_primary_program_week(scope uuid,week date)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare overseer boolean; result jsonb;
begin
  if not coalesce(cong_private.program_can_manage(scope,false),false) then raise exception 'program_forbidden' using errcode='42501';end if;
  if week is null or extract(isodow from week)<>1 then raise exception 'program_invalid' using errcode='22023';end if;
  overseer:=cong_private.program_overseer(scope,auth.uid());
  select jsonb_build_object('account_id',auth.uid(),'congregation_id',scope,'can_manage_nonstudent',overseer,
    'regular_conductor',case when overseer then (select jsonb_build_object('member_id',case when cong_private.duty_member(scope,s.regular_conductor_id) then s.regular_conductor_id end,'revision',s.revision)
      from cong_private.program_settings s where s.congregation_id=scope) end,
    'meetings',coalesce(jsonb_agg(jsonb_build_object('meeting_id',o.id,'meeting_type',o.meeting_type,'week_start',o.week_start,'meeting_at',o.meeting_at,
      'revision',o.revision,'stage',o.stage,'program_active',p.occurrence_id is not null,'import_id',case when overseer then p.import_id end,
      'published_revision',o.published_revision) order by o.meeting_at),'[]'::jsonb))
    into result from cong_private.duty_occurrences o left join cong_private.program_plans p on p.congregation_id=o.congregation_id and p.occurrence_id=o.id
    where o.congregation_id=scope and o.week_start=week and (overseer or p.occurrence_id is not null);
  return result;
end $$;
create function cong_private.list_primary_program_imports(scope uuid,issue_year integer,issue_month integer)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb; start_date date;
begin
  if not coalesce(cong_private.program_can_manage(scope,true),false) then raise exception 'program_forbidden' using errcode='42501';end if;
  if issue_year is null or issue_year not between 1900 and 2199 or issue_month is null or issue_month not between 1 and 12
    then raise exception 'program_invalid' using errcode='22023';end if;
  start_date:=make_date(issue_year,issue_month,1);
  select coalesce(jsonb_agg(jsonb_build_object('id',i.id,'issue_start',i.issue_start,'source_fingerprint',i.source_fingerprint,
    'metadata_digest',i.metadata_digest,'registered_at',i.registered_at,'weeks',i.payload->'issue'->'expectedWeekStarts')
    order by i.registered_at desc,i.id),'[]'::jsonb) into result from cong_private.program_imports i where i.congregation_id=scope and i.issue_start=start_date;
  return result;
end $$;
create function cong_private.list_primary_program_plan(scope uuid,meeting uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare overseer boolean; result jsonb;
begin
  if not coalesce(cong_private.program_can_manage(scope,false),false) then raise exception 'program_forbidden' using errcode='42501';end if;
  overseer:=cong_private.program_overseer(scope,auth.uid());
  select jsonb_build_object('account_id',auth.uid(),'congregation_id',scope,'meeting_id',meeting,'revision',o.revision,'meeting_type',o.meeting_type,
    'meeting_at',o.meeting_at,'stage',o.stage,'published_revision',o.published_revision,'can_manage_nonstudent',overseer,
    'import_id',case when overseer then p.import_id end,
    'slots',coalesce((select jsonb_agg(jsonb_build_object('slot_key',s.slot_key,'definition',s.definition,'definition_revision',s.definition_revision,
      'draft_active',s.draft_active,'assignment_revision',s.assignment_revision,'member_id',case when cong_private.duty_member(scope,cong_private.program_effective_member(scope,meeting,s.slot_key)) then cong_private.program_effective_member(scope,meeting,s.slot_key) end,
      'pending_visitor',s.pending_visitor,'selection_origin',s.selection_origin,'accepted_source_revision',s.accepted_source_revision,
      'published_member_id',case when (overseer or s.published_definition->>'student'='true') and cong_private.duty_member(scope,s.published_member_id) then s.published_member_id end,
      'published_definition',case when overseer or s.published_definition->>'student'='true' then s.published_definition end,
      'published_definition_revision',case when overseer or s.published_definition->>'student'='true' then s.published_definition_revision end,
      'published_approval_revision',case when overseer then (select e.revision from cong_private.program_eligibility e where e.congregation_id=scope
        and e.occurrence_id=meeting and e.slot_key=s.slot_key and e.definition_revision=s.published_definition_revision and e.member_id=s.published_member_id) end,
      'published_warning',case when s.published_member_id is not null and (overseer or s.published_definition->>'student'='true')
        and not cong_private.program_published_eligible(scope,meeting,s.slot_key,s.published_definition_revision,s.published_definition,s.published_member_id) then 'eligibility_changed' end,
      'warning',cong_private.program_slot_warning(scope,meeting,s.slot_key),
      'suggestion',case when overseer then (select to_jsonb(d) from cong_private.program_default(scope,meeting,s.slot_key) d) end)
      order by coalesce((s.definition->>'number')::integer,0),s.slot_key) from cong_private.program_slots s
      where s.congregation_id=scope and s.occurrence_id=meeting and (s.draft_active or s.published_member_id is not null)
       and (overseer or s.definition->>'student'='true')),'[]'::jsonb))
    into result from cong_private.duty_occurrences o join cong_private.program_plans p on p.congregation_id=o.congregation_id and p.occurrence_id=o.id
      where o.congregation_id=scope and o.id=meeting;
  if not found then raise exception 'program_forbidden' using errcode='42501';end if;
  return result;
end $$;
create function cong_private.list_primary_program_history(scope uuid,meeting uuid,after_revision integer)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
  if not coalesce(cong_private.program_can_manage(scope,true),false) then raise exception 'program_forbidden' using errcode='42501';end if;
  if after_revision is null or after_revision<0 then raise exception 'program_invalid' using errcode='22023';end if;
  if not exists(select 1 from cong_private.program_plans p where p.congregation_id=scope and p.occurrence_id=meeting)
    then raise exception 'program_revision_conflict' using errcode='40001';end if;
  select coalesce(jsonb_agg((to_jsonb(e)-'id'-'congregation_id'-'occurrence_id'-'actor_id'-'old_member_id'-'new_member_id')
      || jsonb_build_object('actor_id',case when cong_private.duty_member(scope,e.actor_id) then e.actor_id end,
      'old_member_id',case when cong_private.duty_member(scope,e.old_member_id) then e.old_member_id end,
      'new_member_id',case when cong_private.duty_member(scope,e.new_member_id) then e.new_member_id end)
      order by e.revision,e.action,e.slot_key),'[]'::jsonb) into result from cong_private.program_events e where e.congregation_id=scope and e.occurrence_id=meeting
     and e.revision in (select distinct r.revision from cong_private.program_events r where r.congregation_id=scope and r.occurrence_id=meeting and r.revision>after_revision order by r.revision limit 5);
  return result;
end $$;
create function cong_private.list_my_primary_program_assignments(scope uuid,first_week date,last_week date)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
  if not coalesce(cong_private.duty_token_valid(false),false) or not cong_private.duty_member(scope,auth.uid())
    then raise exception 'program_forbidden' using errcode='42501';end if;
  if first_week is null or last_week is null or extract(isodow from first_week)<>1 or extract(isodow from last_week)<>1
    or last_week<first_week or last_week-first_week>112 then raise exception 'program_invalid' using errcode='22023';end if;
  -- Own published assignments only. No partner, qualification/approval, draft,
  -- other role assignees or roster. Previously published metadata survives
  -- a draft reimport, using its own approval definition revision.
  select jsonb_build_object('account_id',auth.uid(),'congregation_id',scope,'assignments',
    coalesce(jsonb_agg(jsonb_build_object('occurrence_id',o.id,'meeting_type',o.meeting_type,'week_start',o.week_start,
      'meeting_at',o.published_meeting_at,'timezone',o.time_zone,'role',s.published_definition->>'role',
      'title',s.published_definition->>'title','part_number',s.published_definition->'number',
      'duration_minutes',s.published_definition->'durationMinutes','references',s.published_definition->'references')
      order by o.published_meeting_at,s.slot_key),'[]'::jsonb)) into result
    from cong_private.program_slots s join cong_private.duty_occurrences o on o.congregation_id=s.congregation_id and o.id=s.occurrence_id
    where s.congregation_id=scope and s.published_member_id=auth.uid() and o.published_at is not null and not o.cancelled and o.week_start between first_week and last_week
      and cong_private.program_published_eligible(scope,o.id,s.slot_key,s.published_definition_revision,s.published_definition,auth.uid());
  return result;
end $$;

-- Explicit reviewed public wrappers. Private functions retain identical scoped checks.
create function public.set_primary_program_authority(scope uuid,member uuid,cap text,want_revision integer,enabled boolean)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.set_primary_program_authority(scope,member,cap,want_revision,enabled)
$$;
create function public.register_primary_program_import(scope uuid,parser text,doc jsonb)
returns uuid language sql security invoker set search_path='' as $$
 select cong_private.register_primary_program_import(scope,parser,doc)
$$;
create function public.activate_primary_program_plan(scope uuid,meeting uuid,want_revision integer)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.activate_primary_program_plan(scope,meeting,want_revision)
$$;
create function public.preview_primary_program_import(scope uuid,meeting uuid,importer uuid)
returns jsonb language sql security invoker set search_path='' as $$
 select cong_private.preview_primary_program_import(scope,meeting,importer)
$$;
create function public.apply_primary_program_import(scope uuid,meeting uuid,want_revision integer,reviewed_previous_import uuid,importer uuid)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.apply_primary_program_import(scope,meeting,want_revision,reviewed_previous_import,importer)
$$;
create function public.set_primary_program_eligibility(scope uuid,meeting uuid,want_revision integer,key text,def_rev integer,member uuid,want_approval_revision integer,approved boolean)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.set_primary_program_eligibility(scope,meeting,want_revision,key,def_rev,member,want_approval_revision,approved)
$$;
create function public.set_primary_regular_conductor(scope uuid,member uuid,want_revision integer)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.set_primary_regular_conductor(scope,member,want_revision)
$$;
create function public.assign_primary_program_slot(scope uuid,meeting uuid,want_revision integer,key text,member uuid,visitor_pending boolean,origin text,source_rev integer default null)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.assign_primary_program_slot(scope,meeting,want_revision,key,member,visitor_pending,origin,source_rev)
$$;
create function public.review_primary_program_pair(scope uuid,meeting uuid,want_revision integer,part integer,student_revision integer,assistant_revision integer)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.review_primary_program_pair(scope,meeting,want_revision,part,student_revision,assistant_revision)
$$;
create function public.transition_primary_combined_meeting(scope uuid,meeting uuid,want_revision integer,want_stage text)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.transition_primary_combined_meeting(scope,meeting,want_revision,want_stage)
$$;
create function public.list_primary_planner_authority_history(scope uuid,after_id bigint)
returns jsonb language sql security invoker set search_path='' as $$ select cong_private.list_primary_planner_authority_history(scope,after_id) $$;
create function public.list_primary_program_authorities(scope uuid)
returns jsonb language sql security invoker set search_path='' as $$
 select cong_private.list_primary_program_authorities(scope)
$$;
create function public.list_primary_program_eligible(scope uuid,meeting uuid,key text)
returns jsonb language sql security invoker set search_path='' as $$
 select cong_private.list_primary_program_eligible(scope,meeting,key)
$$;
create function public.list_primary_program_approval_candidates(scope uuid,meeting uuid,key text)
returns jsonb language sql security invoker set search_path='' as $$
 select cong_private.list_primary_program_approval_candidates(scope,meeting,key)
$$;
create function public.list_primary_program_week(scope uuid,week date)
returns jsonb language sql security invoker set search_path='' as $$ select cong_private.list_primary_program_week(scope,week) $$;
create function public.list_primary_program_imports(scope uuid,issue_year integer,issue_month integer)
returns jsonb language sql security invoker set search_path='' as $$ select cong_private.list_primary_program_imports(scope,issue_year,issue_month) $$;
create function public.list_primary_program_plan(scope uuid,meeting uuid)
returns jsonb language sql security invoker set search_path='' as $$
 select cong_private.list_primary_program_plan(scope,meeting)
$$;
create function public.list_primary_program_history(scope uuid,meeting uuid,after_revision integer)
returns jsonb language sql security invoker set search_path='' as $$
 select cong_private.list_primary_program_history(scope,meeting,after_revision)
$$;
create function public.list_my_primary_program_assignments(scope uuid,first_week date,last_week date)
returns jsonb language sql security invoker set search_path='' as $$
 select cong_private.list_my_primary_program_assignments(scope,first_week,last_week)
$$;

revoke execute on function
  cong_private.log_planner_authority(),
  cong_private.program_overseer(uuid,uuid),
  cong_private.program_student_helper(uuid,uuid),
  cong_private.program_can_manage(uuid,boolean),
  cong_private.program_lock(uuid,boolean),
  cong_private.program_profile_changed(),
  cong_private.program_day(jsonb),
  cong_private.program_rule_slot(text,text,integer,text),
  cong_private.program_part_rules(text),
  cong_private.program_validate_import(jsonb),
  cong_private.program_fixed_slots(text),
  cong_private.program_import_slots(uuid,uuid,date),
  cong_private.program_role_current(uuid,jsonb,uuid),
  cong_private.program_slot_eligible(uuid,uuid,text,integer,jsonb,uuid),
  cong_private.program_default(uuid,uuid,text),
  cong_private.program_effective_member(uuid,uuid,text),
  cong_private.program_published_eligible(uuid,uuid,text,integer,jsonb,uuid),
  cong_private.program_slot_warning(uuid,uuid,text),
  cong_private.duty_program_overlap(uuid,uuid),
  cong_private.program_fixed_slots(text),
  cong_private.program_import_slots(uuid,uuid,date),
  cong_private.program_default(uuid,uuid,text),
  cong_private.set_primary_program_authority(uuid,uuid,text,integer,boolean),
  public.set_primary_program_authority(uuid,uuid,text,integer,boolean),
  cong_private.register_primary_program_import(uuid,text,jsonb),
  public.register_primary_program_import(uuid,text,jsonb),
  cong_private.activate_primary_program_plan(uuid,uuid,integer),
  public.activate_primary_program_plan(uuid,uuid,integer),
  cong_private.preview_primary_program_import(uuid,uuid,uuid),
  public.preview_primary_program_import(uuid,uuid,uuid),
  cong_private.apply_primary_program_import(uuid,uuid,integer,uuid,uuid),
  public.apply_primary_program_import(uuid,uuid,integer,uuid,uuid),
  cong_private.set_primary_program_eligibility(uuid,uuid,integer,text,integer,uuid,integer,boolean),
  public.set_primary_program_eligibility(uuid,uuid,integer,text,integer,uuid,integer,boolean),
  cong_private.set_primary_regular_conductor(uuid,uuid,integer),
  public.set_primary_regular_conductor(uuid,uuid,integer),
  cong_private.assign_primary_program_slot(uuid,uuid,integer,text,uuid,boolean,text,integer),
  public.assign_primary_program_slot(uuid,uuid,integer,text,uuid,boolean,text,integer),
  cong_private.review_primary_program_pair(uuid,uuid,integer,integer,integer,integer),
  public.review_primary_program_pair(uuid,uuid,integer,integer,integer,integer),
  cong_private.transition_primary_combined_meeting(uuid,uuid,integer,text),
  public.transition_primary_combined_meeting(uuid,uuid,integer,text),
  cong_private.list_primary_planner_authority_history(uuid,bigint),
  public.list_primary_planner_authority_history(uuid,bigint),
  cong_private.list_primary_program_authorities(uuid),
  public.list_primary_program_authorities(uuid),
  cong_private.list_primary_program_eligible(uuid,uuid,text),
  public.list_primary_program_eligible(uuid,uuid,text),
  cong_private.list_primary_program_approval_candidates(uuid,uuid,text),
  public.list_primary_program_approval_candidates(uuid,uuid,text),
  cong_private.list_primary_program_week(uuid,date),
  public.list_primary_program_week(uuid,date),
  cong_private.list_primary_program_imports(uuid,integer,integer),
  public.list_primary_program_imports(uuid,integer,integer),
  cong_private.list_primary_program_plan(uuid,uuid),
  public.list_primary_program_plan(uuid,uuid),
  cong_private.list_primary_program_history(uuid,uuid,integer),
  public.list_primary_program_history(uuid,uuid,integer),
  cong_private.list_my_primary_program_assignments(uuid,date,date),
  public.list_my_primary_program_assignments(uuid,date,date)
from public,anon,authenticated;
grant execute on function
  cong_private.set_primary_program_authority(uuid,uuid,text,integer,boolean),
  public.set_primary_program_authority(uuid,uuid,text,integer,boolean),
  cong_private.register_primary_program_import(uuid,text,jsonb),
  public.register_primary_program_import(uuid,text,jsonb),
  cong_private.activate_primary_program_plan(uuid,uuid,integer),
  public.activate_primary_program_plan(uuid,uuid,integer),
  cong_private.preview_primary_program_import(uuid,uuid,uuid),
  public.preview_primary_program_import(uuid,uuid,uuid),
  cong_private.apply_primary_program_import(uuid,uuid,integer,uuid,uuid),
  public.apply_primary_program_import(uuid,uuid,integer,uuid,uuid),
  cong_private.set_primary_program_eligibility(uuid,uuid,integer,text,integer,uuid,integer,boolean),
  public.set_primary_program_eligibility(uuid,uuid,integer,text,integer,uuid,integer,boolean),
  cong_private.set_primary_regular_conductor(uuid,uuid,integer),
  public.set_primary_regular_conductor(uuid,uuid,integer),
  cong_private.assign_primary_program_slot(uuid,uuid,integer,text,uuid,boolean,text,integer),
  public.assign_primary_program_slot(uuid,uuid,integer,text,uuid,boolean,text,integer),
  cong_private.review_primary_program_pair(uuid,uuid,integer,integer,integer,integer),
  public.review_primary_program_pair(uuid,uuid,integer,integer,integer,integer),
  cong_private.transition_primary_combined_meeting(uuid,uuid,integer,text),
  public.transition_primary_combined_meeting(uuid,uuid,integer,text),
  cong_private.list_primary_planner_authority_history(uuid,bigint),
  public.list_primary_planner_authority_history(uuid,bigint),
  cong_private.list_primary_program_authorities(uuid),
  public.list_primary_program_authorities(uuid),
  cong_private.list_primary_program_eligible(uuid,uuid,text),
  public.list_primary_program_eligible(uuid,uuid,text),
  cong_private.list_primary_program_approval_candidates(uuid,uuid,text),
  public.list_primary_program_approval_candidates(uuid,uuid,text),
  cong_private.list_primary_program_week(uuid,date),
  public.list_primary_program_week(uuid,date),
  cong_private.list_primary_program_imports(uuid,integer,integer),
  public.list_primary_program_imports(uuid,integer,integer),
  cong_private.list_primary_program_plan(uuid,uuid),
  public.list_primary_program_plan(uuid,uuid),
  cong_private.list_primary_program_history(uuid,uuid,integer),
  public.list_primary_program_history(uuid,uuid,integer),
  cong_private.list_my_primary_program_assignments(uuid,date,date),
  public.list_my_primary_program_assignments(uuid,date,date)
to authenticated;
