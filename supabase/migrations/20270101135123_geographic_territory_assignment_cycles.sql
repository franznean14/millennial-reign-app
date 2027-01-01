-- V2: sets of personal holders, distinct group / available states, explicit return,
-- and immutable assignment events. Read scope stays verified primary congregation.
-- Old clients fail closed when multi-holder territories are present. No contact changes.
-- Deploy only together with reviewed V2 clients; no production changes in this branch.

create function cong_private.valid_territory_member_set(ids uuid[])
returns boolean language plpgsql immutable set search_path='' as $$
begin
  if ids is null or cardinality(ids)>20 then return false; end if;
  if cardinality(ids)=0 then return true; end if;
  if array_ndims(ids)<>1 or array_lower(ids,1)<>1 then return false; end if;
  return array_position(ids,null) is null
    and cardinality(ids)=(select count(distinct id) from unnest(ids) id);
end $$;

alter table cong_private.geographic_territories
  add column assignment_member_ids uuid[] not null default '{}'::uuid[],
  add column assignment_started_at timestamptz,
  add column assignment_started_by uuid references auth.users(id) on delete set null;
alter table cong_private.geographic_territory_revisions
  add column assignment_member_ids uuid[] not null default '{}'::uuid[],
  add column assignment_event text;

-- The existing verified ledger has the original assignment values. Backfill
-- sets without changing historical revisions/timestamps. Legacy clear was not
-- an explicit completion; never manufacture a historical 'returned' event.
update cong_private.geographic_territories set assignment_member_ids=array[assignment_member_id]
where assignment_member_id is not null;
update cong_private.geographic_territory_revisions set assignment_member_ids=array[assignment_member_id]
where assignment_member_id is not null;
with ordered as (
  select congregation_id,territory_id,revision,assignment_member_ids,assignment_group_name,
    lag(assignment_member_ids) over w prev_ids,lag(assignment_group_name) over w prev_group,
    lag(revision) over w prev_revision
  from cong_private.geographic_territory_revisions
  window w as (partition by congregation_id,territory_id order by revision)
)
update cong_private.geographic_territory_revisions r set assignment_event=case
  when o.prev_revision is null and (cardinality(o.assignment_member_ids)>0 or o.assignment_group_name is not null) then 'assigned'
  when o.prev_revision is null then 'created_available'
  when o.prev_ids is not distinct from o.assignment_member_ids and o.prev_group is not distinct from o.assignment_group_name then 'edited'
  when cardinality(o.assignment_member_ids)=0 and o.assignment_group_name is null then 'assignment_cleared'
  when cardinality(o.prev_ids)=0 and o.prev_group is null then 'assigned'
  else 'reassigned' end
from ordered o where (r.congregation_id,r.territory_id,r.revision)=(o.congregation_id,o.territory_id,o.revision);

-- Backfill current cycle start only from an actual matching ledger entry.
-- Unknown/missing evidence remains NULL. Historical actor identity is never
-- copied out of private storage unless presently verified and in scope.
with starts as (
  select distinct on (g.congregation_id,g.id) g.congregation_id,g.id,r.changed_at,r.changed_by
  from cong_private.geographic_territories g
  join cong_private.geographic_territory_revisions r
    on (r.congregation_id,r.territory_id)=(g.congregation_id,g.id)
   and r.revision<=g.revision and r.assignment_event in ('assigned','reassigned')
  where (cardinality(g.assignment_member_ids)>0 or g.assignment_group_name is not null)
    and r.assignment_member_ids=g.assignment_member_ids
    and r.assignment_group_name is not distinct from g.assignment_group_name
    and not exists (
       select 1 from cong_private.geographic_territory_revisions later
       where (later.congregation_id,later.territory_id)=(g.congregation_id,g.id)
       and later.revision>r.revision and later.revision<=g.revision
       and later.assignment_event<>'edited'
    )
  order by g.congregation_id,g.id,r.revision desc
)
update cong_private.geographic_territories g
set assignment_started_at=s.changed_at,assignment_started_by=s.changed_by
from starts s where (s.congregation_id,s.id)=(g.congregation_id,g.id);

alter table cong_private.geographic_territory_revisions alter column assignment_event set not null;
alter table cong_private.geographic_territory_revisions add check(assignment_event in
  ('created_available','assigned','reassigned','assignment_cleared','returned','edited'));
alter table cong_private.geographic_territories add check (
  cong_private.valid_territory_member_set(assignment_member_ids)
  and (cardinality(assignment_member_ids)=0 or assignment_group_name is null)
  and assignment_member_id is not distinct from
      (case when cardinality(assignment_member_ids)=1 then assignment_member_ids[1] else null end)
  and ((cardinality(assignment_member_ids)>0 or assignment_group_name is not null)
      or (assignment_started_at is null and assignment_started_by is null))
);
alter table cong_private.geographic_territory_revisions add check (
  cong_private.valid_territory_member_set(assignment_member_ids)
  and (cardinality(assignment_member_ids)=0 or assignment_group_name is null)
  and assignment_member_id is not distinct from
      (case when cardinality(assignment_member_ids)=1 then assignment_member_ids[1] else null end)
);
-- DDL preserves RLS and table ACLs. Explicitly keep private relations private.
revoke all on cong_private.geographic_territories,cong_private.geographic_territory_revisions from public,anon,authenticated;

-- Current eligible holders only. Per-member masking is independent, and the
-- original assignment kind survives even if every publisher has departed.
create function cong_private.territory_assignment_v2(scope uuid, ids uuid[], group_name text)
returns jsonb language sql stable set search_path='' as $$
  with publishers as (
    select coalesce(jsonb_agg(jsonb_build_object('member_id',p.id,
      'label',cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250))
      order by p.id),'[]'::jsonb) as holders
    from public.profiles p join auth.users u on u.id=p.id
    where p.id=any(ids) and p.congregation_id=scope and p.is_congregation_guest is false
      and u.email_confirmed_at is not null and u.is_anonymous is not true
      and cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250) is not null
  ), grp as (
    select territory_assignment_v2.group_name as group_name from public.profiles p join auth.users u on u.id=p.id
    where territory_assignment_v2.group_name is not null and p.congregation_id=scope and p.is_congregation_guest is false
      and u.email_confirmed_at is not null and u.is_anonymous is not true
      and cong_private.safe_territory_label(p.group_name,120)=territory_assignment_v2.group_name
    limit 1
  )
  select jsonb_build_object(
    'mode',case when cardinality(ids)>0 then 'personal' when group_name is not null then 'group' else 'available' end,
    'publishers',publishers.holders,
    'group_name',(select grp.group_name from grp),
    'needs_review',case when cardinality(ids)>0 then jsonb_array_length(publishers.holders)<>cardinality(ids)
      when group_name is not null then not exists(select 1 from grp) else false end)
  from publishers
$$;

create function cong_private.territory_response_v2(t cong_private.geographic_territories)
returns jsonb language sql stable set search_path='' as $$
  select jsonb_build_object('id',t.id,'congregation_id',t.congregation_id,'name',t.name,
    'geographic_boundary',t.geographic_boundary,'revision',t.revision,
    'assignment',cong_private.territory_assignment_v2(t.congregation_id,t.assignment_member_ids,t.assignment_group_name),
    'assignment_started_at',t.assignment_started_at)
$$;

-- Exact same scope as PR20. No group-label authorization or secondary access.
create function cong_private.list_my_territories_v2(expected_congregation uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare scope_id uuid; manager boolean; rows jsonb; options jsonb:='[]'::jsonb;
begin
  select s.congregation_id,s.can_manage into scope_id,manager
  from cong_private.primary_territory_scope(expected_congregation) s;
  if scope_id is null then raise exception 'territory_scope_forbidden' using errcode='42501'; end if;
  select coalesce(jsonb_agg(cong_private.territory_response_v2(t) order by lower(t.name),t.id),'[]'::jsonb)
  into rows from cong_private.geographic_territories t where t.congregation_id=scope_id;
  if manager then
    if (select count(*) from cong_private.territory_assignment_options(scope_id))>1000
      then raise exception 'territory_assignment_options_limit' using errcode='54000'; end if;
    select coalesce(jsonb_agg(to_jsonb(a) order by lower(a.label),a.member_id,a.group_name),'[]'::jsonb)
      into options from cong_private.territory_assignment_options(scope_id) a;
  end if;
  return jsonb_build_object('account_id',auth.uid(),'congregation_id',scope_id,'can_manage',manager,
    'territories',rows,'assignment_options',options);
end $$;

-- Shared mutation path, serialized per verified primary congregation.
-- Never exposed to the client. Legacy cannot mutate a multi-holder state.
-- A Return is always explicit and is manager-only in this first release.
create function cong_private.write_territory_v2(
  p_scope uuid,p_id uuid,p_revision integer,p_name text,p_boundary jsonb,p_ids uuid[],p_group text,
  p_legacy boolean,p_return boolean
) returns cong_private.geographic_territories
language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); p public.profiles;
  old cong_private.geographic_territories; saved cong_private.geographic_territories;
  clean_name text:=cong_private.safe_territory_label(p_name,80);
  clean_group text:=cong_private.safe_territory_label(p_group,120);
  ids uuid[]; locked_count integer; event text;
  was_assigned boolean:=false; now_assigned boolean; assignment_changed boolean:=false;
begin
  if not cong_private.setup_actor_verified() or not exists(
    select 1 from cong_private.primary_territory_scope(p_scope) s where s.can_manage)
  then raise exception 'territory_scope_forbidden' using errcode='42501'; end if;
  if p_id is null or p_revision is null or p_revision<0 or p_revision=2147483647
    or p_legacy is null or p_return is null
    or (p_return and (p_revision=0 or p_legacy))
  then raise exception 'territory_invalid' using errcode='22023'; end if;
  if not p_return then
    if clean_name is null or not cong_private.valid_territory_boundary(p_boundary)
      or not cong_private.valid_territory_member_set(p_ids)
      or (p_group is not null and clean_group is null)
      or (cardinality(p_ids)>0 and clean_group is not null)
      or (p_legacy and cardinality(p_ids)>1)
    then raise exception 'territory_invalid' using errcode='22023'; end if;
    select coalesce(array_agg(q.id order by q.id),'{}'::uuid[]) into ids from unnest(p_ids) q(id);
  else
    ids:='{}'::uuid[]; clean_group:=null;
  end if;
  perform 1 from public.congregations c where c.id=p_scope for update;
  if not found then raise exception 'territory_scope_forbidden' using errcode='42501'; end if;
  select * into p from public.profiles where id=actor for update;
  if p.id is null or p.congregation_id is distinct from p_scope
    or p.is_congregation_guest is not false
    or not coalesce(p.privileges && array['Elder','Ministerial Servant']::text[],false)
    or not cong_private.setup_actor_verified()
  then raise exception 'territory_scope_forbidden' using errcode='42501'; end if;

  if p_revision>0 then
    select * into old from cong_private.geographic_territories g
    where g.id=p_id and g.congregation_id=p_scope and g.revision=p_revision for update;
    if not found then raise exception 'territory_revision_conflict' using errcode='40001'; end if;
    if p_legacy and cardinality(old.assignment_member_ids)>1
      then raise exception 'territory_client_upgrade_required' using errcode='0A000'; end if;
    was_assigned:=cardinality(old.assignment_member_ids)>0 or old.assignment_group_name is not null;
    if p_return then
      if not was_assigned then raise exception 'territory_not_assigned' using errcode='22023'; end if;
      clean_name:=old.name; p_boundary:=old.geographic_boundary;
    end if;
  end if;
  now_assigned:=cardinality(ids)>0 or clean_group is not null;
  if not p_legacy and not p_return and was_assigned and not now_assigned
    then raise exception 'territory_explicit_return_required' using errcode='22023'; end if;

  if cardinality(ids)>0 then
    -- Lock all requested current primary, verified, non-guest publisher rows
    -- and their auth records before assignment. Every ID must be eligible.
    perform 1 from public.profiles target join auth.users u on u.id=target.id
      where target.id=any(ids) and target.congregation_id=p_scope and target.is_congregation_guest is false
      and u.email_confirmed_at is not null and u.is_anonymous is not true
      and cong_private.safe_territory_label(concat_ws(' ',target.first_name,target.last_name),250) is not null
      order by target.id for share of target,u;
    get diagnostics locked_count=row_count;
    if locked_count<>cardinality(ids)
      then raise exception 'territory_assignment_invalid' using errcode='22023'; end if;
  elsif clean_group is not null then
    perform 1 from public.profiles target join auth.users u on u.id=target.id
      where target.congregation_id=p_scope and target.is_congregation_guest is false
      and u.email_confirmed_at is not null and u.is_anonymous is not true
      and cong_private.safe_territory_label(target.group_name,120)=clean_group
      order by target.id limit 1 for share of target,u;
    if not found then raise exception 'territory_assignment_invalid' using errcode='22023'; end if;
  end if;

  if p_revision=0 then
    if (select count(*) from cong_private.geographic_territories where congregation_id=p_scope)>=500
      then raise exception 'territory_limit' using errcode='54000'; end if;
    event:=case when now_assigned then 'assigned' else 'created_available' end;
    insert into cong_private.geographic_territories(id,congregation_id,name,geographic_boundary,
      assignment_member_id,assignment_member_ids,assignment_group_name,assignment_started_at,assignment_started_by)
    values(p_id,p_scope,clean_name,p_boundary,case when cardinality(ids)=1 then ids[1] else null end,
      ids,clean_group,case when now_assigned then statement_timestamp() else null end,
      case when now_assigned then actor else null end)
    on conflict do nothing returning * into saved;
  else
    assignment_changed:=old.assignment_member_ids is distinct from ids or old.assignment_group_name is distinct from clean_group;
    event:=case when p_return then 'returned'
      when not assignment_changed then 'edited'
      when not now_assigned then 'assignment_cleared'
      when not was_assigned then 'assigned'
      else 'reassigned' end;
    update cong_private.geographic_territories g set name=clean_name,geographic_boundary=p_boundary,
      assignment_member_id=case when cardinality(ids)=1 then ids[1] else null end,
      assignment_member_ids=ids,assignment_group_name=clean_group,
      assignment_started_at=case when not now_assigned then null when assignment_changed then statement_timestamp() else old.assignment_started_at end,
      assignment_started_by=case when not now_assigned then null when assignment_changed then actor else old.assignment_started_by end,
      revision=g.revision+1,updated_at=statement_timestamp()
    where g.id=p_id and g.congregation_id=p_scope and g.revision=p_revision returning * into saved;
  end if;
  if saved.id is null then raise exception 'territory_revision_conflict' using errcode='40001'; end if;
  insert into cong_private.geographic_territory_revisions(congregation_id,territory_id,revision,name,geographic_boundary,
    assignment_member_id,assignment_member_ids,assignment_group_name,assignment_event,changed_by)
  values(saved.congregation_id,saved.id,saved.revision,saved.name,saved.geographic_boundary,
    saved.assignment_member_id,saved.assignment_member_ids,saved.assignment_group_name,event,actor);
  return saved;
exception when unique_violation then
  raise exception 'territory_revision_conflict' using errcode='40001';
end $$;

-- V1 compatibility: one-member / group / available only. Failing the entire
-- read is intentional; showing an omitted or truncated territory roster could
-- result in duplicate ministry work. Never guess which current holder to show.
create or replace function cong_private.list_my_territories(expected_congregation uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare scope_id uuid; manager boolean; rows jsonb; options jsonb:='[]'::jsonb;
begin
  select s.congregation_id,s.can_manage into scope_id,manager
    from cong_private.primary_territory_scope(expected_congregation) s;
  if scope_id is null then raise exception 'territory_scope_forbidden' using errcode='42501'; end if;
  if exists (select 1 from cong_private.geographic_territories t where t.congregation_id=scope_id and cardinality(t.assignment_member_ids)>1)
    then raise exception 'territory_client_upgrade_required' using errcode='0A000'; end if;
  select coalesce(jsonb_agg(cong_private.territory_response(t) order by lower(t.name),t.id),'[]'::jsonb)
    into rows from cong_private.geographic_territories t where t.congregation_id=scope_id;
  if manager then
    if (select count(*) from cong_private.territory_assignment_options(scope_id))>1000
      then raise exception 'territory_assignment_options_limit' using errcode='54000'; end if;
    select coalesce(jsonb_agg(to_jsonb(a) order by lower(a.label),a.member_id,a.group_name),'[]'::jsonb)
      into options from cong_private.territory_assignment_options(scope_id) a;
  end if;
  return jsonb_build_object('account_id',auth.uid(),'congregation_id',scope_id,'can_manage',manager,'territories',rows,'assignment_options',options);
end $$;

create or replace function cong_private.save_my_territory(
  expected_congregation uuid,territory_id uuid,expected_revision integer,territory_name text,
  geographic_boundary jsonb,assignment_member_id uuid,assignment_group_name text
) returns jsonb language sql security definer set search_path='' as $$
  select cong_private.territory_response(cong_private.write_territory_v2(expected_congregation,territory_id,
    expected_revision,territory_name,geographic_boundary,
    case when assignment_member_id is null then '{}'::uuid[] else array[assignment_member_id] end,
    assignment_group_name,true,false))
$$;

create function cong_private.save_my_territory_v2(
  expected_congregation uuid,territory_id uuid,expected_revision integer,territory_name text,
  geographic_boundary jsonb,assignment_member_ids uuid[],assignment_group_name text
) returns jsonb language sql security definer set search_path='' as $$
  select cong_private.territory_response_v2(cong_private.write_territory_v2(expected_congregation,territory_id,
    expected_revision,territory_name,geographic_boundary,assignment_member_ids,assignment_group_name,false,false))
$$;
create function cong_private.return_my_territory_v2(
  expected_congregation uuid,territory_id uuid,expected_revision integer
) returns jsonb language sql security definer set search_path='' as $$
  select cong_private.territory_response_v2(cong_private.write_territory_v2(expected_congregation,territory_id,
    expected_revision,null,null,'{}'::uuid[],null,false,true))
$$;

-- Manager explicitly opens a bounded revision history. Ordinary publishers
-- have no way to list it. Historical raw IDs are never returned; individual
-- actors and holders are projected as currently eligible primary identities.
create function cong_private.list_my_territory_history_v2(
  expected_congregation uuid,territory_id uuid,before_revision integer default null,page_size integer default 25
) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare scope_id uuid; manager boolean; rows jsonb;
begin
  select s.congregation_id,s.can_manage into scope_id,manager
  from cong_private.primary_territory_scope(expected_congregation) s;
  if scope_id is null or manager is not true then raise exception 'territory_scope_forbidden' using errcode='42501'; end if;
  if territory_id is null or (before_revision is not null and before_revision<=0) or page_size is null or page_size not between 1 and 50
    then raise exception 'territory_invalid' using errcode='22023'; end if;
  with page as (
    select r.* from cong_private.geographic_territory_revisions r
    where r.congregation_id=scope_id and r.territory_id=list_my_territory_history_v2.territory_id
      and (before_revision is null or r.revision<before_revision)
    order by r.revision desc limit page_size
  )
  select coalesce(jsonb_agg(jsonb_build_object('revision',r.revision,'event',r.assignment_event,
    'changed_at',r.changed_at,'actor',case when o.member_id is null then null else jsonb_build_object('member_id',o.member_id,'label',o.label) end,
    'assignment',cong_private.territory_assignment_v2(scope_id,r.assignment_member_ids,r.assignment_group_name),
    'previous_assignment',case when b.revision is null then null else cong_private.territory_assignment_v2(scope_id,b.assignment_member_ids,b.assignment_group_name) end)
    order by r.revision desc),'[]'::jsonb)
  into rows from page r
  left join cong_private.geographic_territory_revisions b on b.congregation_id=r.congregation_id and b.territory_id=r.territory_id and b.revision=r.revision-1
  left join lateral (
    select p.id as member_id,cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250) as label
    from public.profiles p join auth.users u on u.id=p.id
    where p.id=r.changed_by and p.congregation_id=scope_id and p.is_congregation_guest is false
      and u.email_confirmed_at is not null and u.is_anonymous is not true
      and cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250) is not null
  ) o on true;
  return jsonb_build_object('account_id',auth.uid(),'congregation_id',scope_id,'territory_id',territory_id,
    'revisions',rows,'next_before_revision',case when jsonb_array_length(rows)=page_size then (rows->(page_size-1)->>'revision')::integer else null end);
end $$;

create function public.list_my_territories_v2(expected_congregation uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
  select cong_private.list_my_territories_v2(expected_congregation)
$$;
create function public.save_my_territory_v2(
  expected_congregation uuid,territory_id uuid,expected_revision integer,territory_name text,
  geographic_boundary jsonb,assignment_member_ids uuid[],assignment_group_name text
) returns jsonb language sql security invoker set search_path='' as $$
  select cong_private.save_my_territory_v2(expected_congregation,territory_id,expected_revision,territory_name,
    geographic_boundary,assignment_member_ids,assignment_group_name)
$$;
create function public.return_my_territory_v2(expected_congregation uuid,territory_id uuid,expected_revision integer)
returns jsonb language sql security invoker set search_path='' as $$
  select cong_private.return_my_territory_v2(expected_congregation,territory_id,expected_revision)
$$;
create function public.list_my_territory_history_v2(
  expected_congregation uuid,territory_id uuid,before_revision integer default null,page_size integer default 25
) returns jsonb language sql stable security invoker set search_path='' as $$
  select cong_private.list_my_territory_history_v2(expected_congregation,territory_id,before_revision,page_size)
$$;

revoke execute on function
  cong_private.valid_territory_member_set(uuid[]),
  cong_private.territory_assignment_v2(uuid,uuid[],text),
  cong_private.territory_response_v2(cong_private.geographic_territories),
  cong_private.write_territory_v2(uuid,uuid,integer,text,jsonb,uuid[],text,boolean,boolean),
  cong_private.list_my_territories_v2(uuid),cong_private.save_my_territory_v2(uuid,uuid,integer,text,jsonb,uuid[],text),
  cong_private.return_my_territory_v2(uuid,uuid,integer),cong_private.list_my_territory_history_v2(uuid,uuid,integer,integer),
  public.list_my_territories_v2(uuid),public.save_my_territory_v2(uuid,uuid,integer,text,jsonb,uuid[],text),
  public.return_my_territory_v2(uuid,uuid,integer),public.list_my_territory_history_v2(uuid,uuid,integer,integer)
from public,anon,authenticated;
grant execute on function
  cong_private.list_my_territories_v2(uuid),cong_private.save_my_territory_v2(uuid,uuid,integer,text,jsonb,uuid[],text),
  cong_private.return_my_territory_v2(uuid,uuid,integer),cong_private.list_my_territory_history_v2(uuid,uuid,integer,integer),
  public.list_my_territories_v2(uuid),public.save_my_territory_v2(uuid,uuid,integer,text,jsonb,uuid[],text),
  public.return_my_territory_v2(uuid,uuid,integer),public.list_my_territory_history_v2(uuid,uuid,integer,integer)
to authenticated;
