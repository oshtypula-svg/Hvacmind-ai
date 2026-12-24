-- Phase 4: equipment, attachments for analysis, diagnostics.
-- * Attachments are uploaded before the message exists: message_id becomes nullable and a
--   status tracks pending (upload URL issued) → ready (Worker verified type, size, hash).
--   Unlinked attachments are purged after 24 hours by purge_orphan_attachments().
-- * usage_snapshot() also returns today's image/PDF analyses for the plan limit.

alter table public.message_attachments alter column message_id drop not null;
alter table public.message_attachments
  add column status text not null default 'pending' check (status in ('pending', 'ready'));
create index message_attachments_user_idx on public.message_attachments (user_id, created_at desc);

drop function if exists public.usage_snapshot(uuid);
create function public.usage_snapshot(p_user_id uuid)
returns table (
  daily_chat_requests     bigint,
  monthly_output_tokens   bigint,
  global_spend_today_usd  numeric,
  daily_image_analyses    bigint
)
language sql
stable
security invoker
set search_path = public
as $$
  select
    (select count(*) from public.usage_events
      where user_id = p_user_id and event_type = 'chat'
        and created_at >= date_trunc('day', now() at time zone 'utc') at time zone 'utc'),
    (select coalesce(sum(output_tokens), 0) from public.usage_events
      where user_id = p_user_id
        and created_at >= date_trunc('month', now() at time zone 'utc') at time zone 'utc'),
    (select coalesce(sum(estimated_cost_usd), 0) from public.usage_events
      where created_at >= date_trunc('day', now() at time zone 'utc') at time zone 'utc'),
    (select coalesce(sum(image_count), 0) from public.usage_events
      where user_id = p_user_id and event_type in ('image_analysis', 'pdf_analysis')
        and created_at >= date_trunc('day', now() at time zone 'utc') at time zone 'utc');
$$;
revoke all on function public.usage_snapshot(uuid) from public, anon, authenticated;
grant execute on function public.usage_snapshot(uuid) to service_role;

create or replace function public.purge_orphan_attachments(p_older_than interval default interval '24 hours')
returns table (storage_path text)
language sql
security invoker
set search_path = public
as $$
  delete from public.message_attachments
   where message_id is null and created_at < now() - p_older_than
  returning storage_path;
$$;
revoke all on function public.purge_orphan_attachments(interval) from public, anon, authenticated;
grant execute on function public.purge_orphan_attachments(interval) to service_role;
