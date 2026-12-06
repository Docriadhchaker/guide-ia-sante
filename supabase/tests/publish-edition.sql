-- CI only. Every change is rolled back on the disposable Auth fixture.
begin;

insert into auth.users(id,email,email_confirmed_at) values
 ('00000000-0000-4000-8000-000000000701','edition-admin@example.invalid',now()),
 ('00000000-0000-4000-8000-000000000702','edition-reviewer@example.invalid',now());
insert into public.guide_members(user_id,role) values
 ('00000000-0000-4000-8000-000000000701','admin'),
 ('00000000-0000-4000-8000-000000000702','reviewer');

insert into public.guide_documents(id,kind,source_path,updated_at) values
 ('batch-edition-a','chapter','CHAPTERS/batch-edition-a.md','2026-01-01 00:00:00+00'),
 ('batch-edition-b','chapter','CHAPTERS/batch-edition-b.md','2026-01-01 00:00:00+00'),
 ('batch-edition-c','notice','FRONT_MATTER/batch-edition-c.md','2026-01-01 00:00:00+00');
insert into public.guide_versions(id,document_id,title,markdown,version_number) values
 ('00000000-0000-4000-8000-000000000711','batch-edition-a','Version commentée','Texte initial A.',1),
 ('00000000-0000-4000-8000-000000000712','batch-edition-a','Version prête','Texte corrigé A.',2),
 ('00000000-0000-4000-8000-000000000721','batch-edition-b','Version inchangée','Texte B.',1),
 ('00000000-0000-4000-8000-000000000731','batch-edition-c','Annexe prête','Texte C.',1);
update public.guide_documents set current_version='00000000-0000-4000-8000-000000000712',
 published_version='00000000-0000-4000-8000-000000000711' where id='batch-edition-a';
update public.guide_documents set current_version='00000000-0000-4000-8000-000000000721',
 published_version='00000000-0000-4000-8000-000000000721' where id='batch-edition-b';
update public.guide_documents set current_version='00000000-0000-4000-8000-000000000731' where id='batch-edition-c';

insert into public.guide_review_threads(id,document_id,version_id,reviewer_id)
 values('00000000-0000-4000-8000-000000000741','batch-edition-a','00000000-0000-4000-8000-000000000711','00000000-0000-4000-8000-000000000702');
insert into public.guide_review_messages(thread_id,author_id,body)
 values('00000000-0000-4000-8000-000000000741','00000000-0000-4000-8000-000000000702','Remarque sur le texte initial.');

create function pg_temp.edition_assert(ok boolean, label text) returns void language plpgsql as $$
begin
  if ok is distinct from true then raise exception 'FAIL: %',label; end if;
end;
$$;
create function pg_temp.edition_rejected(payload jsonb, expected_code text) returns void language plpgsql as $$
begin
  perform public.guide_publish_edition(payload);
  raise exception 'FAIL: request accepted (expected %)',expected_code;
exception when others then
  if sqlstate<>expected_code then raise; end if;
end;
$$;

set local role anon;
select pg_temp.edition_rejected('[]','42501');
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000702',true);
select pg_temp.edition_rejected('[]','42501');
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000701',true);

do $$
declare
  snapshot jsonb;
  missing_doc jsonb;
begin
  select jsonb_agg(jsonb_build_object('id',id,'version',current_version,'published',published_version)
           order by id) into snapshot from public.guide_documents;
  missing_doc := snapshot - 2;

  perform pg_temp.edition_rejected(null,'PT400');
  perform pg_temp.edition_rejected('{}','PT400');
  perform pg_temp.edition_rejected('[]','PT400');
  perform pg_temp.edition_rejected(jsonb_set(snapshot,'{2}',snapshot->0),'PT400');
  perform pg_temp.edition_rejected(jsonb_set(snapshot,'{2}',(snapshot->2)-'published'),'PT400');
  perform pg_temp.edition_rejected(jsonb_set(snapshot,'{2,version}','"invalid"'),'PT400');
  perform pg_temp.edition_rejected(missing_doc,'PT409');
  perform pg_temp.edition_rejected(jsonb_set(snapshot,'{2,id}','"unknown"'),'PT409');
  perform pg_temp.edition_rejected(jsonb_set(snapshot,'{2,version}',snapshot->0->'version'),'PT409');
  perform pg_temp.edition_rejected(jsonb_set(snapshot,'{0,version}',snapshot->0->'published'),'PT409');
  perform pg_temp.edition_rejected(jsonb_set(snapshot,'{0,published}','null'),'PT409');

  perform pg_temp.edition_assert(
    (select published_version is null from public.guide_documents where id='batch-edition-c')
      and (select published_version='00000000-0000-4000-8000-000000000711'
           from public.guide_documents where id='batch-edition-a')
      and not exists(select 1 from public.guide_audit where action='release'),
    'rejected requests make no partial changes or release log'
  );

  perform pg_temp.edition_assert(public.guide_publish_edition(snapshot)=2,'exactly two documents activated');
  perform pg_temp.edition_assert(
    (select count(*)=3 from public.guide_documents where published_version=current_version)
      and (select count(*)=4 from public.guide_versions)
      and (select updated_at=timestamptz '2026-01-01 00:00:00+00' from public.guide_documents where id='batch-edition-b')
      and (select count(*)=2 from public.guide_audit where action='release' and actor=auth.uid()),
    'activation uses the existing versions and leaves the unchanged document and its date alone'
  );

  -- Replaying a stale pre-activation snapshot is rejected. A fresh snapshot is a no-op.
  perform pg_temp.edition_rejected(snapshot,'PT409');
  select jsonb_agg(jsonb_build_object('id',id,'version',current_version,'published',published_version))
  into snapshot from public.guide_documents;
  perform pg_temp.edition_assert(public.guide_publish_edition(snapshot)=0,'fresh already-published snapshot is a no-op');
  perform pg_temp.edition_assert((select count(*)=2 from public.guide_audit where action='release'),'no-op adds no audit entries');
end;
$$;

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000702',true);
select pg_temp.edition_assert(
  public.guide_comment_source('00000000-0000-4000-8000-000000000741')->>'title'='Version commentée',
  'previously commented version remains available as comment source'
);
select pg_temp.edition_assert(
  (select count(*)=3 from public.guide_versions)
    and not exists(select 1 from public.guide_versions where id='00000000-0000-4000-8000-000000000711'),
  'reviewer sees exactly the newly published catalogue'
);

reset role;
rollback;
select 'Batch edition tests passed; all temporary data rolled back.' as result;
