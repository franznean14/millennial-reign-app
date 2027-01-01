-- Native verified Elder setup uses the existing congregation schedule as the
-- sole source of truth. No occurrences, assignments or publications are rewritten.
create function cong_private.primary_recurring_schedule_snapshot(scope uuid)
returns jsonb language sql stable set search_path='' as $$
  with config as (
    select c.id,c.updated_at,c.midweek_day,c.midweek_start,c.weekend_day,c.weekend_start,
      c.meeting_duration_minutes,s.time_zone
    from public.congregations c left join cong_private.duty_settings s on s.congregation_id=c.id
    where c.id=scope
  )
  select jsonb_build_object('account_id',auth.uid(),'congregation_id',scope,
    'revision',md5(to_jsonb(config)::text),
    'midweek_day',midweek_day,'midweek_start',midweek_start,
    'weekend_day',weekend_day,'weekend_start',weekend_start,
    'meeting_duration_minutes',meeting_duration_minutes,'timezone',time_zone,
    'suggested_timezone',case when time_zone is null and scope='86325b59-6dfa-462a-9a29-bba0402d767b'::uuid then 'Asia/Manila' end)
  from config
$$;

create function cong_private.list_primary_recurring_schedule(scope uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if not coalesce(cong_private.duty_manager(scope),false)
    or not coalesce(cong_private.duty_elder(scope,auth.uid()),false)
    then raise exception 'duty_forbidden' using errcode='42501';end if;
  return cong_private.primary_recurring_schedule_snapshot(scope);
end $$;

create function cong_private.save_primary_recurring_schedule(scope uuid,want_revision text,
  midweek integer,midweek_at time,weekend integer,weekend_at time,duration integer,zone text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare previous jsonb;
begin
  -- Same congregation lock used by all planner generation and duty setup writes.
  perform cong_private.duty_lock(scope,true);
  previous:=cong_private.primary_recurring_schedule_snapshot(scope);
  if want_revision is null or previous->>'revision' is distinct from want_revision
    then raise exception 'duty_schedule_revision_conflict' using errcode='40001';end if;
  if midweek is null or midweek not between 1 and 5 or midweek_at is null or midweek_at>=time '24:00'
    or weekend is null or weekend not in (0,6) or weekend_at is null or weekend_at>=time '24:00'
    or duration is null or duration not between 1 and 240
    or zone is null or length(zone)>80 or not exists(select 1 from pg_timezone_names z where z.name=zone)
    then raise exception 'duty_invalid' using errcode='22023';end if;
  -- Retain the existing one-time timezone contract. A configured zone cannot
  -- silently change; correction requires a separately reviewed migration path.
  if previous->>'timezone' is not null and previous->>'timezone' is distinct from zone
    then raise exception 'duty_timezone_already_configured' using errcode='40001';end if;
  perform cong_private.configure_primary_duty_timezone(scope,zone);
  update public.congregations c set midweek_day=midweek,midweek_start=midweek_at,
    weekend_day=weekend,weekend_start=weekend_at,meeting_duration_minutes=duration
  where c.id=scope and (c.midweek_day,c.midweek_start,c.weekend_day,c.weekend_start,c.meeting_duration_minutes)
     is distinct from (midweek,midweek_at,weekend,weekend_at,duration);
  return cong_private.primary_recurring_schedule_snapshot(scope);
end $$;

create function public.list_primary_recurring_schedule(scope uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
  select cong_private.list_primary_recurring_schedule(scope)
$$;
create function public.save_primary_recurring_schedule(scope uuid,want_revision text,
  midweek integer,midweek_at time,weekend integer,weekend_at time,duration integer,zone text)
returns jsonb language sql security invoker set search_path='' as $$
  select cong_private.save_primary_recurring_schedule(scope,want_revision,midweek,midweek_at,weekend,weekend_at,duration,zone)
$$;
revoke all on function cong_private.primary_recurring_schedule_snapshot(uuid),
  cong_private.list_primary_recurring_schedule(uuid),public.list_primary_recurring_schedule(uuid),
  cong_private.save_primary_recurring_schedule(uuid,text,integer,time,integer,time,integer,text),
  public.save_primary_recurring_schedule(uuid,text,integer,time,integer,time,integer,text)
  from public,anon,authenticated;
grant execute on function cong_private.list_primary_recurring_schedule(uuid),public.list_primary_recurring_schedule(uuid),
  cong_private.save_primary_recurring_schedule(uuid,text,integer,time,integer,time,integer,text),
  public.save_primary_recurring_schedule(uuid,text,integer,time,integer,time,integer,text)
  to authenticated;
