-- Account management for the dedicated guide project. Installation changes no accounts.
begin;

create or replace view guide_private.reviewer_accounts as
select u.id as user_id, u.email::text,
       case
         when m.role='reviewer' then 'reviewer'
         when a.known_reviewer then 'revoked'
         when u.email_confirmed_at is null then 'unconfirmed'
         else 'pending'
       end as status,
       u.last_sign_in_at
from auth.users u
left join public.guide_members m on m.user_id=u.id
cross join lateral (
  select exists(
    select 1 from public.guide_audit h
    where h.subject_user=u.id and h.action in ('grant_reviewer','revoke_reviewer')
  ) as known_reviewer
) a
where m.role is distinct from 'admin'
  and u.deleted_at is null
  and u.email is not null and btrim(u.email)<>''
  and (
    m.role='reviewer' or a.known_reviewer or
    -- Auth provider metadata is server-maintained. Leave other account types alone.
    (u.raw_app_meta_data->>'provider'='email' and (
      not (u.raw_app_meta_data ? 'providers') or u.raw_app_meta_data->'providers'='["email"]'::jsonb
    ))
  );

revoke all on guide_private.reviewer_accounts from public, anon, authenticated;

create or replace function guide_private.reviewer_delete_block_reason(p_user uuid)
returns text language plpgsql stable security definer set search_path='' as $$
begin
  if exists(select 1 from public.guide_review_threads t where t.reviewer_id=p_user)
     or exists(select 1 from public.guide_review_messages m where m.author_id=p_user)
     or exists(select 1 from public.guide_versions v where v.created_by=p_user)
     or exists(select 1 from public.guide_audit a where a.actor=p_user) then
    return 'Ce compte est lié à des remarques ou à l’historique du guide. Vous pouvez retirer son accès.';
  end if;

  if exists(select 1 from public.guide_access_emails e where e.user_id=p_user and e.status='sending') then
    return 'Un e-mail d’accès est en cours d’envoi. Actualisez la liste après le traitement.';
  end if;

  if to_regclass('storage.objects') is not null then
    if exists(
      select 1 from storage.objects o
      where to_jsonb(o)->>'owner_id'=p_user::text or to_jsonb(o)->>'owner'=p_user::text
    ) then
      return 'Ce compte possède des fichiers stockés. Vérifiez leur propriétaire avant de supprimer le compte.';
    end if;
  end if;

  return null;
end;
$$;

revoke all on function guide_private.reviewer_delete_block_reason(uuid) from public, anon, authenticated;

create or replace function public.guide_list_reviewer_accounts()
returns table(user_id uuid,email text,status text,last_sign_in_at timestamptz,can_delete boolean,delete_block_reason text)
language plpgsql stable security definer set search_path='' as $$
begin
  if not public.guide_is_admin() then
    raise exception using errcode='42501',message='Administration requise';
  end if;

  return query
  select a.user_id,a.email,a.status,a.last_sign_in_at,b.reason is null,b.reason
  from guide_private.reviewer_accounts a
  cross join lateral (select guide_private.reviewer_delete_block_reason(a.user_id) as reason) b
  order by a.last_sign_in_at asc nulls first,a.email,a.user_id;
end;
$$;

create or replace function public.guide_delete_reviewer_account(p_user uuid)
returns void language plpgsql security definer set search_path='' as $$
declare
  actor_id uuid := auth.uid();
  block_reason text;
begin
  if not public.guide_is_admin() then
    raise exception using errcode='42501',message='Administration requise';
  end if;
  if p_user is null or p_user=actor_id then
    raise exception using errcode='42501',message='Le compte administrateur ne peut pas être supprimé.';
  end if;

  -- Lock the Auth row before checking history. Foreign-key inserts for this
  -- reviewer (including new remarks) cannot slip between the check and deletion.
  perform 1 from auth.users u where u.id=p_user for update;
  if not found then
    raise exception using errcode='PT404',message='Compte introuvable. Actualisez la liste.';
  end if;
  perform 1 from public.guide_members m where m.user_id=p_user for update;
  if not exists(select 1 from guide_private.reviewer_accounts a where a.user_id=p_user) then
    raise exception using errcode='42501',message='Ce compte ne peut pas être supprimé depuis le guide.';
  end if;

  -- Serialize deletion with any notification job already claimed by the mailer.
  perform 1 from public.guide_access_emails e where e.user_id=p_user for update;
  block_reason := guide_private.reviewer_delete_block_reason(p_user);
  if block_reason is not null then
    raise exception using errcode='PT409',message=block_reason;
  end if;

  begin
    -- The Auth foreign keys remove access, session rows, and account-specific
    -- activation jobs. The target's past audit entries retain their subject UUID.
    delete from auth.users where id=p_user;
  exception when foreign_key_violation then
    raise exception using errcode='PT409',message='Ce compte a encore des données liées. Vous pouvez retirer son accès.';
  end;
  insert into public.guide_audit(actor,action,subject_user)
    values(actor_id,'delete_reviewer_account',p_user);
end;
$$;

revoke all on function public.guide_list_reviewer_accounts(),public.guide_delete_reviewer_account(uuid)
  from public, anon, authenticated;
grant execute on function public.guide_list_reviewer_accounts(),public.guide_delete_reviewer_account(uuid)
  to authenticated;
notify pgrst,'reload schema';
commit;
