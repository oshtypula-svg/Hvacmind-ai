-- HVACMind AI — Supabase Storage buckets and policies (Phase 0)
-- Supabase-only: depends on the `storage` schema. Skipped by the local plain-Postgres
-- test harness (backend/supabase/tests/run.sh); verify on a Supabase branch.

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values
  ('attachments', 'attachments', false, 26214400,
     array['image/jpeg', 'image/png', 'image/heic', 'application/pdf']),
  ('documents', 'documents', false, 104857600,
     array['application/pdf'])
on conflict (id) do nothing;

-- attachments/<user_id>/<attachment_id>.<ext> — owner only.
create policy "attachments owner read" on storage.objects for select to authenticated
  using (bucket_id = 'attachments' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "attachments owner insert" on storage.objects for insert to authenticated
  with check (bucket_id = 'attachments' and (storage.foldername(name))[1] = auth.uid()::text);
create policy "attachments owner delete" on storage.objects for delete to authenticated
  using (bucket_id = 'attachments' and (storage.foldername(name))[1] = auth.uid()::text);

-- documents bucket: no end-user policies at all. Only the Worker (service_role) and
-- admins via the Worker's admin endpoints read or write licensed source documents.
