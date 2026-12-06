-- Install the administrator action. Installation publishes no documents.
begin;

create or replace function public.guide_publish_edition(p_versions jsonb)
returns integer language plpgsql security definer set search_path='' as $$
declare
  document_count bigint;
  activated integer := 0;
  item record;
  uuid_pattern constant text := '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
begin
  if not public.guide_is_admin() then
    raise exception using errcode='42501',message='Administration requise';
  end if;
  if jsonb_typeof(p_versions) is distinct from 'array' or p_versions='[]'::jsonb then
    raise exception using errcode='PT400',message='L’édition doit contenir la liste complète des documents.';
  end if;
  if exists(
    select 1 from jsonb_array_elements(p_versions) as input(entry)
    where jsonb_typeof(entry)<>'object'
      or jsonb_typeof(entry->'id') is distinct from 'string'
      or (entry->>'id') !~ '^[a-z0-9][a-z0-9-]{0,79}$'
      or jsonb_typeof(entry->'version') is distinct from 'string'
      or (entry->>'version') !~* uuid_pattern
      or coalesce(jsonb_typeof(entry->'published'),'') not in ('string','null')
      or (entry->>'published') !~* uuid_pattern
  ) or (
    select count(distinct entry->>'id') from jsonb_array_elements(p_versions) as input(entry)
  )<>jsonb_array_length(p_versions) then
    raise exception using errcode='PT400',message='La liste contient un document ou un identifiant de version invalide ou en double.';
  end if;

  -- Ordinary reads still run. Catalogue writes and SELECT FOR UPDATE/SHARE
  -- wait until the edition is committed, including creation of a new document.
  lock table public.guide_documents in exclusive mode;

  select count(*) into document_count from public.guide_documents;
  if document_count<>jsonb_array_length(p_versions) then
    raise exception using errcode='PT409',message='La liste des documents a changé. Actualisez l’administration avant d’activer l’édition.';
  end if;
  if exists(
    select 1
    from jsonb_to_recordset(p_versions) as expected(id text,version uuid,published uuid)
    left join public.guide_documents d on d.id=expected.id
    left join public.guide_versions v on v.document_id=d.id and v.id=expected.version
    where v.id is null or d.current_version is distinct from expected.version
       or d.published_version is distinct from expected.published
  ) then
    raise exception using errcode='PT409',message='Au moins un document ou une version a changé. Actualisez l’administration avant d’activer l’édition.';
  end if;

  for item in
    select expected.id,expected.version
    from jsonb_to_recordset(p_versions) as expected(id text,version uuid,published uuid)
    where expected.published is distinct from expected.version
    order by expected.id
  loop
    perform public.guide_set_release(item.id,item.version,item.version);
    activated := activated+1;
  end loop;

  return activated;
end;
$$;

revoke all on function public.guide_publish_edition(jsonb) from public,anon,authenticated;
grant execute on function public.guide_publish_edition(jsonb) to authenticated;
notify pgrst,'reload schema';
commit;
