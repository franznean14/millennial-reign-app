-- New geographic records only. Current primary membership is the sole scope.
-- No backfill, profile transfer, secondary membership, contact writes or direct table API.
-- Public invoker wrappers expose only checked JSON; private storage is not granted.
create table cong_private.geographic_territories (
  id uuid not null,
  congregation_id uuid not null references public.congregations(id),
  name text not null check (char_length(name) between 1 and 80),
  geographic_boundary jsonb not null check (jsonb_typeof(geographic_boundary)='array'
    and jsonb_array_length(geographic_boundary) between 3 and 250),
  revision integer not null default 1 check(revision>0),
  assignment_member_id uuid,
  assignment_group_name text,
  check (assignment_member_id is null or assignment_group_name is null),
  check (assignment_group_name is null or char_length(assignment_group_name) between 1 and 120),
  created_at timestamptz not null default statement_timestamp(),
  updated_at timestamptz not null default statement_timestamp(),
  primary key(congregation_id,id)
);
create unique index geographic_territories_scope_name_uq
  on cong_private.geographic_territories(congregation_id,lower(name));
create table cong_private.geographic_territory_revisions (
  congregation_id uuid not null,
  territory_id uuid not null,
  revision integer not null check(revision>0),
  name text not null,
  geographic_boundary jsonb not null,
  assignment_member_id uuid,
  assignment_group_name text,
  changed_by uuid references auth.users(id) on delete set null,
  changed_at timestamptz not null default statement_timestamp(),
  primary key(congregation_id,territory_id,revision),
  foreign key(congregation_id,territory_id) references cong_private.geographic_territories(congregation_id,id)
);
alter table cong_private.geographic_territories enable row level security;
alter table cong_private.geographic_territory_revisions enable row level security;
revoke all on cong_private.geographic_territories, cong_private.geographic_territory_revisions from public, anon, authenticated;

-- Matches the native TerritoryVertex local planar boundary contract:
-- 3...250 finite vertices; no degenerate, repeated, folding, crossing,
-- self-touching, pole or dateline-spanning polygon. No implicit ring closure.
create function cong_private.territory_orientation(
  ax double precision,ay double precision,bx double precision,by double precision,cx double precision,cy double precision
) returns integer language sql immutable strict set search_path='' as $$
  select case when abs((bx-ax)*(cy-ay)-(by-ay)*(cx-ax)) <=
    1e-9*sqrt((bx-ax)*(bx-ax)+(by-ay)*(by-ay)) then 0
    when (bx-ax)*(cy-ay)-(by-ay)*(cx-ax)>0 then 1 else -1 end
$$;
create function cong_private.territory_on_segment(
  px double precision,py double precision,ax double precision,ay double precision,bx double precision,by double precision
) returns boolean language sql immutable strict set search_path='' as $$
  select cong_private.territory_orientation(ax,ay,bx,by,px,py)=0
    and px between least(ax,bx)-1e-9 and greatest(ax,bx)+1e-9
    and py between least(ay,by)-1e-9 and greatest(ay,by)+1e-9
$$;
create function cong_private.valid_territory_boundary(boundary jsonb)
returns boolean language plpgsql immutable set search_path='' as $$
declare xs double precision[]:='{}'; ys double precision[]:='{}';
  v jsonb; n integer; i integer; j integer; prev_i integer; next_i integer; next_j integer;
  x double precision; y double precision; twice_area double precision:=0;
begin
  if boundary is null or jsonb_typeof(boundary) <> 'array' or pg_column_size(boundary)>40000 then return false; end if;
  n:=jsonb_array_length(boundary);
  if n not between 3 and 250 then return false; end if;
  for v in select value from jsonb_array_elements(boundary) loop
    if jsonb_typeof(v)<>'object' or not(v ? 'latitude' and v ? 'longitude')
      or (v-'latitude'-'longitude')<>'{}'::jsonb
      or jsonb_typeof(v->'latitude')<>'number' or jsonb_typeof(v->'longitude')<>'number' then return false; end if;
    x:=(v->>'longitude')::double precision; y:=(v->>'latitude')::double precision;
    if not(x between -180 and 180 and y > -90 and y < 90) then return false; end if;
    xs:=array_append(xs,x); ys:=array_append(ys,y);
  end loop;
  if (select max(x0)-min(x0) from unnest(xs) x0)>=180 then return false; end if;
  for i in 1..n loop
    prev_i:=case when i=1 then n else i-1 end;
    next_i:=case when i=n then 1 else i+1 end;
    if cong_private.territory_orientation(xs[prev_i],ys[prev_i],xs[i],ys[i],xs[next_i],ys[next_i])=0
      and ((xs[prev_i]-xs[i])*(xs[next_i]-xs[i])+(ys[prev_i]-ys[i])*(ys[next_i]-ys[i]))>0 then return false; end if;
    for j in i+1..n loop
      if abs(xs[i]-xs[j])<=1e-9 and abs(ys[i]-ys[j])<=1e-9 then return false; end if;
      if j=i+1 or (i=1 and j=n) then continue; end if;
      next_j:=case when j=n then 1 else j+1 end;
      if (cong_private.territory_orientation(xs[i],ys[i],xs[next_i],ys[next_i],xs[j],ys[j])
        *cong_private.territory_orientation(xs[i],ys[i],xs[next_i],ys[next_i],xs[next_j],ys[next_j])<0
        and cong_private.territory_orientation(xs[j],ys[j],xs[next_j],ys[next_j],xs[i],ys[i])
        *cong_private.territory_orientation(xs[j],ys[j],xs[next_j],ys[next_j],xs[next_i],ys[next_i])<0)
        or cong_private.territory_on_segment(xs[i],ys[i],xs[j],ys[j],xs[next_j],ys[next_j])
        or cong_private.territory_on_segment(xs[next_i],ys[next_i],xs[j],ys[j],xs[next_j],ys[next_j])
        or cong_private.territory_on_segment(xs[j],ys[j],xs[i],ys[i],xs[next_i],ys[next_i])
        or cong_private.territory_on_segment(xs[next_j],ys[next_j],xs[i],ys[i],xs[next_i],ys[next_i])
      then return false; end if;
    end loop;
  end loop;
  for i in 2..n-1 loop
    twice_area:=twice_area+(xs[i]-xs[1])*(ys[i+1]-ys[1])-(ys[i]-ys[1])*(xs[i+1]-xs[1]);
  end loop;
  return abs(twice_area)>1e-14;
exception when numeric_value_out_of_range then return false;
end $$;

-- Profile scope and privileges are read from the database, not JWT metadata.
-- No global admin override and no additional-setup membership access.
create function cong_private.primary_territory_scope(expected_congregation uuid)
returns table(congregation_id uuid,can_manage boolean)
language sql stable set search_path='' as $$
  select p.congregation_id,coalesce(p.privileges && array['Elder','Ministerial Servant']::text[],false)
  from public.profiles p join public.congregations c on c.id=p.congregation_id
  where p.id=auth.uid() and p.congregation_id=expected_congregation
    and p.is_congregation_guest is false and cong_private.setup_actor_verified()
$$;

-- These legacy profile fields are editable display labels, NOT authority.
-- Filter malformed or excessive labels so one publisher cannot block every
-- manager's territory snapshot. Whitespace/codepoints mirror Foundation;
-- SQL text cannot contain NUL. Supabase databases are UTF-8.
create function cong_private.safe_territory_label(raw text,max_length integer)
returns text language plpgsql immutable set search_path='' as $$
declare label text:=btrim(raw,U&'\0009\000A\000B\000C\000D\0020\0085\00A0\1680\2000\2001\2002\2003\2004\2005\2006\2007\2008\2009\200A\200B\2028\2029\202F\205F\3000');
begin
  if label is null or char_length(label) not between 1 and max_length then return null; end if;
  if exists(select 1 from generate_series(1,char_length(label)) i
    cross join lateral (select ascii(substr(label,i,1)) cp) x
    where cp between 1 and 31
      or cp between 127 and 159
      or cp=173
      or cp between 1536 and 1541
      or cp=1564
      or cp=1757
      or cp=1807
      or cp between 2192 and 2193
      or cp=2274
      or cp=6158
      or cp between 8203 and 8207
      or cp between 8234 and 8238
      or cp between 8288 and 8292
      or cp between 8294 and 8303
      or cp=65279
      or cp between 65529 and 65531
      or cp=69821
      or cp=69837
      or cp between 78896 and 78911
      or cp between 113824 and 113827
      or cp between 119155 and 119162
      or cp=917505
      or cp between 917536 and 917631) then return null; end if;
  return label;
end $$;

create function cong_private.territory_assignment_options(scope uuid)
returns table(member_id uuid,group_name text,label text)
language sql stable set search_path='' as $$
  with eligible as (
    select p.id,
      cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250) member_label,
      cong_private.safe_territory_label(p.group_name,120) group_label
    from public.profiles p join auth.users u on u.id=p.id
    where p.congregation_id=scope and p.is_congregation_guest is false
      and u.email_confirmed_at is not null and u.is_anonymous is not true
  )
  select id,null::text,member_label from eligible where member_label is not null
  union all
  select null::uuid,group_label,group_label from eligible
    where group_label is not null group by group_label
$$;

-- Assignment labels are computed from current eligible primary members. A
-- transfer or guest conversion must not expose the departed person's name/id.
create function cong_private.territory_response(t cong_private.geographic_territories)
returns jsonb language sql stable set search_path='' as $$
  select jsonb_build_object('id',t.id,'congregation_id',t.congregation_id,'name',t.name,'geographic_boundary',t.geographic_boundary,
    'revision',t.revision,'assignment',o.label,'assignment_member_id',o.member_id,
    'assignment_group_name',o.group_name)
  from (select 1) stub left join lateral (
    select p.id as member_id,null::text as group_name,cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250) as label
    from public.profiles p join auth.users u on u.id=p.id
    where p.id=t.assignment_member_id and p.congregation_id=t.congregation_id
      and p.is_congregation_guest is false and u.email_confirmed_at is not null and u.is_anonymous is not true
      and cong_private.safe_territory_label(concat_ws(' ',p.first_name,p.last_name),250) is not null
    union all
    select null::uuid,t.assignment_group_name,t.assignment_group_name where exists(
      select 1 from public.profiles p join auth.users u on u.id=p.id
      where p.congregation_id=t.congregation_id and p.is_congregation_guest is false
        and u.email_confirmed_at is not null and u.is_anonymous is not true
        and cong_private.safe_territory_label(p.group_name,120)=t.assignment_group_name)
    limit 1
  ) o on true
$$;

create function cong_private.list_my_territories(expected_congregation uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare scope_id uuid; manager boolean; rows jsonb; options jsonb:='[]'::jsonb;
begin
  select s.congregation_id,s.can_manage into scope_id,manager
    from cong_private.primary_territory_scope(expected_congregation) s;
  if scope_id is null then raise exception 'territory_scope_forbidden' using errcode='42501'; end if;
  select coalesce(jsonb_agg(cong_private.territory_response(t) order by lower(t.name),t.id),'[]'::jsonb)
    into rows from cong_private.geographic_territories t where t.congregation_id=scope_id;
  if manager then
    -- Return no partial result; explicit bound instead of arbitrary pagination.
    if (select count(*) from cong_private.territory_assignment_options(scope_id))>1000 then
      raise exception 'territory_assignment_options_limit' using errcode='54000';
    end if;
    select coalesce(jsonb_agg(to_jsonb(a) order by lower(a.label),a.member_id,a.group_name),'[]'::jsonb)
      into options from cong_private.territory_assignment_options(scope_id) a;
  end if;
  return jsonb_build_object('account_id',auth.uid(),'congregation_id',scope_id,'can_manage',manager,'territories',rows,'assignment_options',options);
end $$;

create function cong_private.save_my_territory(
  expected_congregation uuid,territory_id uuid,expected_revision integer,territory_name text,
  geographic_boundary jsonb,assignment_member_id uuid,assignment_group_name text
) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); p public.profiles; t cong_private.geographic_territories;
  clean_name text:=cong_private.safe_territory_label(territory_name,80);
  clean_group text:=cong_private.safe_territory_label(assignment_group_name,120);
begin
  if not cong_private.setup_actor_verified() then raise exception 'territory_scope_forbidden' using errcode='42501'; end if;
  -- Fail closed before touching arbitrary congregation locks. Scope is
  -- resolved from the actor profile and then verified again under lock.
  if not exists(select 1 from cong_private.primary_territory_scope(expected_congregation) s where s.can_manage)
  then raise exception 'territory_scope_forbidden' using errcode='42501'; end if;
  if territory_id is null or expected_revision is null or expected_revision<0 or expected_revision=2147483647
    or clean_name is null or (assignment_group_name is not null and clean_group is null)
    or not cong_private.valid_territory_boundary(geographic_boundary)
    or (assignment_member_id is not null and clean_group is not null)
    or (clean_group is not null and char_length(clean_group)>120)
  then raise exception 'territory_invalid' using errcode='22023'; end if;

  -- Serialize territory writes in the resolved primary congregation. Take
  -- the congregation lock before profile locks so simultaneous assignments
  -- of two managers to each other do not invert the lock order.
  perform 1 from public.congregations c where c.id=expected_congregation for update;
  if not found then raise exception 'territory_scope_forbidden' using errcode='42501'; end if;
  select * into p from public.profiles where id=actor for update;
  if p.id is null or p.congregation_id is null or p.congregation_id is distinct from expected_congregation
    or p.is_congregation_guest is not false or not coalesce(p.privileges && array['Elder','Ministerial Servant']::text[],false)
    or not cong_private.setup_actor_verified()
  then raise exception 'territory_scope_forbidden' using errcode='42501'; end if;
  if assignment_member_id is not null or clean_group is not null then
    -- Lock a presently eligible target (or one member of the named group)
    -- until commit; assignment membership cannot change during this save.
    perform 1 from public.profiles target join auth.users u on u.id=target.id
      where target.congregation_id=p.congregation_id and target.is_congregation_guest is false
        and u.email_confirmed_at is not null and u.is_anonymous is not true
        and ((target.id=assignment_member_id and cong_private.safe_territory_label(concat_ws(' ',target.first_name,target.last_name),250) is not null)
          or cong_private.safe_territory_label(target.group_name,120)=clean_group)
      order by target.id limit 1 for share of target,u;
    if not found then raise exception 'territory_assignment_invalid' using errcode='22023'; end if;
  end if;
  if expected_revision=0 then
    if (select count(*) from cong_private.geographic_territories where congregation_id=p.congregation_id)>=500
    then raise exception 'territory_limit' using errcode='54000'; end if;
    insert into cong_private.geographic_territories(id,congregation_id,name,geographic_boundary,assignment_member_id,assignment_group_name)
      values(territory_id,p.congregation_id,clean_name,geographic_boundary,assignment_member_id,clean_group)
      on conflict do nothing returning * into t;
  else
    update cong_private.geographic_territories g set
      name=clean_name,geographic_boundary=save_my_territory.geographic_boundary,
      assignment_member_id=save_my_territory.assignment_member_id,assignment_group_name=clean_group,
      revision=g.revision+1,updated_at=statement_timestamp()
    where g.id=territory_id and g.congregation_id=p.congregation_id and g.revision=expected_revision
    returning * into t;
  end if;
  -- Same error for stale and wrong/nonexistent row, never reveal existence of another unit's ID.
  if t.id is null then raise exception 'territory_revision_conflict' using errcode='40001'; end if;
  insert into cong_private.geographic_territory_revisions(congregation_id,territory_id,revision,name,geographic_boundary,
    assignment_member_id,assignment_group_name,changed_by)
  values(t.congregation_id,t.id,t.revision,t.name,t.geographic_boundary,t.assignment_member_id,t.assignment_group_name,actor);
  return cong_private.territory_response(t);
exception when unique_violation then
  raise exception 'territory_revision_conflict' using errcode='40001';
end $$;

create function public.list_my_territories(expected_congregation uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
  select cong_private.list_my_territories(expected_congregation)
$$;
create function public.save_my_territory(
  expected_congregation uuid,territory_id uuid,expected_revision integer,territory_name text,
  geographic_boundary jsonb,assignment_member_id uuid,assignment_group_name text
) returns jsonb language sql security invoker set search_path='' as $$
  select cong_private.save_my_territory(expected_congregation,territory_id,expected_revision,territory_name,
    geographic_boundary,assignment_member_id,assignment_group_name)
$$;

revoke execute on function
  cong_private.territory_orientation(double precision,double precision,double precision,double precision,double precision,double precision),
  cong_private.territory_on_segment(double precision,double precision,double precision,double precision,double precision,double precision),
  cong_private.valid_territory_boundary(jsonb),cong_private.primary_territory_scope(uuid),
  cong_private.safe_territory_label(text,integer),cong_private.territory_assignment_options(uuid),cong_private.territory_response(cong_private.geographic_territories),
  cong_private.list_my_territories(uuid),cong_private.save_my_territory(uuid,uuid,integer,text,jsonb,uuid,text),
  public.list_my_territories(uuid),public.save_my_territory(uuid,uuid,integer,text,jsonb,uuid,text)
from public,anon,authenticated;
grant execute on function
  cong_private.list_my_territories(uuid),cong_private.save_my_territory(uuid,uuid,integer,text,jsonb,uuid,text),
  public.list_my_territories(uuid),public.save_my_territory(uuid,uuid,integer,text,jsonb,uuid,text)
to authenticated;
