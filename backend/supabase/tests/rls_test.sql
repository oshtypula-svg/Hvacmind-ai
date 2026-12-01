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

\echo 'All database tests passed.'
