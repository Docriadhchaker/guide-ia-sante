-- Run only against the disposable database with ci-auth-fixture.sql and all migrations.
begin;

insert into auth.users(id,email,email_confirmed_at,last_sign_in_at,raw_app_meta_data) values
 ('00000000-0000-4000-8000-000000000601','account-admin@example.invalid',now(),now(),'{"provider":"email"}'),
 ('00000000-0000-4000-8000-000000000602','account-second-admin@example.invalid',now(),now(),'{"provider":"email"}'),
 ('00000000-0000-4000-8000-000000000603','account-inactive@example.invalid',now(),'2026-10-10 10:00:00+00','{"provider":"email"}'),
 ('00000000-0000-4000-8000-000000000604','account-contributor@example.invalid',now(),now(),'{"provider":"email"}'),
 ('00000000-0000-4000-8000-000000000605','account-pending@example.invalid',now(),null,'{"provider":"email","providers":["email"]}'),
 ('00000000-0000-4000-8000-000000000606','account-unconfirmed@example.invalid',null,null,'{"provider":"email"}'),
 ('00000000-0000-4000-8000-000000000607','account-other-app@example.invalid',now(),null,'{"provider":"github"}'),
 ('00000000-0000-4000-8000-000000000608','account-revoked@example.invalid',now(),null,'{"provider":"email"}'),
 ('00000000-0000-4000-8000-000000000609','account-mail-sending@example.invalid',now(),null,'{"provider":"email"}'),
 ('00000000-0000-4000-8000-000000000612','account-storage-owner@example.invalid',now(),null,'{"provider":"email"}');

create schema storage;
create table storage.objects(owner_id text);
insert into storage.objects values('00000000-0000-4000-8000-000000000612');

insert into public.guide_members(user_id,role) values
 ('00000000-0000-4000-8000-000000000601','admin'),
 ('00000000-0000-4000-8000-000000000602','admin'),
 ('00000000-0000-4000-8000-000000000603','reviewer'),
 ('00000000-0000-4000-8000-000000000604','reviewer'),
 ('00000000-0000-4000-8000-000000000609','reviewer');
insert into public.guide_audit(actor,action,subject_user) values
 ('00000000-0000-4000-8000-000000000601','grant_reviewer','00000000-0000-4000-8000-000000000603'),
 ('00000000-0000-4000-8000-000000000601','revoke_reviewer','00000000-0000-4000-8000-000000000608');
update public.guide_access_emails set status='sending'
 where user_id='00000000-0000-4000-8000-000000000609';

insert into public.guide_documents(id,kind,source_path) values('account-test','chapter','CHAPTERS/account-test.md');
insert into public.guide_versions(id,document_id,title,markdown,version_number)
 values('00000000-0000-4000-8000-000000000610','account-test','Compte test','Texte de test',1);
insert into public.guide_review_threads(id,document_id,version_id,reviewer_id)
 values('00000000-0000-4000-8000-000000000611','account-test','00000000-0000-4000-8000-000000000610','00000000-0000-4000-8000-000000000604');
insert into public.guide_review_messages(thread_id,author_id,body)
 values('00000000-0000-4000-8000-000000000611','00000000-0000-4000-8000-000000000604','Remarque à préserver.');

set local role anon;
do $$begin
  begin
    perform * from public.guide_list_reviewer_accounts();
    raise exception 'FAIL: anonymous account listing';
  exception when insufficient_privilege then null; end;
  begin
    perform public.guide_delete_reviewer_account('00000000-0000-4000-8000-000000000603');
    raise exception 'FAIL: anonymous deletion';
  exception when insufficient_privilege then null; end;
end;$$;

set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000604',true);
do $$begin
  begin
    perform * from public.guide_list_reviewer_accounts();
    raise exception 'FAIL: reviewer enumerated accounts';
  exception when insufficient_privilege then null; end;
  begin
    perform public.guide_delete_reviewer_account('00000000-0000-4000-8000-000000000603');
    raise exception 'FAIL: reviewer deleted account';
  exception when insufficient_privilege then null; end;
end;$$;

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000601',true);
do $$declare
  rowset jsonb;
  protected_user uuid;
begin
  select jsonb_object_agg(a.email,to_jsonb(a)) into rowset from public.guide_list_reviewer_accounts() a;
  if rowset ? 'account-admin@example.invalid' or rowset ? 'account-second-admin@example.invalid'
     or rowset ? 'account-other-app@example.invalid' then
    raise exception 'FAIL: non-reviewer account exposed';
  end if;
  if rowset->'account-inactive@example.invalid'->>'status' is distinct from 'reviewer'
     or (rowset->'account-inactive@example.invalid'->>'last_sign_in_at')::timestamptz is distinct from timestamptz '2026-10-10 10:00:00+00'
     or rowset->'account-inactive@example.invalid'->>'can_delete' is distinct from 'true'
     or rowset->'account-pending@example.invalid'->>'status' is distinct from 'pending'
     or rowset->'account-unconfirmed@example.invalid'->>'status' is distinct from 'unconfirmed'
     or rowset->'account-revoked@example.invalid'->>'status' is distinct from 'revoked' then
    raise exception 'FAIL: eligibility status or date incorrect';
  end if;
  if rowset->'account-contributor@example.invalid'->>'can_delete' is distinct from 'false'
     or rowset->'account-mail-sending@example.invalid'->>'can_delete' is distinct from 'false'
     or rowset->'account-storage-owner@example.invalid'->>'can_delete' is distinct from 'false' then
    raise exception 'FAIL: protected reviewer appears deletable';
  end if;

  foreach protected_user in array array['00000000-0000-4000-8000-000000000601','00000000-0000-4000-8000-000000000602','00000000-0000-4000-8000-000000000607']::uuid[] loop
    begin
      perform public.guide_delete_reviewer_account(protected_user);
      raise exception 'FAIL: non-reviewer was deleted';
    exception when insufficient_privilege then null; end;
  end loop;
  foreach protected_user in array array['00000000-0000-4000-8000-000000000604','00000000-0000-4000-8000-000000000609','00000000-0000-4000-8000-000000000612']::uuid[] loop
    begin
      perform public.guide_delete_reviewer_account(protected_user);
      raise exception 'FAIL: protected reviewer deleted';
    exception when sqlstate 'PT409' then null; end;
  end loop;

  perform public.guide_delete_reviewer_account('00000000-0000-4000-8000-000000000603');
  perform public.guide_delete_reviewer_account('00000000-0000-4000-8000-000000000605');
  perform public.guide_delete_reviewer_account('00000000-0000-4000-8000-000000000606');
  perform public.guide_delete_reviewer_account('00000000-0000-4000-8000-000000000608');
end;$$;

reset role;
do $$begin
  if exists(select 1 from auth.users where email in('account-inactive@example.invalid','account-pending@example.invalid','account-unconfirmed@example.invalid','account-revoked@example.invalid'))
     or exists(select 1 from public.guide_members where user_id='00000000-0000-4000-8000-000000000603')
     or exists(select 1 from public.guide_access_emails where user_id='00000000-0000-4000-8000-000000000603') then
    raise exception 'FAIL: deleted account relations remain';
  end if;
  if (select count(*) from public.guide_audit where action='delete_reviewer_account')<>4
     or not exists(select 1 from public.guide_audit where action='grant_reviewer' and subject_user='00000000-0000-4000-8000-000000000603')
     or not exists(select 1 from public.guide_audit where action='revoke_reviewer' and subject_user='00000000-0000-4000-8000-000000000608') then
    raise exception 'FAIL: deletion was not audited or prior audit was lost';
  end if;
  if not exists(select 1 from public.guide_members where user_id='00000000-0000-4000-8000-000000000604')
     or not exists(select 1 from public.guide_review_messages where thread_id='00000000-0000-4000-8000-000000000611' and body='Remarque à préserver.')
     or not exists(select 1 from public.guide_access_emails where user_id='00000000-0000-4000-8000-000000000609' and status='sending')
     or not exists(select 1 from auth.users where id='00000000-0000-4000-8000-000000000612') then
    raise exception 'FAIL: a rejected deletion changed access, comments or email';
  end if;
end;$$;

rollback;
select 'Reviewer account tests passed; all temporary data rolled back.' as result;
