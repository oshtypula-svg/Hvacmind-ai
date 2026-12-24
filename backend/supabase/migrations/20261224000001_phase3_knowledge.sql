-- Phase 3: technical knowledge.
-- * retrieve_document_chunks(): search + the bibliographic fields the Worker needs to
--   build excerpts and citations, in one call (service_role only).
-- * ingest_document_version(): transactional insert of a document version and its chunks,
--   then activation (previous version superseded). Called by the admin ingestion tool.
-- * remove_document(): removes a document's chunks and marks it removed; returns the
--   storage paths the tool must delete. Citations keep their bibliographic snapshot.
-- * Ingestion and removal are written to audit_logs.

create or replace function public.retrieve_document_chunks(
  query_text           text,
  filter_model_numbers text[]  default null,
  match_count          integer default 8
)
returns table (
  chunk_id            uuid,
  document_id         uuid,
  document_version_id uuid,
  manufacturer        text,
  document_title      text,
  document_revision   text,
  page_start          integer,
  page_end            integer,
  section_title       text,
  content             text,
  source_url          text,
  may_quote           boolean,
  score               double precision
)
language sql
stable
security invoker
set search_path = public
as $$
  select
    s.chunk_id, s.document_id, s.document_version_id,
    m.name, d.title, v.revision, c.page_start, c.page_end, c.section_title, c.content, d.source_url,
    exists (
      select 1 from public.document_permissions p
      where p.document_id = d.id and p.permission = 'quote_excerpts'
        and p.granted and (p.expires_at is null or p.expires_at > now())),
    s.score
  from public.search_document_chunks(query_text, null, null, null, filter_model_numbers, match_count) s
  join public.document_chunks c on c.id = s.chunk_id
  join public.technical_documents d on d.id = s.document_id
  join public.document_versions v on v.id = s.document_version_id
  left join public.manufacturers m on m.id = d.manufacturer_id
  order by s.score desc, s.chunk_id;
$$;

revoke all on function public.retrieve_document_chunks(text, text[], integer) from public, anon, authenticated;
grant execute on function public.retrieve_document_chunks(text, text[], integer) to service_role;

-- p: {
--   document_id?: uuid,                       -- existing document → new version of it
--   document?: { manufacturer_id, title, document_type, source_url, applicable_models[] },  -- new document
--   version: { revision, publication_date, storage_path, sha256, byte_size, page_count },
--   chunks: [{ chunk_index, page_start, page_end, section_title, content, model_numbers[], token_count }],
--   actor_id?: uuid
-- }
create or replace function public.ingest_document_version(p jsonb)
returns table (document_id uuid, document_version_id uuid, chunk_count integer, superseded_version_id uuid)
language plpgsql
security invoker
set search_path = public
as $$
declare
  v_doc     uuid := nullif(p->>'document_id', '')::uuid;
  v_version uuid;
  v_prev    uuid;
  v_count   integer;
begin
  if jsonb_typeof(p->'chunks') is distinct from 'array' or jsonb_array_length(p->'chunks') = 0 then
    raise exception 'ingest: no text chunks (scanned PDFs need OCR first)' using errcode = '23514';
  end if;
  if exists (select 1 from public.document_versions where sha256 = p->'version'->>'sha256') then
    raise exception 'ingest: this exact file is already in the library' using errcode = '23505';
  end if;

  if v_doc is null then
    insert into public.technical_documents (manufacturer_id, title, document_type, source_url, applicable_models, status, created_by)
    values (
      nullif(p->'document'->>'manufacturer_id', '')::uuid,
      p->'document'->>'title',
      p->'document'->>'document_type',
      nullif(p->'document'->>'source_url', ''),
      coalesce((select array_agg(public.normalize_model_number(x)) from jsonb_array_elements_text(p->'document'->'applicable_models') x
                where public.normalize_model_number(x) is not null), '{}'),
      'processing',
      nullif(p->>'actor_id', '')::uuid)
    returning id into v_doc;
  else
    select current_version_id into v_prev from public.technical_documents where id = v_doc for update;
    if not found then raise exception 'ingest: document not found' using errcode = 'P0002'; end if;
  end if;

  insert into public.document_versions (document_id, revision, publication_date, storage_path, sha256, byte_size, page_count, status)
  values (
    v_doc,
    nullif(p->'version'->>'revision', ''),
    nullif(p->'version'->>'publication_date', '')::date,
    p->'version'->>'storage_path',
    p->'version'->>'sha256',
    (p->'version'->>'byte_size')::bigint,
    nullif(p->'version'->>'page_count', '')::integer,
    'processing')
  returning id into v_version;

  insert into public.document_chunks (document_version_id, document_id, chunk_index, page_start, page_end, section_title, content, model_numbers, token_count)
  select v_version, v_doc, (c->>'chunk_index')::integer, (c->>'page_start')::integer, (c->>'page_end')::integer,
         nullif(c->>'section_title', ''), c->>'content',
         coalesce((select array_agg(distinct public.normalize_model_number(x)) from jsonb_array_elements_text(c->'model_numbers') x
                   where public.normalize_model_number(x) is not null), '{}'),
         nullif(c->>'token_count', '')::integer
  from jsonb_array_elements(p->'chunks') c;
  get diagnostics v_count = row_count;

  if v_prev is not null then
    update public.document_versions set status = 'superseded' where id = v_prev;
  end if;
  update public.document_versions set status = 'indexed', ingested_at = now() where id = v_version;
  update public.technical_documents set current_version_id = v_version, status = 'active' where id = v_doc;

  insert into public.audit_logs (actor_id, action, target_table, target_id, metadata)
  values (nullif(p->>'actor_id', '')::uuid, 'document.ingest', 'document_versions', v_version,
          jsonb_build_object('document_id', v_doc, 'chunks', v_count, 'superseded', v_prev));

  return query select v_doc, v_version, v_count, v_prev;
end;
$$;

revoke all on function public.ingest_document_version(jsonb) from public, anon, authenticated;
grant execute on function public.ingest_document_version(jsonb) to service_role;

create or replace function public.remove_document(p_document_id uuid, p_actor_id uuid default null, p_reason text default null)
returns table (storage_path text)
language plpgsql
security invoker
set search_path = public
as $$
begin
  if not exists (select 1 from public.technical_documents where id = p_document_id) then
    raise exception 'remove: document not found' using errcode = 'P0002';
  end if;
  delete from public.document_chunks where document_id = p_document_id;
  update public.document_versions set status = 'removed' where document_id = p_document_id;
  update public.technical_documents set status = 'removed', current_version_id = null where id = p_document_id;
  insert into public.audit_logs (actor_id, action, target_table, target_id, metadata)
  values (p_actor_id, 'document.remove', 'technical_documents', p_document_id, jsonb_build_object('reason', p_reason));
  return query select v.storage_path from public.document_versions v where v.document_id = p_document_id;
end;
$$;

revoke all on function public.remove_document(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.remove_document(uuid, uuid, text) to service_role;
