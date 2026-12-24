-- HVACMind AI — database permission & retrieval tests.
-- Run via backend/supabase/tests/run.sh (fresh throwaway database each time).
-- Every block raises on failure; psql runs with ON_ERROR_STOP=1.
-- All data below is synthetic TEST data, not real manufacturer documentation.

\set QUIET on
\set ON_ERROR_STOP 1

-- Assertion helpers --------------------------------------------------------
create or replace function pg_temp.expect_denied(stmt text, label text) returns void
language plpgsql as $$
begin
  begin
    execute stmt;
  exception
    when insufficient_privilege or check_violation or raise_exception or unique_violation then
      raise notice 'PASS  %', label;
      return;
    when others then
      if sqlerrm like '%row-level security%' then
        raise notice 'PASS  %', label;
        return;
      end if;
      raise;
  end;
  raise exception 'FAIL  % (statement was allowed)', label;
end;
$$;

create or replace function pg_temp.expect_eq(actual bigint, expected bigint, label text) returns void
language plpgsql as $$
begin
  if actual is distinct from expected then
    raise exception 'FAIL  % (expected %, got %)', label, expected, actual;
  end if;
  raise notice 'PASS  %', label;
end;
$$;
grant execute on all functions in schema pg_temp to public;

-- Fixtures (as superuser) ---------------------------------------------------
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-00000000000a', 'a@test.invalid'),
  ('00000000-0000-0000-0000-00000000000b', 'b@test.invalid'),
  ('00000000-0000-0000-0000-0000000000ad', 'admin@test.invalid');
update public.profiles set app_role = 'admin' where id = '00000000-0000-0000-0000-0000000000ad';

select pg_temp.expect_eq((select count(*) from public.profiles), 3, 'profile auto-created for each auth user');
select pg_temp.expect_eq((select count(*) from public.user_preferences where unit_system = 'imperial'), 3, 'preferences default to imperial');

insert into public.conversations (id, user_id, title) values
  ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-00000000000b', 'B private');
insert into public.user_equipment (id, user_id, model_number) values
  ('20000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-00000000000b', 'TESTMODEL-B');

-- Synthetic knowledge base: one permitted doc, one unknown-license doc.
insert into public.manufacturers (id, name, slug) values
  ('30000000-0000-0000-0000-000000000001', 'Test Manufacturer', 'test-manufacturer');
insert into public.technical_documents (id, manufacturer_id, title, document_type, status, license_status, applicable_models) values
  ('40000000-0000-0000-0000-000000000001', '30000000-0000-0000-0000-000000000001', 'TEST Furnace Service Manual', 'service_manual', 'active', 'permitted', '{}'),
  ('40000000-0000-0000-0000-000000000002', '30000000-0000-0000-0000-000000000001', 'TEST Unlicensed Manual', 'service_manual', 'active', 'unknown', '{}');
insert into public.document_versions (id, document_id, revision, storage_path, sha256, byte_size, status) values
  ('50000000-0000-0000-0000-000000000001', '40000000-0000-0000-0000-000000000001', 'Rev A', 'documents/t1.pdf', repeat('a', 64), 1000, 'indexed'),
  ('50000000-0000-0000-0000-000000000002', '40000000-0000-0000-0000-000000000002', 'Rev A', 'documents/t2.pdf', repeat('b', 64), 1000, 'indexed');
update public.technical_documents set current_version_id = '50000000-0000-0000-0000-000000000001' where id = '40000000-0000-0000-0000-000000000001';
update public.technical_documents set current_version_id = '50000000-0000-0000-0000-000000000002' where id = '40000000-0000-0000-0000-000000000002';
insert into public.document_permissions (document_id, permission, granted, basis) values
  ('40000000-0000-0000-0000-000000000001', 'internal_retrieval', true, 'TEST fixture'),
  ('40000000-0000-0000-0000-000000000002', 'internal_retrieval', true, 'TEST fixture');

insert into public.document_chunks (document_version_id, document_id, chunk_index, page_start, page_end, section_title, content, model_numbers, embedding) values
  ('50000000-0000-0000-0000-000000000001', '40000000-0000-0000-0000-000000000001', 0, 12, 12, 'Pressure switch',
   'If the inducer runs but the pressure switch does not close, check the hose and port for blockage.',
   array['TST80UH070'], array_fill(0.1::real, array[1536])::vector),
  ('50000000-0000-0000-0000-000000000001', '40000000-0000-0000-0000-000000000001', 1, 13, 13, 'Flame sensor',
   'A weak flame signal can be caused by a contaminated flame sensor or poor ground.',
   array[]::text[], array_fill(-0.1::real, array[1536])::vector),
  ('50000000-0000-0000-0000-000000000002', '40000000-0000-0000-0000-000000000002', 0, 1, 1, 'Pressure switch',
   'Unlicensed pressure switch content that must never be retrieved.',
   array['TST80UH070'], null);

select pg_temp.expect_denied(
  $$insert into public.document_versions (document_id, storage_path, sha256, byte_size)
    values ('40000000-0000-0000-0000-000000000001', 'documents/dup.pdf', repeat('a', 64), 1)$$,
  'duplicate document (same sha256) rejected');

-- anon -------------------------------------------------------------------------
set role anon;
select pg_temp.expect_denied('select * from public.conversations', 'anon cannot read conversations');
select pg_temp.expect_denied('select * from public.manufacturers', 'anon cannot read catalogue');
reset role;

-- User A -----------------------------------------------------------------------
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
set role authenticated;

insert into public.conversations (id, user_id, title) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000a', 'A furnace');
insert into public.messages (conversation_id, user_id, role, content) values
  ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000a', 'user', 'Inducer runs, no ignition');

select pg_temp.expect_eq((select count(*) from public.conversations), 1, 'A sees only own conversations');
select pg_temp.expect_eq((select count(*) from public.conversations where user_id = '00000000-0000-0000-0000-00000000000b'), 0, 'A cannot see B conversation');
select pg_temp.expect_eq((select count(*) from public.user_equipment), 0, 'A cannot see B equipment');

select pg_temp.expect_denied(
  $$insert into public.messages (conversation_id, user_id, role, content)
    values ('10000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-00000000000a', 'user', 'x')$$,
  'A cannot post into B conversation');
select pg_temp.expect_denied(
  $$insert into public.messages (conversation_id, user_id, role, content)
    values ('10000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000a', 'assistant', 'fake')$$,
  'A cannot forge assistant messages');
select pg_temp.expect_denied(
  $$insert into public.conversations (user_id, title) values ('00000000-0000-0000-0000-00000000000b', 'spoof')$$,
  'A cannot create a conversation owned by B');
select pg_temp.expect_denied(
  $$insert into public.conversations (user_id, user_equipment_id)
    values ('00000000-0000-0000-0000-00000000000a', '20000000-0000-0000-0000-00000000000b')$$,
  'A cannot link B equipment');
select pg_temp.expect_denied(
  $$update public.profiles set app_role = 'admin' where id = '00000000-0000-0000-0000-00000000000a'$$,
  'A cannot promote self to admin');
select pg_temp.expect_denied(
  $$insert into public.message_attachments (message_id, user_id, kind, storage_path, mime_type, byte_size)
    select id, user_id, 'image', '00000000-0000-0000-0000-00000000000b/x.jpg', 'image/jpeg', 10 from public.messages limit 1$$,
  'A cannot point an attachment at B storage folder');
select pg_temp.expect_denied(
  $$insert into public.citations (message_id, user_id, ordinal, document_title)
    select id, user_id, 1, 'Invented manual' from public.messages limit 1$$,
  'A cannot write citations (backend only)');
select pg_temp.expect_denied(
  $$insert into public.usage_events (user_id, request_id, event_type) values ('00000000-0000-0000-0000-00000000000a', 'r', 'chat')$$,
  'A cannot write usage events');
select pg_temp.expect_denied(
  $$insert into public.subscriptions (user_id, plan, status, product_id, original_transaction_id, environment)
    values ('00000000-0000-0000-0000-00000000000a', 'pro', 'active', 'p', 't', 'sandbox')$$,
  'A cannot grant self a subscription');
select pg_temp.expect_eq((select count(*) from public.document_chunks), 0, 'A cannot read raw document chunks');
select pg_temp.expect_eq((select count(*) from public.technical_documents), 1, 'A sees only active+permitted document metadata');
select pg_temp.expect_eq((select count(*) from public.ai_provider_configurations), 0, 'A cannot read provider config');
select pg_temp.expect_denied(
  $$select * from public.search_document_chunks('pressure switch')$$,
  'A cannot call retrieval function directly');

update public.profiles set display_name = 'Tech A' where id = '00000000-0000-0000-0000-00000000000a';
select pg_temp.expect_eq((select count(*) from public.profiles where display_name = 'Tech A'), 1, 'A can edit own display name');

insert into public.response_feedback (message_id, user_id, rating, reason)
  select id, user_id, 1, 'helpful' from public.messages limit 1;
select pg_temp.expect_eq((select count(*) from public.response_feedback), 1, 'A can leave feedback on own message');

reset role;

-- Admin --------------------------------------------------------------------------
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ad', false);
set role authenticated;
select pg_temp.expect_eq((select count(*) from public.document_chunks), 3, 'admin can read chunks');
select pg_temp.expect_eq((select count(*) from public.conversations), 0, 'admin cannot read user conversations via RLS');
reset role;

-- Service role: hybrid retrieval ------------------------------------------------
set role service_role;
select pg_temp.expect_eq(
  (select count(*) from public.search_document_chunks('pressure switch')), 1,
  'FTS returns only licensed chunk');
select pg_temp.expect_eq(
  (select count(*) from public.search_document_chunks('pressure switch')
     where document_id = '40000000-0000-0000-0000-000000000002'), 0,
  'unknown-license document never retrieved');
select pg_temp.expect_eq(
  (select count(*) from public.search_document_chunks('zzzz', null, null, null, array['tst80-uh070'])), 1,
  'exact model-number match (normalized) finds chunk');
select pg_temp.expect_eq(
  (select count(*) from (
     select chunk_id from public.search_document_chunks(
       'flame', array_fill(-0.1::real, array[1536])::vector) limit 1) s
   join public.document_chunks c on c.id = s.chunk_id where c.chunk_index = 1), 1,
  'vector + FTS fusion ranks flame-sensor chunk first');
select pg_temp.expect_eq(
  (select count(*) from public.search_document_chunks('pressure switch', null, null, array['wiring_diagram'])), 0,
  'document-type filter applied');
reset role;

-- Account deletion & retention --------------------------------------------------
insert into public.usage_events (user_id, request_id, event_type, input_tokens)
  values ('00000000-0000-0000-0000-00000000000a', 'req-1', 'chat', 10);
delete from auth.users where id = '00000000-0000-0000-0000-00000000000a';
select pg_temp.expect_eq((select count(*) from public.conversations where user_id = '00000000-0000-0000-0000-00000000000a'), 0, 'account deletion removes conversations');
select pg_temp.expect_eq((select count(*) from public.messages), 0, 'account deletion removes messages');
select pg_temp.expect_eq((select count(*) from public.usage_events where user_id is null), 1, 'usage cost history kept without user id');

update public.user_preferences set conversation_retention_days = 30 where user_id = '00000000-0000-0000-0000-00000000000b';
update public.conversations set last_message_at = now() - interval '45 days' where user_id = '00000000-0000-0000-0000-00000000000b';
select pg_temp.expect_eq(public.purge_expired_conversations(), 1, 'retention purge deletes expired conversation');

-- Phase 2: usage snapshot is backend-only ------------------------------------
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000b', false);
set role authenticated;
select pg_temp.expect_denied($$select * from public.usage_snapshot('00000000-0000-0000-0000-00000000000b')$$, 'users cannot call usage_snapshot');
update public.ai_provider_configurations set enabled = false;  -- RLS: affects no rows
reset role;
set role service_role;
select pg_temp.expect_eq((select count(*) from public.ai_provider_configurations where not enabled), 0, 'users cannot change provider configuration');
insert into public.usage_events (user_id, request_id, event_type, output_tokens, estimated_cost_usd)
  values ('00000000-0000-0000-0000-00000000000b', 'req-snap-1', 'chat', 120, 0.25),
         ('00000000-0000-0000-0000-00000000000b', 'req-snap-2', 'chat', 80, 0.50);
select pg_temp.expect_eq((select daily_chat_requests from public.usage_snapshot('00000000-0000-0000-0000-00000000000b')), 2, 'usage_snapshot counts today''s chat requests');
select pg_temp.expect_eq((select monthly_output_tokens from public.usage_snapshot('00000000-0000-0000-0000-00000000000b')), 200, 'usage_snapshot sums monthly output tokens');
select pg_temp.expect_eq((select (global_spend_today_usd * 100)::bigint from public.usage_snapshot('00000000-0000-0000-0000-00000000000b')), 75, 'usage_snapshot sums global spend today');
select pg_temp.expect_eq((select count(*) from public.ai_provider_configurations where secret_name is not null and secret_name !~ '^[A-Z][A-Z0-9_]{2,63}$'), 0, 'provider config stores secret names only');
reset role;

-- Phase 3: ingestion, retrieval and removal (synthetic TEST documents) -------------
set role service_role;
insert into public.manufacturers (id, name, slug) values
  ('30000000-0000-0000-0000-000000000003', 'TEST Manufacturer Three', 'test-manufacturer-three');

create temp table ing as
select * from public.ingest_document_version(jsonb_build_object(
  'document', jsonb_build_object('manufacturer_id', '30000000-0000-0000-0000-000000000003',
    'title', 'TEST Heat Pump Installation Instructions', 'document_type', 'installation_manual',
    'applicable_models', jsonb_build_array('tst-hp024')),
  'version', jsonb_build_object('revision', 'TEST Rev 1', 'storage_path', 'test/hp-r1.pdf',
    'sha256', repeat('c', 64), 'byte_size', 2000, 'page_count', 3),
  'chunks', jsonb_build_array(
    jsonb_build_object('chunk_index', 0, 'page_start', 1, 'page_end', 1, 'section_title', 'CLEARANCES',
      'content', 'TEST clearance text: keep the outdoor coil clear of obstructions.', 'model_numbers', jsonb_build_array('TST-HP024')),
    jsonb_build_object('chunk_index', 1, 'page_start', 3, 'page_end', 3, 'section_title', 'DEFROST BOARD',
      'content', 'TEST defrost board jumper text for synthetic evaluation only.', 'model_numbers', jsonb_build_array()))));
grant select on ing to public;
select pg_temp.expect_eq((select chunk_count from ing), 2, 'ingest stores every chunk');
select pg_temp.expect_eq((select count(*) from public.technical_documents d join ing on d.id = ing.document_id
  where d.status = 'active' and d.current_version_id = ing.document_version_id), 1, 'ingest activates the new version');
select pg_temp.expect_eq((select count(*) from public.document_chunks c join ing on c.document_id = ing.document_id
  where c.model_numbers = array['TSTHP024']), 1, 'ingest normalizes chunk model numbers');
select pg_temp.expect_eq((select count(*) from public.audit_logs where action = 'document.ingest'), 1, 'ingest is audit-logged');
select pg_temp.expect_denied($q$select * from public.ingest_document_version(jsonb_build_object(
  'document_id', (select document_id from ing),
  'version', jsonb_build_object('storage_path', 'x', 'sha256', repeat('c', 64), 'byte_size', 1),
  'chunks', jsonb_build_array(jsonb_build_object('chunk_index', 0, 'page_start', 1, 'page_end', 1, 'content', 'x'))))$q$,
  'ingest rejects a file already in the library');
select pg_temp.expect_denied($q$select * from public.ingest_document_version(jsonb_build_object(
  'document_id', (select document_id from ing),
  'version', jsonb_build_object('storage_path', 'x', 'sha256', repeat('e', 64), 'byte_size', 1),
  'chunks', jsonb_build_array()))$q$,
  'ingest rejects a version with no text');

-- Not retrievable until licensed AND granted.
select pg_temp.expect_eq((select count(*) from public.retrieve_document_chunks('defrost or jumper')), 0, 'new document is not retrievable before a permission record');
update public.technical_documents set license_status = 'permitted' where id = (select document_id from ing);
select pg_temp.expect_eq((select count(*) from public.retrieve_document_chunks('defrost or jumper')), 0, 'permitted license alone is not enough without internal_retrieval');
insert into public.document_permissions (document_id, permission, granted, basis, expires_at)
  select document_id, 'internal_retrieval', true, 'TEST fixture', now() - interval '1 day' from ing;
select pg_temp.expect_eq((select count(*) from public.retrieve_document_chunks('defrost or jumper')), 0, 'expired grant is not retrievable');
update public.document_permissions set expires_at = null where document_id = (select document_id from ing);
select pg_temp.expect_eq((select count(*) from public.retrieve_document_chunks('defrost or jumper')), 1, 'granted document is retrievable');
select pg_temp.expect_eq((select count(*) from public.retrieve_document_chunks('defrost or jumper')
  where manufacturer = 'TEST Manufacturer Three' and document_revision = 'TEST Rev 1' and page_start = 3 and section_title = 'DEFROST BOARD'), 1,
  'retrieval returns citation fields (manufacturer, revision, page, section)');
select pg_temp.expect_eq((select count(*) from public.retrieve_document_chunks('defrost or jumper') where not may_quote), 1, 'quoting not allowed without quote_excerpts');
insert into public.document_permissions (document_id, permission, granted, basis)
  select document_id, 'quote_excerpts', true, 'TEST fixture' from ing;
select pg_temp.expect_eq((select count(*) from public.retrieve_document_chunks('defrost or jumper') where may_quote), 1, 'quote_excerpts grant allows quoting');
select pg_temp.expect_eq((select count(*) from public.retrieve_document_chunks('zzzz', array['TST-HP024'])), 2, 'model number in the question retrieves the document''s chunks');

-- Retrieval eval (synthetic): each question's top hit is the chunk that answers it.
select pg_temp.expect_eq((select page_start from public.retrieve_document_chunks('outdoor or coil or clearance') limit 1), 1, 'eval: clearance question ranks the clearance page first');
select pg_temp.expect_eq((select page_start from public.retrieve_document_chunks('defrost or board or jumper') limit 1), 3, 'eval: defrost question ranks the defrost page first');

-- New revision supersedes the old one; only the current version is retrievable.
create temp table ing2 as
select * from public.ingest_document_version(jsonb_build_object(
  'document_id', (select document_id from ing),
  'version', jsonb_build_object('revision', 'TEST Rev 2', 'storage_path', 'test/hp-r2.pdf', 'sha256', repeat('d', 64), 'byte_size', 2100),
  'chunks', jsonb_build_array(jsonb_build_object('chunk_index', 0, 'page_start', 2, 'page_end', 2, 'section_title', 'DEFROST BOARD',
    'content', 'TEST revised defrost board text.'))));
select pg_temp.expect_eq((select count(*) from public.document_versions where id = (select document_version_id from ing) and status = 'superseded'), 1, 'old version marked superseded');
select pg_temp.expect_eq((select count(*) from public.retrieve_document_chunks('defrost') where document_revision = 'TEST Rev 1'), 0, 'superseded revision is not retrieved');
select pg_temp.expect_eq((select count(*) from public.retrieve_document_chunks('defrost') where document_revision = 'TEST Rev 2'), 1, 'current revision is retrieved');

-- Removal: chunks gone, nothing retrievable, storage paths returned, audit-logged.
select pg_temp.expect_eq((select count(*) from public.remove_document((select document_id from ing), null, 'TEST removal')), 2, 'remove returns both stored files');
select pg_temp.expect_eq((select count(*) from public.document_chunks where document_id = (select document_id from ing)), 0, 'remove deletes chunks');
select pg_temp.expect_eq((select count(*) from public.retrieve_document_chunks('defrost or clearance')), 0, 'removed document is not retrievable');
select pg_temp.expect_eq((select count(*) from public.audit_logs where action = 'document.remove'), 1, 'removal is audit-logged');
reset role;

select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000b', false);
set role authenticated;
select pg_temp.expect_denied($$select * from public.retrieve_document_chunks('pressure switch')$$, 'users cannot call retrieve_document_chunks');
select pg_temp.expect_denied($$select * from public.ingest_document_version('{}'::jsonb)$$, 'users cannot ingest documents');
select pg_temp.expect_denied($$select * from public.remove_document('40000000-0000-0000-0000-000000000001')$$, 'users cannot remove documents');
reset role;

-- Phase 4: attachments before messages, image quota, orphan purge -----------------
set role service_role;
insert into public.message_attachments (id, user_id, kind, storage_path, mime_type, byte_size)
  values ('60000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-00000000000b', 'image', '00000000-0000-0000-0000-00000000000b/60000000-0000-0000-0000-00000000000b.jpg', 'image/jpeg', 1000);
select pg_temp.expect_eq((select count(*) from public.message_attachments where status = 'pending' and message_id is null), 1, 'attachment can exist before its message (pending)');
insert into public.usage_events (user_id, request_id, event_type, image_count)
  values ('00000000-0000-0000-0000-00000000000b', 'req-img-1', 'image_analysis', 2),
         ('00000000-0000-0000-0000-00000000000b', 'req-pdf-1', 'pdf_analysis', 1);
select pg_temp.expect_eq((select daily_image_analyses from public.usage_snapshot('00000000-0000-0000-0000-00000000000b')), 3, 'usage_snapshot counts today''s image and PDF analyses');
select pg_temp.expect_eq((select count(*) from public.purge_orphan_attachments()), 0, 'fresh unlinked attachment is kept');
update public.message_attachments set created_at = now() - interval '2 days' where id = '60000000-0000-0000-0000-00000000000b';
select pg_temp.expect_eq((select count(*) from public.purge_orphan_attachments()), 1, 'stale unlinked attachment is purged and its path returned');
insert into public.message_attachments (id, user_id, kind, storage_path, mime_type, byte_size)
  values ('60000000-0000-0000-0000-0000000000bb', '00000000-0000-0000-0000-00000000000b', 'image', '00000000-0000-0000-0000-00000000000b/x.jpg', 'image/jpeg', 1000);
reset role;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000b', false);
set role authenticated;
select pg_temp.expect_eq((select count(*) from public.message_attachments where message_id is null), 1, 'owner sees own unlinked attachment');
select pg_temp.expect_denied($$select * from public.purge_orphan_attachments()$$, 'users cannot run the attachment purge');
reset role;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ad', false);
set role authenticated;
select pg_temp.expect_eq((select count(*) from public.message_attachments), 0, 'other users (even admins) cannot see someone''s attachments');
reset role;

-- Phase 4: diagnostics and repair-case review ---------------------------------------
insert into public.diagnostic_sessions (id, user_id, reported_symptoms)
  values ('70000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-00000000000b', '{"TEST no heat"}');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ad', false);
set role authenticated;
select pg_temp.expect_eq((select count(*) from public.diagnostic_sessions), 0, 'admin cannot read users'' diagnostic sessions');
select pg_temp.expect_denied($$insert into public.diagnostic_measurements (session_id, user_id, measurement_type, value, unit)
  values ('70000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000ad', 'voltage_ac', 240, 'V')$$,
  'cannot add measurements to someone else''s session');
reset role;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000b', false);
set role authenticated;
insert into public.diagnostic_measurements (session_id, user_id, measurement_type, value, unit)
  values ('70000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-00000000000b', 'voltage_ac', 240, 'V');
select pg_temp.expect_eq((select count(*) from public.diagnostic_measurements), 1, 'owner adds measurements to own session');
insert into public.repair_cases (id, diagnostic_session_id, submitted_by, symptoms, final_repair, outcome, consent_given_at)
  values ('80000000-0000-0000-0000-00000000000b', '70000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-00000000000b', 'TEST no heat', 'TEST replaced part', 'fixed', now());
update public.repair_cases set status = 'approved' where id = '80000000-0000-0000-0000-00000000000b';  -- RLS: affects no rows
select pg_temp.expect_eq((select count(*) from public.repair_cases where status = 'submitted'), 1, 'submitter cannot approve own repair case');
reset role;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ad', false);
set role authenticated;
select pg_temp.expect_eq((select count(*) from public.repair_cases), 1, 'reviewer/admin sees the review queue');
insert into public.repair_case_reviews (repair_case_id, reviewer_id, decision) values ('80000000-0000-0000-0000-00000000000b', '00000000-0000-0000-0000-0000000000ad', 'approve');
update public.repair_cases set status = 'approved' where id = '80000000-0000-0000-0000-00000000000b';
select pg_temp.expect_eq((select count(*) from public.repair_cases where status = 'approved'), 1, 'reviewer can approve a repair case');
reset role;

\echo 'All database tests passed.'
