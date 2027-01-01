-- Read one immutable, reviewed meeting-workbook metadata record independently
-- of meeting occurrences. The existing overseer/owner-pilot authorization,
-- scope and current session checks are unchanged. No publishers, assignments,
-- registered_by, raw publication files, or storage permissions are returned.
create function cong_private.read_primary_program_import(scope uuid, importer uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
  if not coalesce(cong_private.program_can_manage(scope,true),false) then
    raise exception 'program_forbidden' using errcode='42501';
  end if;
  if importer is null then raise exception 'program_import_invalid' using errcode='22023'; end if;
  select jsonb_build_object('account_id',auth.uid(),'congregation_id',scope,
    'id',i.id,'issue_start',i.issue_start,'parser_version',i.parser_version,
    'source_fingerprint',i.source_fingerprint,'metadata_digest',i.metadata_digest,
    'registered_at',i.registered_at,'metadata',i.payload)
    into result from cong_private.program_imports i
    where i.congregation_id=scope and i.id=importer
      and cong_private.program_validate_import(i.payload)=i.issue_start
      and i.source_fingerprint=i.payload->>'sourceFingerprint'
      and i.metadata_digest=encode(sha256(convert_to((i.payload-'sourceFingerprint')::text,'UTF8')),'hex');
  if result is null then raise exception 'program_import_invalid' using errcode='22023'; end if;
  return result;
end $$;
create function public.read_primary_program_import(scope uuid, importer uuid)
returns jsonb language sql stable security invoker set search_path='' as $$
  select cong_private.read_primary_program_import(scope,importer)
$$;
revoke all on function cong_private.read_primary_program_import(uuid,uuid),public.read_primary_program_import(uuid,uuid) from public,anon,authenticated;
grant execute on function cong_private.read_primary_program_import(uuid,uuid),public.read_primary_program_import(uuid,uuid) to authenticated;
