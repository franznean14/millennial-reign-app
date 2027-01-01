-- Temporary, explicit, default-OFF owner test permission. Never changes
-- congregation appointments or broader permissions. Trusted SQL only.
create table cong_private.planner_owner_pilot (
  congregation_id uuid primary key references public.congregations(id),
  owner_id uuid not null references auth.users(id) on delete cascade,
  enabled boolean not null default false,
  revision integer not null check(revision>0),
  expires_at timestamptz not null,
  changed_at timestamptz not null default statement_timestamp()
);
alter table cong_private.planner_owner_pilot enable row level security;
revoke all on cong_private.planner_owner_pilot from public,anon,authenticated;
-- A revoke/renew cannot reuse a past pilot review revision, even if a
-- trusted operator forgets to bump it. Scope and owner are immutable.
create function cong_private.bump_planner_owner_pilot_revision()
returns trigger language plpgsql set search_path='' as $$
begin
  if new.congregation_id is distinct from old.congregation_id or new.owner_id is distinct from old.owner_id
    then raise exception 'pilot_identity_immutable' using errcode='22023';end if;
  new.revision:=old.revision+1;
  new.changed_at:=statement_timestamp();
  return new;
end $$;
revoke all on function cong_private.bump_planner_owner_pilot_revision() from public,anon,authenticated;
create trigger trg_planner_owner_pilot_revision before update on cong_private.planner_owner_pilot
for each row execute function cong_private.bump_planner_owner_pilot_revision();

-- A pilot is a distinct, revocable authority, not an appointed overseer.
-- A negative revision identifies a pilot review without masquerading as a
-- positive appointment revision. Dormant, revoked or expired grants never count.
create function cong_private.program_pilot_revision(scope uuid, member uuid)
returns integer language sql stable set search_path='' as $$
  select -g.revision from cong_private.planner_owner_pilot g
  join cong_private.creation_owner o on o.user_id=g.owner_id
  join public.admin_users a on a.user_id=g.owner_id
  where g.congregation_id=scope and g.owner_id=member and g.enabled
    and g.expires_at>statement_timestamp() and cong_private.duty_elder(scope,member)
$$;
create function cong_private.program_actor_overseer(scope uuid)
returns boolean language sql stable set search_path='' as $$
 select cong_private.program_overseer(scope,auth.uid()) or
        cong_private.program_pilot_revision(scope,auth.uid()) is not null
$$;
create function cong_private.program_review_revision(scope uuid, member uuid)
returns integer language sql stable set search_path='' as $$
 select coalesce((select a.revision from cong_private.program_authorities a
   where a.congregation_id=scope and a.member_id=member and a.capability='overseer'
     and a.active and cong_private.program_overseer(scope,member)),
   cong_private.program_pilot_revision(scope,member))
$$;
create function cong_private.program_review_authority_valid(scope uuid, member uuid, rev integer)
returns boolean language sql stable set search_path='' as $$
 select coalesce(cong_private.program_review_revision(scope,member)=rev,false)
$$;
revoke all on function cong_private.program_pilot_revision(uuid,uuid),cong_private.program_actor_overseer(uuid),
 cong_private.program_review_revision(uuid,uuid),cong_private.program_review_authority_valid(uuid,uuid,integer)
 from public,anon,authenticated;


create or replace function cong_private.program_can_manage(scope uuid,nonstudent boolean)
returns boolean language sql stable set search_path='' as $$
  select cong_private.duty_token_valid(true)
    and (cong_private.program_actor_overseer(scope)
      or (not nonstudent and cong_private.program_student_helper(scope,auth.uid())))
$$;

create or replace function cong_private.program_lock(scope uuid,nonstudent boolean)
returns void language plpgsql set search_path='' as $$
begin
  if not coalesce(cong_private.program_can_manage(scope,nonstudent),false)
    then raise exception 'program_forbidden' using errcode='42501';end if;
  perform 1 from public.congregations c where c.id=scope for update;
  if not found then raise exception 'program_forbidden' using errcode='42501';end if;
  perform 1 from cong_private.planner_rollout r where r.congregation_id=scope and r.enabled for share;
  if not found then raise exception 'program_forbidden' using errcode='42501';end if;
  -- Serialize pilot revocation and owner authorization changes with admitted writes.
  perform 1 from cong_private.planner_owner_pilot g
    where g.congregation_id=scope for share;
  perform 1 from cong_private.creation_owner o join cong_private.planner_owner_pilot g on g.owner_id=o.user_id
    where g.congregation_id=scope for share of o;
  perform 1 from public.admin_users a join cong_private.planner_owner_pilot g on g.owner_id=a.user_id
    where g.congregation_id=scope for share of a;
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

create or replace function cong_private.assign_primary_program_slot(scope uuid,meeting uuid,want_revision integer,key text,member uuid,visitor_pending boolean,origin text,source_rev integer default null)
returns integer language plpgsql security definer set search_path='' as $$
declare s cong_private.program_slots; is_student boolean; candidate uuid; default_rev integer;
begin
  -- Precheck caller scope before even reading an arbitrary slot. Helper
  -- cannot observe or alter nonstudent slots by probing exact versions.
  perform cong_private.program_lock(scope,false);
  select * into s from cong_private.program_slots a where a.congregation_id=scope and a.occurrence_id=meeting and a.slot_key=key and a.draft_active;
  if not found or (s.definition->>'student' is distinct from 'true' and not cong_private.program_actor_overseer(scope))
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

create or replace function cong_private.list_primary_planner_authority_history(scope uuid,after_id bigint)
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
      and (a.source not in ('program_settings','program_eligibility') or cong_private.program_actor_overseer(scope)) order by a.id limit 100) e;
  return rows;
end $$;

create or replace function cong_private.list_primary_program_eligible(scope uuid,meeting uuid,key text)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare s cong_private.program_slots; result jsonb;
begin
  if not coalesce(cong_private.program_can_manage(scope,false),false) then raise exception 'program_forbidden' using errcode='42501';end if;
  select * into s from cong_private.program_slots a where a.congregation_id=scope and a.occurrence_id=meeting and a.slot_key=key and a.draft_active;
  if not found or (s.definition->>'student' is distinct from 'true' and not cong_private.program_actor_overseer(scope))
    then raise exception 'program_forbidden' using errcode='42501';end if;
  select coalesce(jsonb_agg(jsonb_build_object('member_id',p.id,'label',cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250),'approval_revision',e.revision) order by p.first_name,p.last_name,p.id),'[]'::jsonb)
    into result from public.profiles p join cong_private.program_eligibility e on e.member_id=p.id
    where e.congregation_id=scope and e.occurrence_id=meeting and e.slot_key=key and e.definition_revision=s.definition_revision and e.approved
      and cong_private.program_role_current(scope,s.definition,p.id) and cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250) is not null;
  return result;
end $$;

create or replace function cong_private.list_primary_program_week(scope uuid,week date)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare overseer boolean; result jsonb;
begin
  if not coalesce(cong_private.program_can_manage(scope,false),false) then raise exception 'program_forbidden' using errcode='42501';end if;
  if week is null or extract(isodow from week)<>1 then raise exception 'program_invalid' using errcode='22023';end if;
  overseer:=cong_private.program_actor_overseer(scope);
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

create or replace function cong_private.list_primary_program_plan(scope uuid,meeting uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare overseer boolean; result jsonb;
begin
  if not coalesce(cong_private.program_can_manage(scope,false),false) then raise exception 'program_forbidden' using errcode='42501';end if;
  overseer:=cong_private.program_actor_overseer(scope);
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

create or replace function cong_private.review_primary_program_pair(scope uuid,meeting uuid,want_revision integer,part integer,student_revision integer,assistant_revision integer)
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
  authrev:=cong_private.program_review_revision(scope,auth.uid());
  if authrev is null then raise exception 'program_forbidden' using errcode='42501';end if;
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

create or replace function cong_private.program_slot_warning(scope uuid,meeting uuid,key text)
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
        and cong_private.program_review_authority_valid(scope,r.reviewed_by,r.authority_revision)) then 'pair_review_required'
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

create or replace function cong_private.transition_primary_combined_meeting(scope uuid,meeting uuid,want_revision integer,want_stage text)
returns integer language plpgsql security definer set search_path='' as $$
declare o cong_private.duty_occurrences; importer uuid; review_rev integer; actor_rev integer;
begin
  perform cong_private.program_lock(scope,true);
  o:=cong_private.duty_current_meeting(scope,meeting,want_revision);
  select p.import_id,p.review_authority_revision into importer,review_rev from cong_private.program_plans p where p.congregation_id=scope and p.occurrence_id=meeting;
  if not found or (o.meeting_type='midweek' and (importer is null or o.exception_kind='circuit_overseer'))
    then raise exception 'program_import_review_required' using errcode='22023';end if;
  if want_stage is null or want_stage not in ('review','published') or (want_stage='review' and o.stage not in ('draft','review'))
    or (want_stage='published' and (o.stage<>'review' or not cong_private.program_review_authority_valid(scope,o.reviewed_by,review_rev)))
    then raise exception 'program_invalid_transition' using errcode='22023';end if;
  perform 1 from public.profiles p join auth.users u on u.id=p.id where
    exists(select 1 from cong_private.duty_slots d where d.congregation_id=scope and d.occurrence_id=meeting and d.draft_active and d.assignee_id=p.id)
    or exists(select 1 from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting and s.draft_active and s.member_id=p.id)
    or p.id=o.reviewed_by or exists(select 1 from cong_private.program_pair_reviews r where r.congregation_id=scope and r.occurrence_id=meeting and r.reviewed_by=p.id)
    order by p.id for share of p,u;
  -- Recheck validity of review actor/grantor after their role and auth records
  -- are locked. Current overseer must still hold explicit checked authority.
  if not cong_private.program_can_manage(scope,true) or (want_stage='published' and not cong_private.program_review_authority_valid(scope,o.reviewed_by,review_rev))
    then raise exception 'program_forbidden' using errcode='42501';end if;
  if exists(select 1 from cong_private.program_slots s where s.congregation_id=scope and s.occurrence_id=meeting
    and s.draft_active and cong_private.program_slot_warning(scope,meeting,s.slot_key) is not null)
    or exists(select 1 from cong_private.duty_slots d where d.congregation_id=scope and d.occurrence_id=meeting
      and cong_private.duty_slot_warning(scope,meeting,d.template_id,d.slot_number) is not null)
    or cong_private.duty_program_overlap(scope,meeting)
    then raise exception 'combined_assignment_review_required' using errcode='22023';end if;
  if want_stage='review' then
    actor_rev:=cong_private.program_review_revision(scope,auth.uid());
    if actor_rev is null then raise exception 'program_forbidden' using errcode='42501';end if;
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
