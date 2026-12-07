-- Close reviewer contributions on the finalized history chapter, including
-- replies to earlier threads. Published text, versions and exchanges stay readable.
begin;

create or replace function guide_private.check_final_chapter_review()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is not null and not public.guide_is_admin() and exists (
    select 1 from public.guide_review_threads t
    where t.id = new.thread_id and t.document_id = 'histoire'
  ) then
    raise exception using errcode = '42501',
      message = 'La relecture de ce chapitre est terminée.';
  end if;
  return new;
end;
$$;
revoke all on function guide_private.check_final_chapter_review() from public, anon, authenticated;

-- A thread and its first message are written in the same RPC transaction.
-- Rejecting the first message rolls the new thread back as well.
drop trigger if exists guide_check_final_chapter_review on public.guide_review_messages;
create trigger guide_check_final_chapter_review before insert on public.guide_review_messages
  for each row execute function guide_private.check_final_chapter_review();

commit;
