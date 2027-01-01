-- Local proposal: weekly operational duties; no live migration or role grants.
-- No secondary scope, gender/qualification inference, automated assignee selection,
-- public roster or workbook content. Every client operation is a scoped RPC.
-- Release-controlled, per-primary-congregation rollout. Missing row means
-- disabled; no client can create, read or toggle it. Disabling preserves all
-- published/draft data and authority history; it only closes scoped RPC access.
create table cong_private.planner_rollout (
  congregation_id uuid primary key references public.congregations(id),
  enabled boolean not null default false,
  changed_at timestamptz not null default statement_timestamp()
);
alter table cong_private.planner_rollout enable row level security;
revoke all on cong_private.planner_rollout from public,anon,authenticated;
create function cong_private.planner_enabled(scope uuid)
returns boolean language sql stable set search_path='' as $$
  select exists(select 1 from cong_private.planner_rollout r where r.congregation_id=scope and r.enabled)
$$;
revoke all on function cong_private.planner_enabled(uuid) from public,anon,authenticated;

create table cong_private.duty_settings (
  congregation_id uuid primary key references public.congregations(id),
  time_zone text not null
);
create table cong_private.duty_coordinators (
  congregation_id uuid not null references public.congregations(id),
  member_id uuid not null,
  granted_by uuid not null,
  revision integer not null check(revision>0),
  active boolean not null,
  primary key(congregation_id,member_id)
);
create table cong_private.duty_templates (
  congregation_id uuid not null references public.congregations(id),
  id uuid not null, revision integer not null check(revision>0),
  effective_week date not null check(extract(isodow from effective_week)=1),
  label text not null check(length(label) between 1 and 80),
  recurrence text not null check(recurrence in ('midweek','weekend','both')),
  slot_count smallint not null check(slot_count between 1 and 8),
  active boolean not null,
  changed_by uuid not null,
  primary key(congregation_id,id,revision)
);
create index duty_template_current_idx on cong_private.duty_templates(congregation_id,id,effective_week desc,revision desc);
create table cong_private.duty_eligibility (
  congregation_id uuid not null references public.congregations(id),
  template_id uuid not null,
  member_id uuid not null,
  approved boolean not null,
  revision integer not null check(revision>0),
  approved_by uuid not null,
  primary key(congregation_id,template_id,member_id)
);
create table cong_private.duty_occurrences (
  congregation_id uuid not null references public.congregations(id),
  id uuid not null default gen_random_uuid(),
  week_start date not null check(extract(isodow from week_start)=1),
  meeting_type text not null check(meeting_type in ('midweek','weekend')),
  meeting_at timestamptz not null, end_at timestamptz not null check(end_at>meeting_at),
  time_zone text not null,
  exception_kind text not null default 'regular' check(exception_kind in ('regular','manual','circuit_overseer','memorial','assembly','convention')),
  cancelled boolean not null default false,
  revision integer not null default 1 check(revision>0),
  stage text not null default 'draft' check(stage in ('draft','review','published','cancelled')),
  reviewed_by uuid, published_by uuid,
  published_revision integer,
  published_at timestamptz,
  published_meeting_at timestamptz, published_end_at timestamptz,
  primary key(congregation_id,id),
  unique(congregation_id,week_start,meeting_type),
  check((published_revision is null)=(published_at is null))
);
create table cong_private.duty_slots (
  congregation_id uuid not null,
  occurrence_id uuid not null,
  template_id uuid not null, template_revision integer not null,
  slot_number smallint not null check(slot_number between 1 and 8),
  label text not null,
  draft_active boolean not null default true,
  assignee_id uuid, published_assignee_id uuid, published_label text,
  primary key(congregation_id,occurrence_id,template_id,slot_number),
  foreign key(congregation_id,occurrence_id) references cong_private.duty_occurrences(congregation_id,id),
  foreign key(congregation_id,template_id,template_revision) references cong_private.duty_templates(congregation_id,id,revision)
);
-- Append-only internal ledger, no client mutation/access. Actor/old/new are
-- retained privately; RPC projects current-scope IDs and masks departed members.
create table cong_private.duty_events (
  id uuid primary key default gen_random_uuid(),
  congregation_id uuid not null, occurrence_id uuid not null,
  revision integer not null check(revision>0),
  action text not null check(action in ('generate','assign','review','publish','exception','cancel','published_assignment','slot_added','slot_removed','slot_reconfigured')),
  actor_id uuid not null,
  changed_at timestamptz not null default statement_timestamp(),
  template_id uuid, slot_number smallint, old_assignee_id uuid, new_assignee_id uuid,
  old_meeting_at timestamptz,new_meeting_at timestamptz,
  old_label text,new_label text,old_exception_kind text,new_exception_kind text,
  foreign key(congregation_id,occurrence_id) references cong_private.duty_occurrences(congregation_id,id)
);
create index duty_events_occurrence_idx on cong_private.duty_events(congregation_id,occurrence_id,revision);
alter table cong_private.duty_events enable row level security;
revoke all on cong_private.duty_events from public,anon,authenticated;
create index duty_slots_assigned_idx on cong_private.duty_slots(congregation_id,assignee_id);
create index duty_slots_published_idx on cong_private.duty_slots(congregation_id,published_assignee_id);
alter table cong_private.duty_settings enable row level security;
alter table cong_private.duty_coordinators enable row level security;
alter table cong_private.duty_templates enable row level security;
alter table cong_private.duty_eligibility enable row level security;
alter table cong_private.duty_occurrences enable row level security;
alter table cong_private.duty_slots enable row level security;
revoke all on cong_private.duty_settings,cong_private.duty_coordinators,cong_private.duty_templates,cong_private.duty_eligibility,cong_private.duty_occurrences,cong_private.duty_slots from public,anon,authenticated;

-- Server session expiry and current membership; never derive privileges from JWT claims.
create function cong_private.duty_token_valid(elevated boolean)
returns boolean language plpgsql stable set search_path='' as $$
declare issued timestamptz; expires timestamptz; j jsonb := auth.jwt(); checked_at timestamptz:=clock_timestamp();
begin
  if not coalesce(cong_private.setup_actor_verified(),false) or j->>'role' is distinct from 'authenticated'
      or j->>'session_id' is null
      or not exists(select 1 from auth.sessions s where s.id=(j->>'session_id')::uuid and s.user_id=auth.uid())
    then return false; end if;
  if jsonb_typeof(j->'iat') is distinct from 'number' or jsonb_typeof(j->'exp') is distinct from 'number' then return false; end if;
  issued:=to_timestamp((j->>'iat')::double precision); expires:=to_timestamp((j->>'exp')::double precision);
  if issued>checked_at+interval '30 seconds' or expires<=checked_at or expires<=issued then return false; end if;
  -- For this proposed pilot all coordinator/elder data and writes require enrolled MFA
  -- with recent AAL2 JWT (token freshness, not proof of human step-up; see rollout gate).
  if elevated and (j->>'aal' is distinct from 'aal2' or issued < checked_at-interval '15 minutes'
      or not exists(select 1 from auth.mfa_factors f where f.user_id=auth.uid() and f.status='verified')) then return false; end if;
  return true;
exception when others then return false;
end $$;
create function cong_private.duty_member(scope uuid, member uuid)
returns boolean language sql stable set search_path='' as $$
  select cong_private.planner_enabled(scope) and exists(select 1 from public.profiles p join auth.users u on u.id=p.id
    where p.id=member and p.congregation_id=scope and p.is_congregation_guest is false
      and u.email_confirmed_at is not null and u.is_anonymous is not true)
$$;
create function cong_private.duty_elder(scope uuid, member uuid)
returns boolean language sql stable set search_path='' as $$
  select cong_private.duty_member(scope,member)
    and exists(select 1 from public.profiles p where p.id=member and p.privileges @> array['Elder']::text[])
$$;
create function cong_private.duty_manager(scope uuid)
returns boolean language sql stable set search_path='' as $$
  select cong_private.duty_token_valid(true) and cong_private.duty_member(scope,auth.uid())
    and (cong_private.duty_elder(scope,auth.uid()) or exists(
      select 1 from cong_private.duty_coordinators g where g.congregation_id=scope and g.member_id=auth.uid() and g.active
        and cong_private.duty_elder(scope,g.granted_by)))
$$;
create function cong_private.duty_eligible(scope uuid, template uuid, member uuid)
returns boolean language sql stable set search_path='' as $$
  select cong_private.duty_member(scope,member) and exists(select 1 from cong_private.duty_eligibility e
    where e.congregation_id=scope and e.template_id=template and e.member_id=member and e.approved)
$$;
-- One serialization point per congregation; recheck current authority after locking.
-- All write paths take congregation then profile locks (target/grantor as needed).
create function cong_private.duty_lock(scope uuid, elder_only boolean)
returns void language plpgsql set search_path='' as $$
begin
  if not coalesce(cong_private.duty_manager(scope),false) or (elder_only and not cong_private.duty_elder(scope,auth.uid())) then
    raise exception 'duty_forbidden' using errcode='42501';
  end if;
  perform 1 from public.congregations c where c.id=scope for update;
  if not found then raise exception 'duty_forbidden' using errcode='42501'; end if;
  -- Trusted release disable must serialize with an admitted mutation.
  perform 1 from cong_private.planner_rollout r where r.congregation_id=scope and r.enabled for share;
  if not found then raise exception 'duty_forbidden' using errcode='42501';end if;
  perform 1 from public.profiles p where p.id=auth.uid() for share;
  perform 1 from auth.users u where u.id=auth.uid() for share;
  perform 1 from auth.mfa_factors f where f.user_id=auth.uid() and f.status='verified' for share;
  -- Prevent a concurrent session revocation between the final permission check and write.
  perform 1 from auth.sessions s where s.id=(auth.jwt()->>'session_id')::uuid and s.user_id=auth.uid() for share;
  if not found then raise exception 'duty_forbidden' using errcode='42501';end if;
  perform 1 from public.profiles p join cong_private.duty_coordinators g on g.granted_by=p.id
    where g.congregation_id=scope and g.member_id=auth.uid() and g.active for share of p;
  perform 1 from auth.users u join cong_private.duty_coordinators g on g.granted_by=u.id
    where g.congregation_id=scope and g.member_id=auth.uid() and g.active for share of u;
  if not coalesce(cong_private.duty_manager(scope),false) or (elder_only and not cong_private.duty_elder(scope,auth.uid())) then
    raise exception 'duty_forbidden' using errcode='42501';
  end if;
end $$;

-- Membership/guest transition revokes local approvals and delegation permanently;
-- losing the granting Elder disarms delegation. No implicit regrant on return.
create function cong_private.duty_profiles_changed()
returns trigger language plpgsql security definer set search_path='' as $$
declare left_scope boolean; lost_elder boolean;
begin
  if tg_op='DELETE' then left_scope:=true; lost_elder:=true;
  else
    left_scope:=new.congregation_id is distinct from old.congregation_id
      or new.is_congregation_guest is true;
    lost_elder:=not coalesce(new.privileges @> array['Elder']::text[],false);
  end if;
  if left_scope then
    update cong_private.duty_eligibility e set approved=false,revision=revision+1
      where e.member_id=old.id and e.approved;
  end if;
  if left_scope or lost_elder then
    update cong_private.duty_coordinators d set active=false,revision=revision+1
      where d.active and ((left_scope and d.member_id=old.id) or d.granted_by=old.id);
  end if;
  return null;
end $$;
create trigger trg_duty_profiles_changed after update of congregation_id,is_congregation_guest,privileges or delete
  on public.profiles for each row execute function cong_private.duty_profiles_changed();

create function cong_private.configure_primary_duty_timezone(scope uuid, zone text)
returns text language plpgsql security definer set search_path='' as $$
declare current_zone text;
begin
  perform cong_private.duty_lock(scope,true);
  if zone is null or length(zone)>80 or not exists(select 1 from pg_timezone_names z where z.name=zone)
    then raise exception 'duty_invalid' using errcode='22023'; end if;
  select s.time_zone into current_zone from cong_private.duty_settings s where s.congregation_id=scope;
  if found and current_zone is distinct from zone then raise exception 'duty_timezone_already_configured' using errcode='40001'; end if;
  insert into cong_private.duty_settings values(scope,zone) on conflict do nothing;
  return zone;
end $$;
create function cong_private.set_primary_duty_coordinator(scope uuid,member uuid,want_revision integer,enabled boolean)
returns integer language plpgsql security definer set search_path='' as $$
declare oldrow cong_private.duty_coordinators; next_revision integer;
begin
  perform cong_private.duty_lock(scope,true);
  if member is null or enabled is null or want_revision is null or want_revision<0 or member=auth.uid()
    then raise exception 'duty_invalid' using errcode='22023'; end if;
  if enabled then
    perform 1 from public.profiles p join auth.users u on u.id=p.id where p.id=member for share of p,u;
    if not cong_private.duty_member(scope,member) then raise exception 'duty_invalid' using errcode='22023'; end if;
  end if;
  select * into oldrow from cong_private.duty_coordinators d where d.congregation_id=scope and d.member_id=member;
  if coalesce(oldrow.revision,0)<>want_revision or (want_revision=0 and not enabled) then raise exception 'duty_revision_conflict' using errcode='40001'; end if;
  if want_revision=0 and (select count(*) from cong_private.duty_coordinators d where d.congregation_id=scope)>=1000
    then raise exception 'duty_limit' using errcode='54000'; end if;
  next_revision:=want_revision+1;
  insert into cong_private.duty_coordinators values(scope,member,auth.uid(),next_revision,enabled)
    on conflict(congregation_id,member_id) do update set revision=excluded.revision,active=excluded.active,granted_by=excluded.granted_by;
  return next_revision;
end $$;
create function cong_private.save_primary_duty_template(scope uuid,template uuid,want_revision integer,week date,duty_label text,recurs text,slots integer,enabled boolean)
returns integer language plpgsql security definer set search_path='' as $$
declare prev cong_private.duty_templates; zone text; now_week date;
begin
  perform cong_private.duty_lock(scope,true);
  select s.time_zone into zone from cong_private.duty_settings s where s.congregation_id=scope;
  if zone is null then raise exception 'duty_timezone_required' using errcode='22023'; end if;
  now_week:=date_trunc('week',clock_timestamp() at time zone zone)::date;
  duty_label:=cong_private.safe_territory_label(duty_label,80);
  if template is null or want_revision is null or want_revision<0 or week is null or extract(isodow from week)<>1
    or week<now_week or week>now_week+112 or duty_label is null or recurs is null or recurs not in ('midweek','weekend','both')
    or slots is null or slots not between 1 and 8 or enabled is null then raise exception 'duty_invalid' using errcode='22023'; end if;
  select * into prev from cong_private.duty_templates t where t.congregation_id=scope and t.id=template order by t.revision desc limit 1;
  if coalesce(prev.revision,0)<>want_revision then raise exception 'duty_revision_conflict' using errcode='40001'; end if;
  if prev.revision is not null and week<prev.effective_week then raise exception 'duty_invalid' using errcode='22023'; end if;
  if want_revision=0 and (select count(distinct t.id) from cong_private.duty_templates t where t.congregation_id=scope)>=32 then
    raise exception 'duty_limit' using errcode='54000'; end if;
  insert into cong_private.duty_templates values(scope,template,want_revision+1,week,duty_label,recurs,slots,enabled,auth.uid());
  return want_revision+1;
end $$;
create function cong_private.set_primary_duty_eligibility(scope uuid,template uuid,member uuid,want_revision integer,approved boolean)
returns integer language plpgsql security definer set search_path='' as $$
declare previous integer;
begin
  perform cong_private.duty_lock(scope,true);
  if member is null or want_revision is null or want_revision<0 or approved is null
    or not exists(select 1 from cong_private.duty_templates t where t.congregation_id=scope and t.id=template)
    then raise exception 'duty_invalid' using errcode='22023'; end if;
  if approved then
    perform 1 from public.profiles p join auth.users u on u.id=p.id where p.id=member for share of p,u;
    if not cong_private.duty_member(scope,member) then raise exception 'duty_invalid' using errcode='22023'; end if;
  end if;
  select e.revision into previous from cong_private.duty_eligibility e where e.congregation_id=scope and e.template_id=template and e.member_id=member;
  if coalesce(previous,0)<>want_revision or (want_revision=0 and not approved) then raise exception 'duty_revision_conflict' using errcode='40001'; end if;
  if want_revision=0 and (select count(*) from cong_private.duty_eligibility e where e.congregation_id=scope and e.template_id=template)>=1000
    then raise exception 'duty_limit' using errcode='54000'; end if;
  insert into cong_private.duty_eligibility values(scope,template,member,approved,want_revision+1,auth.uid())
    on conflict(congregation_id,template_id,member_id) do update set approved=excluded.approved,revision=excluded.revision,approved_by=excluded.approved_by;
  return want_revision+1;
end $$;

create function cong_private.duty_desired_slots(scope uuid,week date,kind text)
returns table(template_id uuid,template_revision integer,slot_number smallint,label text)
language sql stable set search_path='' as $$
  select t.id,t.revision,n::smallint,t.label
    from (select distinct on (v.id) v.* from cong_private.duty_templates v where v.congregation_id=scope and v.effective_week<=week
      order by v.id,v.effective_week desc,v.revision desc) t
    cross join lateral generate_series(1,t.slot_count) n where t.active and t.recurrence in (kind,'both')
$$;
-- Idempotent per meeting, with independent midweek and weekend instances even
-- when their shared template says both. Existing occurrence stays unchanged.
create function cong_private.generate_primary_duty_meeting(scope uuid,week date,kind text)
returns uuid language plpgsql security definer set search_path='' as $$
declare c public.congregations; zone text; wall timestamp; starts timestamptz; meeting_id uuid; now_week date;
begin
  perform cong_private.duty_lock(scope,false);
  if week is null or extract(isodow from week)<>1 or kind is null or kind not in ('midweek','weekend') then raise exception 'duty_invalid' using errcode='22023'; end if;
  select o.id into meeting_id from cong_private.duty_occurrences o where o.congregation_id=scope and o.week_start=week and o.meeting_type=kind;
  if found then return meeting_id; end if;
  select s.time_zone into zone from cong_private.duty_settings s where s.congregation_id=scope;
  if zone is null then raise exception 'duty_timezone_required' using errcode='22023'; end if;
  now_week:=date_trunc('week',clock_timestamp() at time zone zone)::date;
  select * into c from public.congregations where id=scope;
  wall:=week + case when kind='midweek' then (c.midweek_day+6)%7 else (c.weekend_day+6)%7 end
          + case when kind='midweek' then c.midweek_start else c.weekend_start end;
  starts:=wall at time zone zone;
  if week<now_week or week>now_week+112 or starts<=clock_timestamp() or c.meeting_duration_minutes not between 1 and 240
    or starts at time zone zone is distinct from wall then raise exception 'duty_invalid' using errcode='22023'; end if;
  insert into cong_private.duty_occurrences(congregation_id,week_start,meeting_type,meeting_at,end_at,time_zone)
    values(scope,week,kind,starts,starts+make_interval(mins=>c.meeting_duration_minutes),zone) returning id into meeting_id;
  insert into cong_private.duty_slots(congregation_id,occurrence_id,template_id,template_revision,slot_number,label)
    select scope,meeting_id,t.template_id,t.template_revision,t.slot_number,t.label
    from cong_private.duty_desired_slots(scope,week,kind) t;
  insert into cong_private.duty_events(congregation_id,occurrence_id,revision,action,actor_id,new_meeting_at)
    values(scope,meeting_id,1,'generate',auth.uid(),starts);
  return meeting_id;
end $$;
create function cong_private.duty_current_meeting(scope uuid,meeting uuid,want_revision integer)
returns cong_private.duty_occurrences language plpgsql set search_path='' as $$
declare o cong_private.duty_occurrences;
begin
  select * into o from cong_private.duty_occurrences a where a.congregation_id=scope and a.id=meeting;
  if o.id is null or want_revision is null or o.revision<>want_revision then raise exception 'duty_revision_conflict' using errcode='40001'; end if;
  if o.meeting_at<=clock_timestamp() or (o.published_meeting_at is not null and o.published_meeting_at<=clock_timestamp())
    or o.cancelled then raise exception 'duty_meeting_closed' using errcode='22023'; end if;
  return o;
end $$;
-- Explicit CAS reconcile for an upcoming meeting (including one with an
-- already published snapshot). Only draft slots change. Removed or changed
-- roles clear draft assignee; old published assignment/label survives until
-- the amended schedule has been reviewed and published. No-op is idempotent.
create function cong_private.reconcile_primary_duty_meeting(scope uuid,meeting uuid,want_revision integer)
returns integer language plpgsql security definer set search_path='' as $$
declare o cong_private.duty_occurrences; before_row cong_private.duty_slots; fresh record; changed boolean:=false;
begin
  perform cong_private.duty_lock(scope,false);
  o:=cong_private.duty_current_meeting(scope,meeting,want_revision);
  for before_row in select s.* from cong_private.duty_slots s where s.congregation_id=scope and s.occurrence_id=meeting
    and s.draft_active and not exists(select 1 from cong_private.duty_desired_slots(scope,o.week_start,o.meeting_type) d
      where d.template_id=s.template_id and d.slot_number=s.slot_number)
  loop
    changed:=true;
    update cong_private.duty_slots s set draft_active=false,assignee_id=null
      where s.congregation_id=scope and s.occurrence_id=meeting and s.template_id=before_row.template_id and s.slot_number=before_row.slot_number;
    insert into cong_private.duty_events(congregation_id,occurrence_id,revision,action,actor_id,template_id,slot_number,old_assignee_id,old_label)
      values(scope,meeting,want_revision+1,'slot_removed',auth.uid(),before_row.template_id,before_row.slot_number,before_row.assignee_id,before_row.label);
  end loop;
  for fresh in select * from cong_private.duty_desired_slots(scope,o.week_start,o.meeting_type) loop
    select s.* into before_row from cong_private.duty_slots s
      where s.congregation_id=scope and s.occurrence_id=meeting and s.template_id=fresh.template_id and s.slot_number=fresh.slot_number;
    if found then
      if before_row.draft_active and before_row.template_revision=fresh.template_revision then continue; end if;
      changed:=true;
      update cong_private.duty_slots s set draft_active=true,assignee_id=null,template_revision=fresh.template_revision,label=fresh.label
        where s.congregation_id=scope and s.occurrence_id=meeting and s.template_id=fresh.template_id and s.slot_number=fresh.slot_number;
      insert into cong_private.duty_events(congregation_id,occurrence_id,revision,action,actor_id,template_id,slot_number,old_assignee_id,old_label,new_label)
        values(scope,meeting,want_revision+1,case when before_row.draft_active then 'slot_reconfigured' else 'slot_added' end,
          auth.uid(),fresh.template_id,fresh.slot_number,before_row.assignee_id,before_row.label,fresh.label);
    else
      changed:=true;
      insert into cong_private.duty_slots(congregation_id,occurrence_id,template_id,template_revision,slot_number,label)
        values(scope,meeting,fresh.template_id,fresh.template_revision,fresh.slot_number,fresh.label);
      insert into cong_private.duty_events(congregation_id,occurrence_id,revision,action,actor_id,template_id,slot_number,new_label)
        values(scope,meeting,want_revision+1,'slot_added',auth.uid(),fresh.template_id,fresh.slot_number,fresh.label);
    end if;
  end loop;
  if not changed then return want_revision; end if;
  update cong_private.duty_occurrences set revision=revision+1,stage='draft',reviewed_by=null where congregation_id=scope and id=meeting;
  return want_revision+1;
end $$;
create function cong_private.assign_primary_duty(scope uuid,meeting uuid,want_revision integer,template uuid,slot integer,member uuid)
returns integer language plpgsql security definer set search_path='' as $$
declare previous uuid;
begin
  perform cong_private.duty_lock(scope,false);
  perform cong_private.duty_current_meeting(scope,meeting,want_revision);
  if member is not null then
    perform 1 from public.profiles p join auth.users u on u.id=p.id where p.id=member for share of p,u;
    if not cong_private.duty_eligible(scope,template,member) then raise exception 'duty_invalid' using errcode='22023'; end if;
  end if;
  select s.assignee_id into previous from cong_private.duty_slots s where s.congregation_id=scope and s.occurrence_id=meeting and s.template_id=template and s.slot_number=slot and s.draft_active;
  if not found then raise exception 'duty_revision_conflict' using errcode='40001'; end if;
  if previous is not distinct from member then return want_revision; end if;
  update cong_private.duty_slots s set assignee_id=member where s.congregation_id=scope and s.occurrence_id=meeting and s.template_id=template and s.slot_number=slot and s.draft_active;
  if not found then raise exception 'duty_revision_conflict' using errcode='40001'; end if;
  update cong_private.duty_occurrences set revision=revision+1,stage='draft',reviewed_by=null where congregation_id=scope and id=meeting;
  insert into cong_private.duty_events(congregation_id,occurrence_id,revision,action,actor_id,template_id,slot_number,old_assignee_id,new_assignee_id)
    values(scope,meeting,want_revision+1,'assign',auth.uid(),template,slot,previous,member);
  return want_revision+1;
end $$;
-- Explicit exception only, no workbook inference. Cancellation is terminal,
-- preserves prior published snapshot but removes it from current own schedule.
-- Manual/CO may supply date/time via explicit UTC instant within the same local week.
create function cong_private.set_primary_duty_exception(scope uuid,meeting uuid,want_revision integer,reason text,new_start timestamptz,cancel_meeting boolean)
returns integer language plpgsql security definer set search_path='' as $$
declare o cong_private.duty_occurrences;
begin
  perform cong_private.duty_lock(scope,true);
  o:=cong_private.duty_current_meeting(scope,meeting,want_revision);
  if reason is null or reason not in ('manual','circuit_overseer','memorial','assembly','convention')
    or cancel_meeting is null or (not cancel_meeting and reason in ('memorial','assembly','convention'))
    or (cancel_meeting and new_start is not null)
    or (not cancel_meeting and (new_start is null or new_start<=clock_timestamp()
      or date_trunc('week',new_start at time zone o.time_zone)::date is distinct from o.week_start))
    then raise exception 'duty_invalid' using errcode='22023'; end if;
  update cong_private.duty_occurrences a set exception_kind=reason,cancelled=cancel_meeting,
    meeting_at=case when cancel_meeting then a.meeting_at else new_start end,
    end_at=case when cancel_meeting then a.end_at else new_start+(a.end_at-a.meeting_at) end,
    stage=case when cancel_meeting then 'cancelled' else 'draft' end,reviewed_by=null,revision=revision+1
    where a.congregation_id=scope and a.id=meeting;
  insert into cong_private.duty_events(congregation_id,occurrence_id,revision,action,actor_id,old_meeting_at,new_meeting_at,old_exception_kind,new_exception_kind)
    values(scope,meeting,want_revision+1,case when cancel_meeting then 'cancel' else 'exception' end,auth.uid(),o.meeting_at,new_start,o.exception_kind,reason);
  return want_revision+1;
end $$;
-- Warning checks use whole-meeting interval (operational roles can be concurrent).
-- First pilot will not allow publishing conflicting or ineligible assignments.
create function cong_private.duty_slot_warning(scope uuid,meeting uuid,template uuid,slot integer)
returns text language sql stable set search_path='' as $$
  select case
    when not s.draft_active then null
    when s.assignee_id is null then 'unassigned'
    when not cong_private.duty_eligible(scope,s.template_id,s.assignee_id) then 'eligibility_changed'
    when exists(select 1 from cong_private.duty_slots x join cong_private.duty_occurrences q
      on q.congregation_id=x.congregation_id and q.id=x.occurrence_id
      where x.congregation_id=scope and not q.cancelled and
       (((x.occurrence_id,x.template_id,x.slot_number)<>(s.occurrence_id,s.template_id,s.slot_number)
         and x.draft_active and x.assignee_id=s.assignee_id and q.meeting_at<o.end_at and q.end_at>o.meeting_at)
        or (x.occurrence_id<>s.occurrence_id and x.published_assignee_id=s.assignee_id
          and q.published_meeting_at<o.end_at and q.published_end_at>o.meeting_at))) then 'overlap'
    else null end
  from cong_private.duty_slots s join cong_private.duty_occurrences o on o.congregation_id=s.congregation_id and o.id=s.occurrence_id
  where s.congregation_id=scope and s.occurrence_id=meeting and s.template_id=template and s.slot_number=slot
$$;
create function cong_private.transition_primary_duty_meeting(scope uuid,meeting uuid,want_revision integer,want_stage text)
returns integer language plpgsql security definer set search_path='' as $$
declare o cong_private.duty_occurrences;
begin
  perform cong_private.duty_lock(scope,false);
  o:=cong_private.duty_current_meeting(scope,meeting,want_revision);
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

-- No broad roster access in the planner. A current manager obtains a bounded
-- explicit pool; only an elder may see current member labels to approve them.
create function cong_private.list_primary_duty_eligible(scope uuid,template uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare rows jsonb;
begin
  if not coalesce(cong_private.duty_manager(scope),false) then raise exception 'duty_forbidden' using errcode='42501'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('member_id',p.id,'label',cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250)) order by p.first_name,p.last_name,p.id),'[]'::jsonb)
    into rows from public.profiles p join cong_private.duty_eligibility e on e.member_id=p.id
      where e.congregation_id=scope and e.template_id=template and e.approved
        and cong_private.duty_member(scope,p.id)
        and cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250) is not null;
  return rows;
end $$;
create function cong_private.list_primary_duty_admin(scope uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
  if not coalesce(cong_private.duty_manager(scope),false) or not cong_private.duty_elder(scope,auth.uid())
    then raise exception 'duty_forbidden' using errcode='42501'; end if;
  if (select count(*) from public.profiles p where p.congregation_id=scope and cong_private.duty_member(scope,p.id))>1000
    then raise exception 'duty_limit' using errcode='54000'; end if;
  select jsonb_build_object('timezone',(select s.time_zone from cong_private.duty_settings s where s.congregation_id=scope),
    'members',coalesce((select jsonb_agg(jsonb_build_object('member_id',p.id,'label',cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250),
        'coordinator_revision',coalesce(g.revision,0),'coordinator_active',coalesce(g.active and cong_private.duty_elder(scope,g.granted_by),false)) order by p.first_name,p.last_name,p.id)
      from public.profiles p left join cong_private.duty_coordinators g on g.congregation_id=scope and g.member_id=p.id
      where cong_private.duty_member(scope,p.id) and cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250) is not null),'[]'::jsonb),
    'templates',coalesce((select jsonb_agg(to_jsonb(t)-'changed_by'-'congregation_id' order by t.label,t.id)
      from (select distinct on (v.id) v.* from cong_private.duty_templates v where v.congregation_id=scope order by v.id,v.revision desc) t),'[]'::jsonb),
    'eligibility',coalesce((select jsonb_agg(jsonb_build_object('template_id',e.template_id,'member_id',e.member_id,'revision',e.revision,'approved',e.approved))
      from cong_private.duty_eligibility e where e.congregation_id=scope and cong_private.duty_member(scope,e.member_id)),'[]'::jsonb))
    into result;
  return result;
end $$;
create function cong_private.list_primary_duty_meetings(scope uuid,week date)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare output jsonb; zone text;
begin
  if not coalesce(cong_private.duty_manager(scope),false) then raise exception 'duty_forbidden' using errcode='42501'; end if;
  if week is null or extract(isodow from week)<>1 then raise exception 'duty_invalid' using errcode='22023'; end if;
  select s.time_zone into zone from cong_private.duty_settings s where s.congregation_id=scope;
  select jsonb_build_object('account_id',auth.uid(),'congregation_id',scope,
    'timezone',zone,'can_admin',cong_private.duty_elder(scope,auth.uid()),
    'meetings',coalesce(jsonb_agg((to_jsonb(o)-'reviewed_by'-'published_by'-'congregation_id')||jsonb_build_object('slots',
      coalesce((select jsonb_agg(jsonb_build_object('template_id',s.template_id,'template_revision',s.template_revision,'slot_number',s.slot_number,'label',s.label,'draft_active',s.draft_active,'published_label',s.published_label,
        'assignee_id',case when cong_private.duty_member(scope,s.assignee_id) then s.assignee_id end,
        'published_assignee_id',case when cong_private.duty_member(scope,s.published_assignee_id) then s.published_assignee_id end,
        'warning',cong_private.duty_slot_warning(scope,o.id,s.template_id,s.slot_number),
        'published_warning',case when s.published_assignee_id is not null and not cong_private.duty_eligible(scope,s.template_id,s.published_assignee_id) then 'eligibility_changed' end)
        order by s.label,s.template_id,s.slot_number) from cong_private.duty_slots s where s.congregation_id=scope and s.occurrence_id=o.id and (s.draft_active or s.published_assignee_id is not null)),'[]'::jsonb))
      order by o.meeting_at,o.id),'[]'::jsonb))
    into output from cong_private.duty_occurrences o where o.congregation_id=scope and o.week_start=week;
  return output;
end $$;
-- Paginated immutable audit via revision watermark. All events for a revision
-- returned together (bounded by max slots + transition); no user evidence/notes.
create function cong_private.list_primary_duty_history(scope uuid,meeting uuid,after_revision integer)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
  if not coalesce(cong_private.duty_manager(scope),false) then raise exception 'duty_forbidden' using errcode='42501'; end if;
  if after_revision is null or after_revision<0 then raise exception 'duty_invalid' using errcode='22023'; end if;
  if not exists(select 1 from cong_private.duty_occurrences o where o.congregation_id=scope and o.id=meeting)
    then raise exception 'duty_revision_conflict' using errcode='40001'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('revision',e.revision,'action',e.action,'changed_at',e.changed_at,
    'actor_id',case when cong_private.duty_member(scope,e.actor_id) then e.actor_id end,
    'template_id',e.template_id,'slot_number',e.slot_number,
    'old_assignee_id',case when cong_private.duty_member(scope,e.old_assignee_id) then e.old_assignee_id end,
    'new_assignee_id',case when cong_private.duty_member(scope,e.new_assignee_id) then e.new_assignee_id end,
    'old_meeting_at',e.old_meeting_at,'new_meeting_at',e.new_meeting_at,
    'old_label',e.old_label,'new_label',e.new_label,'old_exception_kind',e.old_exception_kind,'new_exception_kind',e.new_exception_kind) order by e.revision,e.action,e.template_id,e.slot_number),'[]'::jsonb)
    into result from cong_private.duty_events e where e.congregation_id=scope and e.occurrence_id=meeting
      and e.revision in (select distinct v.revision from cong_private.duty_events v
        where v.congregation_id=scope and v.occurrence_id=meeting and v.revision>after_revision order by v.revision limit 5);
  return result;
end $$;

-- A member sees only their own currently published assignments, no co-assignee,
-- manager, approval evidence, private notes or draft state. Local calendar week
-- bounds and current member/verified session checked on every call.
create function cong_private.list_my_primary_duty_assignments(scope uuid,first_week date,last_week date)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare rows jsonb;
begin
  if not coalesce(cong_private.duty_token_valid(false),false) or not cong_private.duty_member(scope,auth.uid())
    then raise exception 'duty_forbidden' using errcode='42501'; end if;
  if first_week is null or last_week is null or extract(isodow from first_week)<>1 or extract(isodow from last_week)<>1
    or last_week<first_week or last_week-first_week>112 then raise exception 'duty_invalid' using errcode='22023'; end if;
  select coalesce(jsonb_agg(jsonb_build_object('occurrence_id',o.id,'meeting_type',o.meeting_type,'week_start',o.week_start,
    'meeting_at',o.published_meeting_at,'end_at',o.published_end_at,'timezone',o.time_zone,'role',s.published_label,'slot_number',s.slot_number)
    order by o.published_meeting_at,s.label,s.slot_number),'[]'::jsonb)
    into rows from cong_private.duty_slots s join cong_private.duty_occurrences o on o.congregation_id=s.congregation_id and o.id=s.occurrence_id
      where s.congregation_id=scope and s.published_assignee_id=auth.uid() and o.published_at is not null and not o.cancelled
        and o.week_start between first_week and last_week and cong_private.duty_eligible(scope,s.template_id,auth.uid());
  return jsonb_build_object('account_id',auth.uid(),'congregation_id',scope,'assignments',rows);
end $$;


-- Public invoker wrappers retain reviewed private scope checks and explicit ACLs.
create function public.configure_primary_duty_timezone(scope uuid, zone text)
returns text language sql security invoker set search_path='' as $$
 select cong_private.configure_primary_duty_timezone(scope,zone)
$$;
create function public.set_primary_duty_coordinator(scope uuid,member uuid,want_revision integer,enabled boolean)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.set_primary_duty_coordinator(scope,member,want_revision,enabled)
$$;
create function public.save_primary_duty_template(scope uuid,template uuid,want_revision integer,week date,duty_label text,recurs text,slots integer,enabled boolean)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.save_primary_duty_template(scope,template,want_revision,week,duty_label,recurs,slots,enabled)
$$;
create function public.set_primary_duty_eligibility(scope uuid,template uuid,member uuid,want_revision integer,approved boolean)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.set_primary_duty_eligibility(scope,template,member,want_revision,approved)
$$;
create function public.generate_primary_duty_meeting(scope uuid,week date,kind text)
returns uuid language sql security invoker set search_path='' as $$
 select cong_private.generate_primary_duty_meeting(scope,week,kind)
$$;
create function public.reconcile_primary_duty_meeting(scope uuid,meeting uuid,want_revision integer)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.reconcile_primary_duty_meeting(scope,meeting,want_revision)
$$;
create function public.assign_primary_duty(scope uuid,meeting uuid,want_revision integer,template uuid,slot integer,member uuid)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.assign_primary_duty(scope,meeting,want_revision,template,slot,member)
$$;
create function public.set_primary_duty_exception(scope uuid,meeting uuid,want_revision integer,reason text,new_start timestamptz,cancel_meeting boolean)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.set_primary_duty_exception(scope,meeting,want_revision,reason,new_start,cancel_meeting)
$$;
create function public.transition_primary_duty_meeting(scope uuid,meeting uuid,want_revision integer,want_stage text)
returns integer language sql security invoker set search_path='' as $$
 select cong_private.transition_primary_duty_meeting(scope,meeting,want_revision,want_stage)
$$;
create function public.list_primary_duty_eligible(scope uuid,template uuid)
returns jsonb language sql security invoker set search_path='' as $$
 select cong_private.list_primary_duty_eligible(scope,template)
$$;
create function public.list_primary_duty_admin(scope uuid)
returns jsonb language sql security invoker set search_path='' as $$
 select cong_private.list_primary_duty_admin(scope)
$$;
create function public.list_primary_duty_meetings(scope uuid,week date)
returns jsonb language sql security invoker set search_path='' as $$
 select cong_private.list_primary_duty_meetings(scope,week)
$$;
create function public.list_primary_duty_history(scope uuid,meeting uuid,after_revision integer)
returns jsonb language sql security invoker set search_path='' as $$
 select cong_private.list_primary_duty_history(scope,meeting,after_revision)
$$;
create function public.list_my_primary_duty_assignments(scope uuid,first_week date,last_week date)
returns jsonb language sql security invoker set search_path='' as $$
 select cong_private.list_my_primary_duty_assignments(scope,first_week,last_week)
$$;

revoke execute on function
  cong_private.duty_token_valid(boolean),
  cong_private.duty_member(uuid,uuid),
  cong_private.duty_elder(uuid,uuid),
  cong_private.duty_manager(uuid),
  cong_private.duty_eligible(uuid,uuid,uuid),
  cong_private.duty_lock(uuid,boolean),
  cong_private.duty_profiles_changed(),
  cong_private.duty_current_meeting(uuid,uuid,integer),
  cong_private.duty_slot_warning(uuid,uuid,uuid,integer),
  cong_private.duty_desired_slots(uuid,date,text),
  cong_private.configure_primary_duty_timezone(uuid,text),
  public.configure_primary_duty_timezone(uuid,text),
  cong_private.set_primary_duty_coordinator(uuid,uuid,integer,boolean),
  public.set_primary_duty_coordinator(uuid,uuid,integer,boolean),
  cong_private.save_primary_duty_template(uuid,uuid,integer,date,text,text,integer,boolean),
  public.save_primary_duty_template(uuid,uuid,integer,date,text,text,integer,boolean),
  cong_private.set_primary_duty_eligibility(uuid,uuid,uuid,integer,boolean),
  public.set_primary_duty_eligibility(uuid,uuid,uuid,integer,boolean),
  cong_private.generate_primary_duty_meeting(uuid,date,text),
  public.generate_primary_duty_meeting(uuid,date,text),
  cong_private.reconcile_primary_duty_meeting(uuid,uuid,integer),
  public.reconcile_primary_duty_meeting(uuid,uuid,integer),
  cong_private.assign_primary_duty(uuid,uuid,integer,uuid,integer,uuid),
  public.assign_primary_duty(uuid,uuid,integer,uuid,integer,uuid),
  cong_private.set_primary_duty_exception(uuid,uuid,integer,text,timestamptz,boolean),
  public.set_primary_duty_exception(uuid,uuid,integer,text,timestamptz,boolean),
  cong_private.transition_primary_duty_meeting(uuid,uuid,integer,text),
  public.transition_primary_duty_meeting(uuid,uuid,integer,text),
  cong_private.list_primary_duty_eligible(uuid,uuid),
  public.list_primary_duty_eligible(uuid,uuid),
  cong_private.list_primary_duty_admin(uuid),
  public.list_primary_duty_admin(uuid),
  cong_private.list_primary_duty_meetings(uuid,date),
  public.list_primary_duty_meetings(uuid,date),
  cong_private.list_primary_duty_history(uuid,uuid,integer),
  public.list_primary_duty_history(uuid,uuid,integer),
  cong_private.list_my_primary_duty_assignments(uuid,date,date),
  public.list_my_primary_duty_assignments(uuid,date,date)
from public,anon,authenticated;
grant execute on function
  cong_private.configure_primary_duty_timezone(uuid,text),
  public.configure_primary_duty_timezone(uuid,text),
  cong_private.set_primary_duty_coordinator(uuid,uuid,integer,boolean),
  public.set_primary_duty_coordinator(uuid,uuid,integer,boolean),
  cong_private.save_primary_duty_template(uuid,uuid,integer,date,text,text,integer,boolean),
  public.save_primary_duty_template(uuid,uuid,integer,date,text,text,integer,boolean),
  cong_private.set_primary_duty_eligibility(uuid,uuid,uuid,integer,boolean),
  public.set_primary_duty_eligibility(uuid,uuid,uuid,integer,boolean),
  cong_private.generate_primary_duty_meeting(uuid,date,text),
  public.generate_primary_duty_meeting(uuid,date,text),
  cong_private.reconcile_primary_duty_meeting(uuid,uuid,integer),
  public.reconcile_primary_duty_meeting(uuid,uuid,integer),
  cong_private.assign_primary_duty(uuid,uuid,integer,uuid,integer,uuid),
  public.assign_primary_duty(uuid,uuid,integer,uuid,integer,uuid),
  cong_private.set_primary_duty_exception(uuid,uuid,integer,text,timestamptz,boolean),
  public.set_primary_duty_exception(uuid,uuid,integer,text,timestamptz,boolean),
  cong_private.transition_primary_duty_meeting(uuid,uuid,integer,text),
  public.transition_primary_duty_meeting(uuid,uuid,integer,text),
  cong_private.list_primary_duty_eligible(uuid,uuid),
  public.list_primary_duty_eligible(uuid,uuid),
  cong_private.list_primary_duty_admin(uuid),
  public.list_primary_duty_admin(uuid),
  cong_private.list_primary_duty_meetings(uuid,date),
  public.list_primary_duty_meetings(uuid,date),
  cong_private.list_primary_duty_history(uuid,uuid,integer),
  public.list_primary_duty_history(uuid,uuid,integer),
  cong_private.list_my_primary_duty_assignments(uuid,date,date),
  public.list_my_primary_duty_assignments(uuid,date,date)
to authenticated;
