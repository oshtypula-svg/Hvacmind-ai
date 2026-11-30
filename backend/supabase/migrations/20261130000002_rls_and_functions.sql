-- HVACMind AI — row-level security, privileges and server functions (Phase 0)
--
-- Model:
--   anon           : no table access at all.
--   authenticated  : end users. Can only see/modify their own private rows.
--                    Read-only access to the public catalogue (manufacturers,
--                    models, active+permitted document metadata, verified fault codes).
--   reviewer/admin : profiles.app_role, checked by is_reviewer()/is_admin().
--   service_role   : the Cloudflare Worker. Bypasses RLS. The ONLY writer of
--                    assistant messages, citations, usage, subscriptions, audit logs.

-- ---------------------------------------------------------------------------
-- Role helpers
-- ---------------------------------------------------------------------------

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.profiles where id = auth.uid() and app_role = 'admin');
$$;

create or replace function public.is_reviewer()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.profiles where id = auth.uid() and app_role in ('reviewer', 'admin'));
$$;

-- Users may edit their profile but never their own app_role.
create or replace function public.guard_profile_role()
returns trigger
language plpgsql
as $$
begin
  if new.app_role is distinct from old.app_role
     and current_user not in ('service_role', 'postgres', 'supabase_admin')
     and not public.is_admin() then
    raise exception 'app_role can only be changed by an administrator'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

create trigger profiles_guard_role
  before update on public.profiles
  for each row execute function public.guard_profile_role();

-- Keep conversations.last_message_at current.
create or replace function public.touch_conversation()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.conversations
     set last_message_at = greatest(last_message_at, new.created_at)
   where id = new.conversation_id;
  return new;
end;
$$;

create trigger messages_touch_conversation
  after insert on public.messages
  for each row execute function public.touch_conversation();

-- ---------------------------------------------------------------------------
-- Privileges (explicit, so we don't depend on platform defaults)
-- ---------------------------------------------------------------------------

revoke all on all tables in schema public from anon;
revoke all on all tables in schema public from authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant all on all tables in schema public to service_role;

-- ---------------------------------------------------------------------------
-- Enable RLS everywhere
-- ---------------------------------------------------------------------------

do $$
declare t record;
begin
  for t in select tablename from pg_tables where schemaname = 'public'
  loop
    execute format('alter table public.%I enable row level security', t.tablename);
    execute format('alter table public.%I force row level security', t.tablename);
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- Users
-- ---------------------------------------------------------------------------

create policy profiles_select on public.profiles for select to authenticated
  using (id = auth.uid() or public.is_admin());
create policy profiles_update on public.profiles for update to authenticated
  using (id = auth.uid() or public.is_admin())
  with check (id = auth.uid() or public.is_admin());

create policy prefs_select on public.user_preferences for select to authenticated
  using (user_id = auth.uid());
create policy prefs_insert on public.user_preferences for insert to authenticated
  with check (user_id = auth.uid());
create policy prefs_update on public.user_preferences for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

-- ---------------------------------------------------------------------------
-- Public catalogue (read) / admin (write)
-- ---------------------------------------------------------------------------

create policy manufacturers_read on public.manufacturers for select to authenticated using (true);
create policy manufacturers_admin on public.manufacturers for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

create policy models_read on public.equipment_models for select to authenticated using (true);
create policy models_admin on public.equipment_models for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

create policy documents_read on public.technical_documents for select to authenticated
  using ((status = 'active' and license_status = 'permitted') or public.is_admin());
create policy documents_admin on public.technical_documents for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- Raw document text is never read directly by clients; retrieval goes through the Worker.
create policy versions_admin on public.document_versions for all to authenticated
  using (public.is_admin()) with check (public.is_admin());
create policy chunks_admin on public.document_chunks for all to authenticated
  using (public.is_admin()) with check (public.is_admin());
create policy doc_permissions_admin on public.document_permissions for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

create policy fault_codes_read on public.fault_codes for select to authenticated
  using (verified or public.is_admin());
create policy fault_codes_admin on public.fault_codes for all to authenticated
  using (public.is_admin()) with check (public.is_admin());

-- ---------------------------------------------------------------------------
-- Private user data: owner only
-- ---------------------------------------------------------------------------

create policy equipment_owner on public.user_equipment for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

create policy diag_sessions_owner on public.diagnostic_sessions for all to authenticated
  using (user_id = auth.uid())
  with check (
    user_id = auth.uid()
    and (user_equipment_id is null or exists (
          select 1 from public.user_equipment e where e.id = user_equipment_id and e.user_id = auth.uid())));

create policy diag_steps_owner on public.diagnostic_steps for all to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid() and exists (
    select 1 from public.diagnostic_sessions s where s.id = session_id and s.user_id = auth.uid()));

create policy diag_measurements_owner on public.diagnostic_measurements for all to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid() and exists (
    select 1 from public.diagnostic_sessions s where s.id = session_id and s.user_id = auth.uid()));

create policy conversations_owner on public.conversations for all to authenticated
  using (user_id = auth.uid())
  with check (
    user_id = auth.uid()
    and (user_equipment_id is null or exists (
          select 1 from public.user_equipment e where e.id = user_equipment_id and e.user_id = auth.uid()))
    and (diagnostic_session_id is null or exists (
          select 1 from public.diagnostic_sessions s where s.id = diagnostic_session_id and s.user_id = auth.uid())));

-- Users read and delete their messages and may insert *user* messages into their own
-- conversations. Assistant messages are written only by the Worker (service_role).
-- Messages are immutable for users: "edit" creates a new message (replaces_message_id).
create policy messages_select on public.messages for select to authenticated
  using (user_id = auth.uid());
create policy messages_insert on public.messages for insert to authenticated
  with check (
    user_id = auth.uid() and role = 'user'
    and exists (select 1 from public.conversations c where c.id = conversation_id and c.user_id = auth.uid()));
create policy messages_delete on public.messages for delete to authenticated
  using (user_id = auth.uid());

create policy attachments_select on public.message_attachments for select to authenticated
  using (user_id = auth.uid());
create policy attachments_insert on public.message_attachments for insert to authenticated
  with check (
    user_id = auth.uid()
    and storage_path like auth.uid()::text || '/%'
    and exists (select 1 from public.messages m where m.id = message_id and m.user_id = auth.uid()));
create policy attachments_delete on public.message_attachments for delete to authenticated
  using (user_id = auth.uid());

create policy citations_select on public.citations for select to authenticated
  using (user_id = auth.uid());

create policy feedback_owner on public.response_feedback for all to authenticated
  using (user_id = auth.uid())
  with check (user_id = auth.uid() and exists (
    select 1 from public.messages m where m.id = message_id and m.user_id = auth.uid()));

-- ---------------------------------------------------------------------------
-- Repair cases (consent-based contribution + reviewer workflow)
-- ---------------------------------------------------------------------------

create policy repair_cases_insert on public.repair_cases for insert to authenticated
  with check (submitted_by = auth.uid() and status = 'submitted');
create policy repair_cases_select on public.repair_cases for select to authenticated
  using (submitted_by = auth.uid() or public.is_reviewer());
create policy repair_cases_review on public.repair_cases for update to authenticated
  using (public.is_reviewer()) with check (public.is_reviewer());

create policy repair_reviews_select on public.repair_case_reviews for select to authenticated
  using (public.is_reviewer());
create policy repair_reviews_insert on public.repair_case_reviews for insert to authenticated
  with check (public.is_reviewer() and reviewer_id = auth.uid());

-- ---------------------------------------------------------------------------
-- Billing / usage / config / audit: read-own or admin-read; writes via service_role
-- ---------------------------------------------------------------------------

create policy subscriptions_select on public.subscriptions for select to authenticated
  using (user_id = auth.uid() or public.is_admin());
create policy plan_limits_read on public.plan_limits for select to authenticated using (true);
create policy plan_limits_admin on public.plan_limits for update to authenticated
  using (public.is_admin()) with check (public.is_admin());
create policy usage_select on public.usage_events for select to authenticated
  using (user_id = auth.uid() or public.is_admin());
create policy provider_config_admin on public.ai_provider_configurations for all to authenticated
  using (public.is_admin()) with check (public.is_admin());
create policy audit_admin_read on public.audit_logs for select to authenticated
  using (public.is_admin());

-- ---------------------------------------------------------------------------
-- Hybrid retrieval (service_role only)
--
-- Reciprocal-rank fusion of:
--   * PostgreSQL full-text rank   (websearch_to_tsquery)
--   * pgvector cosine similarity  (when an embedding is supplied)
--   * exact normalized model-number match (chunk.model_numbers or document.applicable_models)
-- Only chunks of the CURRENT version of ACTIVE documents whose license_status is
-- 'permitted' AND that hold an unexpired 'internal_retrieval' grant are eligible.
-- ---------------------------------------------------------------------------

create or replace function public.search_document_chunks(
  query_text              text,
  query_embedding         vector(1536) default null,
  filter_manufacturer_ids uuid[]       default null,
  filter_document_types   text[]       default null,
  filter_model_numbers    text[]       default null,
  match_count             integer      default 8,
  rrf_k                   integer      default 60
)
returns table (
  chunk_id            uuid,
  document_id         uuid,
  document_version_id uuid,
  score               double precision,
  fts_rank            bigint,
  vector_rank         bigint,
  model_match         boolean
)
language sql
stable
set search_path = public
as $$
  with params as (
    select
      websearch_to_tsquery('english', coalesce(query_text, '')) as q,
      (select array_agg(n) from (
         select public.normalize_model_number(m) as n from unnest(filter_model_numbers) m
       ) s where n is not null) as models,
      least(greatest(match_count, 1), 50) as n_out
  ),
  eligible as (
    select c.id, c.document_id, c.document_version_id, c.content_tsv, c.embedding,
           c.model_numbers, d.applicable_models
    from public.document_chunks c
    join public.technical_documents d on d.id = c.document_id
    where d.status = 'active'
      and d.license_status = 'permitted'
      and c.document_version_id = d.current_version_id
      and exists (
        select 1 from public.document_permissions p
        where p.document_id = d.id and p.permission = 'internal_retrieval'
          and p.granted and (p.expires_at is null or p.expires_at > now()))
      and (filter_manufacturer_ids is null or d.manufacturer_id = any (filter_manufacturer_ids))
      and (filter_document_types is null or d.document_type = any (filter_document_types))
  ),
  fts as (
    select e.id, row_number() over (order by ts_rank_cd(e.content_tsv, p.q) desc, e.id) as r
    from eligible e, params p
    where e.content_tsv @@ p.q
    order by r
    limit (select n_out * 4 from params)
  ),
  vec as (
    select e.id, row_number() over (order by e.embedding <=> query_embedding, e.id) as r
    from eligible e
    where query_embedding is not null and e.embedding is not null
    order by r
    limit (select n_out * 4 from params)
  ),
  model_hits as (
    select e.id
    from eligible e, params p
    where p.models is not null
      and (e.model_numbers && p.models or e.applicable_models && p.models)
  ),
  candidates as (
    select id from fts union select id from vec union select id from model_hits
  )
  select
    e.id, e.document_id, e.document_version_id,
    coalesce(1.0 / (rrf_k + f.r), 0)
      + coalesce(1.0 / (rrf_k + v.r), 0)
      + case when mh.id is not null then 1.0 / rrf_k else 0 end as score,
    f.r, v.r, mh.id is not null
  from candidates c
  join eligible e on e.id = c.id
  left join fts f on f.id = c.id
  left join vec v on v.id = c.id
  left join model_hits mh on mh.id = c.id
  order by score desc, e.id
  limit (select n_out from params);
$$;

revoke all on function public.search_document_chunks(text, vector, uuid[], text[], text[], integer, integer) from public, anon, authenticated;
grant execute on function public.search_document_chunks(text, vector, uuid[], text[], text[], integer, integer) to service_role;

-- ---------------------------------------------------------------------------
-- Retention: purge conversations older than each user's retention setting.
-- Schedule daily with pg_cron (Supabase) once deployed — see SECURITY.md.
-- ---------------------------------------------------------------------------

create or replace function public.purge_expired_conversations()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare deleted integer;
begin
  delete from public.conversations c
   using public.user_preferences p
   where p.user_id = c.user_id
     and p.conversation_retention_days is not null
     and c.is_saved = false
     and c.last_message_at < now() - make_interval(days => p.conversation_retention_days);
  get diagnostics deleted = row_count;
  return deleted;
end;
$$;

revoke all on function public.purge_expired_conversations() from public, anon, authenticated;
grant execute on function public.purge_expired_conversations() to service_role;

revoke all on function public.handle_new_user() from public, anon, authenticated;
