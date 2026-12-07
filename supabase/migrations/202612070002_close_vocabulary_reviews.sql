-- Extend the existing review-message trigger to the finalized vocabulary chapter.
begin;

create or replace function guide_private.check_final_chapter_review()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is not null and not public.guide_is_admin() and exists (
    select 1 from public.guide_review_threads t
    where t.id = new.thread_id and t.document_id in ('histoire', 'langage-commun')
  ) then
    raise exception using errcode = '42501',
      message = 'La relecture de ce chapitre est terminée.';
  end if;
  return new;
end;
$$;
revoke all on function guide_private.check_final_chapter_review() from public, anon, authenticated;

commit;
