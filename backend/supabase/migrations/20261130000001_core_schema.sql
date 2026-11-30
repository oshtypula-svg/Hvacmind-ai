-- HVACMind AI — core schema (Phase 0)
-- Target: Supabase PostgreSQL 15+ with pgvector.
-- Conventions:
--   * UUID primary keys (gen_random_uuid()).
--   * created_at / updated_at on every mutable table, maintained by trigger.
--   * Constrained text columns (CHECK) instead of PG enums so values can evolve
--     without enum migrations.
--   * Row-level security is enabled on EVERY table in this file. Policies live in
--     20261130000002_rls_policies.sql.
--   * Provider API keys are NEVER stored here. ai_provider_configurations only
--     records the *name* of a Worker secret.

create extension if not exists pgcrypto;
create extension if not exists vector;
create extension if not exists pg_trgm;

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

create or replace function public.set_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at := now();
  return new;
end;
$$;

-- Normalizes a model or part number for exact matching:
-- uppercase, strip everything that is not a letter or digit.
-- "CX34-31A-6F" and "cx34 31a 6f" both become "CX3431A6F".
create or replace function public.normalize_model_number(raw text)
returns text
language sql
immutable
parallel safe
as $$
  select nullif(regexp_replace(upper(coalesce(raw, '')), '[^A-Z0-9]', '', 'g'), '');
$$;

-- ---------------------------------------------------------------------------
-- Users
-- ---------------------------------------------------------------------------

create table public.profiles (
  id             uuid primary key references auth.users (id) on delete cascade,
  display_name   text check (char_length(display_name) <= 120),
  app_role       text not null default 'user'
                 check (app_role in ('user', 'reviewer', 'admin')),
  trade_role     text check (trade_role in (
                   'residential_tech', 'commercial_tech', 'refrigeration_tech',
                   'installer', 'apprentice', 'business_owner', 'engineer',
                   'student', 'building_maintenance', 'other')),
  company_name   text check (char_length(company_name) <= 200),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);

create table public.user_preferences (
  user_id                 uuid primary key references public.profiles (id) on delete cascade,
  unit_system             text not null default 'imperial' check (unit_system in ('imperial', 'metric')),
  default_mode            text not null default 'ask'
                          check (default_mode in ('ask', 'diagnostic', 'research', 'learning', 'engineering')),
  appearance              text not null default 'system' check (appearance in ('system', 'light', 'dark')),
  -- null = keep until the user deletes; otherwise conversations older than N days are purged.
  conversation_retention_days integer check (conversation_retention_days is null or conversation_retention_days between 1 and 3650),
  -- Explicit, revocable consents. Default is NO.
  consent_model_training  boolean not null default false,
  consent_share_repairs   boolean not null default false,
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- Knowledge base: manufacturers, models, documents
-- ---------------------------------------------------------------------------

create table public.manufacturers (
  id          uuid primary key default gen_random_uuid(),
  name        text not null unique,
  slug        text not null unique check (slug ~ '^[a-z0-9-]+$'),
  aliases     text[] not null default '{}',
  parent_id   uuid references public.manufacturers (id) on delete set null, -- e.g. Bryant -> Carrier
  website_url text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create table public.equipment_models (
  id                       uuid primary key default gen_random_uuid(),
  manufacturer_id          uuid not null references public.manufacturers (id) on delete restrict,
  model_number             text not null,
  normalized_model_number  text generated always as (public.normalize_model_number(model_number)) stored,
  model_family             text,
  equipment_type           text not null check (equipment_type in (
                             'gas_furnace', 'electric_furnace', 'boiler', 'air_conditioner',
                             'heat_pump', 'air_handler', 'evaporator_coil', 'packaged_unit',
                             'rooftop_unit', 'mini_split', 'vrf', 'chiller', 'cooling_tower',
                             'water_heater', 'thermostat', 'control', 'refrigeration',
                             'erv_hrv', 'iaq', 'other')),
  description              text,
  -- true only when backed by an authorized document (see source_document_id).
  verified                 boolean not null default false,
  source_document_id       uuid, -- FK added after technical_documents exists
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),
  unique (manufacturer_id, normalized_model_number),
  check (not verified or source_document_id is not null)
);
create index equipment_models_normalized_trgm on public.equipment_models using gin (normalized_model_number gin_trgm_ops);

create table public.technical_documents (
  id                 uuid primary key default gen_random_uuid(),
  manufacturer_id    uuid references public.manufacturers (id) on delete restrict,
  title              text not null,
  document_type      text not null check (document_type in (
                       'installation_manual', 'service_manual', 'troubleshooting_guide',
                       'specifications', 'fault_codes', 'wiring_diagram', 'product_bulletin',
                       'parts', 'sequence_of_operation', 'other')),
  source_url         text,
  -- Licensing: public availability is NOT permission. Retrieval is blocked unless
  -- license_status = 'permitted' (enforced in search_document_chunks).
  license_status     text not null default 'unknown'
                     check (license_status in ('unknown', 'permitted', 'restricted', 'revoked')),
  license_notes      text,
  status             text not null default 'pending'
                     check (status in ('pending', 'processing', 'active', 'failed', 'removed')),
  current_version_id uuid, -- FK added after document_versions exists
  applicable_models  text[] not null default '{}', -- normalized model numbers / prefixes
  created_by         uuid references public.profiles (id) on delete set null,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
create index technical_documents_manufacturer_idx on public.technical_documents (manufacturer_id, document_type);
create index technical_documents_models_idx on public.technical_documents using gin (applicable_models);

alter table public.equipment_models
  add constraint equipment_models_source_document_fk
  foreign key (source_document_id) references public.technical_documents (id) on delete set null;

create table public.document_versions (
  id                uuid primary key default gen_random_uuid(),
  document_id       uuid not null references public.technical_documents (id) on delete cascade,
  revision          text,               -- as printed, e.g. "Rev. C" or "506123-01 3/2024"
  publication_date  date,
  storage_path      text not null,      -- Supabase Storage object path (private bucket)
  sha256            text not null check (sha256 ~ '^[0-9a-f]{64}$'),
  byte_size         bigint not null check (byte_size > 0),
  page_count        integer check (page_count > 0),
  status            text not null default 'pending'
                    check (status in ('pending', 'processing', 'indexed', 'failed', 'superseded', 'removed')),
  ingestion_error   text,
  ingested_at       timestamptz,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  unique (sha256)   -- duplicate detection across all documents
);
create index document_versions_document_idx on public.document_versions (document_id, created_at desc);

alter table public.technical_documents
  add constraint technical_documents_current_version_fk
  foreign key (current_version_id) references public.document_versions (id) on delete set null;

create table public.document_chunks (
  id                  uuid primary key default gen_random_uuid(),
  document_version_id uuid not null references public.document_versions (id) on delete cascade,
  document_id         uuid not null references public.technical_documents (id) on delete cascade,
  chunk_index         integer not null check (chunk_index >= 0),
  page_start          integer not null check (page_start > 0),
  page_end            integer not null,
  section_title       text,
  content             text not null,
  content_tsv         tsvector generated always as (
                        setweight(to_tsvector('english', coalesce(section_title, '')), 'A') ||
                        setweight(to_tsvector('english', content), 'B')) stored,
  model_numbers       text[] not null default '{}', -- normalized model numbers found in this chunk
  -- Dimension fixed at 1536 (OpenAI text-embedding-3-small / compatible). Changing
  -- embedding models requires a new column + re-embed migration; see KNOWLEDGE_BASE.md.
  embedding           vector(1536),
  embedding_model     text,
  token_count         integer,
  created_at          timestamptz not null default now(),
  check (page_end >= page_start),
  unique (document_version_id, chunk_index)
);
create index document_chunks_tsv_idx on public.document_chunks using gin (content_tsv);
create index document_chunks_models_idx on public.document_chunks using gin (model_numbers);
create index document_chunks_embedding_idx on public.document_chunks using hnsw (embedding vector_cosine_ops);
create index document_chunks_document_idx on public.document_chunks (document_id);

create table public.document_permissions (
  id              uuid primary key default gen_random_uuid(),
  document_id     uuid not null references public.technical_documents (id) on delete cascade,
  permission      text not null check (permission in (
                    'internal_retrieval', 'quote_excerpts', 'display_full', 'redistribute')),
  granted         boolean not null,
  basis           text not null,     -- e.g. "Written permission from Lennox, ref #..."
  evidence_url    text,
  granted_by      uuid references public.profiles (id) on delete set null,
  expires_at      timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  unique (document_id, permission)
);

create table public.fault_codes (
  id                 uuid primary key default gen_random_uuid(),
  manufacturer_id    uuid not null references public.manufacturers (id) on delete restrict,
  equipment_model_id uuid references public.equipment_models (id) on delete cascade,
  applies_to         text,             -- free-text scope, e.g. "SL280V control boards"
  code               text not null,
  meaning            text not null,
  -- A fault code row MUST point at the document chunk it was taken from.
  source_chunk_id    uuid not null references public.document_chunks (id) on delete cascade,
  verified           boolean not null default false,
  verified_by        uuid references public.profiles (id) on delete set null,
  verified_at        timestamptz,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now()
);
create index fault_codes_lookup_idx on public.fault_codes (manufacturer_id, code);

-- ---------------------------------------------------------------------------
-- Equipment library
-- ---------------------------------------------------------------------------

create table public.user_equipment (
  id                   uuid primary key default gen_random_uuid(),
  user_id              uuid not null references public.profiles (id) on delete cascade,
  manufacturer_id      uuid references public.manufacturers (id) on delete set null,
  equipment_model_id   uuid references public.equipment_models (id) on delete set null,
  manufacturer_name    text,     -- as confirmed by the user (may not match a known manufacturer)
  model_number         text,
  serial_number        text,
  equipment_type       text,
  nickname             text check (char_length(nickname) <= 120),
  location_label       text check (char_length(location_label) <= 200), -- avoid storing full street addresses
  -- Confirmed nameplate values. Each key: {value, unit, source: "scan"|"manual"}.
  nameplate            jsonb not null default '{}'::jsonb,
  source               text not null default 'manual' check (source in ('manual', 'scan')),
  confirmed_at         timestamptz,
  notes                text,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now()
);
create index user_equipment_user_idx on public.user_equipment (user_id, updated_at desc);

-- ---------------------------------------------------------------------------
-- Diagnostics
-- ---------------------------------------------------------------------------

create table public.diagnostic_sessions (
  id                   uuid primary key default gen_random_uuid(),
  user_id              uuid not null references public.profiles (id) on delete cascade,
  user_equipment_id    uuid references public.user_equipment (id) on delete set null,
  equipment_type       text,
  manufacturer_name    text,
  model_number         text,
  serial_number        text,
  reported_symptoms    text[] not null default '{}',
  fault_codes          text[] not null default '{}',
  operating_conditions jsonb not null default '{}'::jsonb,
  -- Structured state maintained by the diagnostic engine:
  -- {confirmed_findings[], possible_causes[], unverified_assumptions[], required_tests[]}
  state                jsonb not null default '{}'::jsonb,
  status               text not null default 'open' check (status in ('open', 'resolved', 'abandoned')),
  final_repair         text,
  repair_outcome       text check (repair_outcome in ('fixed', 'partially_fixed', 'not_fixed', 'unknown')),
  resolved_at          timestamptz,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  check (status <> 'resolved' or resolved_at is not null)
);
create index diagnostic_sessions_user_idx on public.diagnostic_sessions (user_id, updated_at desc);

create table public.diagnostic_steps (
  id             uuid primary key default gen_random_uuid(),
  session_id     uuid not null references public.diagnostic_sessions (id) on delete cascade,
  user_id        uuid not null references public.profiles (id) on delete cascade,
  step_index     integer not null check (step_index >= 0),
  kind           text not null check (kind in ('question', 'test', 'observation', 'finding')),
  description    text not null,
  purpose        text,          -- why this test matters
  result         text,
  finding_status text check (finding_status in ('confirmed', 'possible', 'unverified', 'required')),
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  unique (session_id, step_index)
);

create table public.diagnostic_measurements (
  id               uuid primary key default gen_random_uuid(),
  session_id       uuid not null references public.diagnostic_sessions (id) on delete cascade,
  step_id          uuid references public.diagnostic_steps (id) on delete set null,
  user_id          uuid not null references public.profiles (id) on delete cascade,
  measurement_type text not null check (measurement_type in (
                     'voltage_ac', 'voltage_dc', 'resistance', 'current', 'capacitance',
                     'temperature', 'static_pressure', 'refrigerant_pressure', 'superheat',
                     'subcooling', 'flame_signal', 'airflow', 'gas_pressure', 'other')),
  value            numeric not null,
  unit             text not null,  -- e.g. V, ohm, A, uF, F, C, in_wc, psig, kPa, uA, cfm
  measurement_point text,          -- e.g. "C to HERM", "suction line at service valve"
  notes            text,
  measured_at      timestamptz not null default now(),
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now()
);
create index diagnostic_measurements_session_idx on public.diagnostic_measurements (session_id, measured_at);

-- User-contributed repair cases. These NEVER become verified knowledge automatically.
create table public.repair_cases (
  id                    uuid primary key default gen_random_uuid(),
  diagnostic_session_id uuid references public.diagnostic_sessions (id) on delete set null,
  submitted_by          uuid references public.profiles (id) on delete set null,
  equipment_type        text,
  manufacturer_name     text,
  model_number          text,
  symptoms              text not null,
  final_repair          text not null,
  outcome               text not null check (outcome in ('fixed', 'partially_fixed', 'not_fixed', 'unknown')),
  consent_given_at      timestamptz not null,   -- explicit consent to share, required
  status                text not null default 'submitted'
                        check (status in ('submitted', 'in_review', 'approved', 'rejected')),
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now()
);

create table public.repair_case_reviews (
  id             uuid primary key default gen_random_uuid(),
  repair_case_id uuid not null references public.repair_cases (id) on delete cascade,
  reviewer_id    uuid references public.profiles (id) on delete set null,
  decision       text not null check (decision in ('approve', 'reject', 'needs_info')),
  notes          text,
  created_at     timestamptz not null default now()
);

-- ---------------------------------------------------------------------------
-- Conversations
-- ---------------------------------------------------------------------------

create table public.conversations (
  id                    uuid primary key default gen_random_uuid(),
  user_id               uuid not null references public.profiles (id) on delete cascade,
  title                 text not null default 'New conversation' check (char_length(title) <= 200),
  mode                  text not null default 'ask'
                        check (mode in ('ask', 'diagnostic', 'research', 'learning', 'engineering')),
  is_saved              boolean not null default false,
  user_equipment_id     uuid references public.user_equipment (id) on delete set null,
  diagnostic_session_id uuid references public.diagnostic_sessions (id) on delete set null,
  last_message_at       timestamptz not null default now(),
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now()
);
create index conversations_user_recent_idx on public.conversations (user_id, last_message_at desc);

create table public.messages (
  id                uuid primary key default gen_random_uuid(),
  conversation_id   uuid not null references public.conversations (id) on delete cascade,
  user_id           uuid not null references public.profiles (id) on delete cascade,
  role              text not null check (role in ('user', 'assistant')),
  content           text not null default '' check (char_length(content) <= 100000),
  content_tsv       tsvector generated always as (to_tsvector('english', content)) stored,
  status            text not null default 'complete'
                    check (status in ('streaming', 'complete', 'stopped', 'error')),
  -- Edit/regenerate produce a new message pointing at the one it replaces.
  replaces_message_id uuid references public.messages (id) on delete set null,
  mode              text check (mode in ('ask', 'diagnostic', 'research', 'learning', 'engineering')),
  provider          text,
  model             text,
  input_tokens      integer check (input_tokens >= 0),
  output_tokens     integer check (output_tokens >= 0),
  request_id        text,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now()
);
create index messages_conversation_idx on public.messages (conversation_id, created_at);
create index messages_user_tsv_idx on public.messages using gin (content_tsv);
create index messages_user_idx on public.messages (user_id);

create table public.message_attachments (
  id            uuid primary key default gen_random_uuid(),
  message_id    uuid not null references public.messages (id) on delete cascade,
  user_id       uuid not null references public.profiles (id) on delete cascade,
  kind          text not null check (kind in ('image', 'pdf')),
  storage_path  text not null,   -- "<user_id>/<attachment_id>.<ext>" in the private 'attachments' bucket
  mime_type     text not null check (mime_type in ('image/jpeg', 'image/png', 'image/heic', 'application/pdf')),
  byte_size     bigint not null check (byte_size > 0 and byte_size <= 26214400), -- 25 MiB hard cap
  sha256        text check (sha256 ~ '^[0-9a-f]{64}$'),
  width         integer,
  height        integer,
  page_count    integer,
  created_at    timestamptz not null default now()
);
create index message_attachments_message_idx on public.message_attachments (message_id);

-- Citations are written by the backend ONLY from chunks it actually retrieved.
-- Bibliographic fields are snapshotted so a citation still renders if a document
-- is later removed (document_chunk_id then becomes null).
create table public.citations (
  id                  uuid primary key default gen_random_uuid(),
  message_id          uuid not null references public.messages (id) on delete cascade,
  user_id             uuid not null references public.profiles (id) on delete cascade,
  ordinal             integer not null check (ordinal >= 1),
  document_chunk_id   uuid references public.document_chunks (id) on delete set null,
  document_version_id uuid references public.document_versions (id) on delete set null,
  manufacturer_name   text,
  document_title      text not null,
  document_revision   text,
  page_number         integer,
  section_title       text,
  source_url          text,
  created_at          timestamptz not null default now(),
  unique (message_id, ordinal)
);

create table public.response_feedback (
  id          uuid primary key default gen_random_uuid(),
  message_id  uuid not null references public.messages (id) on delete cascade,
  user_id     uuid not null references public.profiles (id) on delete cascade,
  rating      smallint not null check (rating in (-1, 1)),
  reason      text check (reason in (
                'incorrect', 'unsafe', 'fabricated', 'unhelpful', 'too_long',
                'missing_citation', 'helpful', 'other')),
  comment     text check (char_length(comment) <= 2000),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  unique (message_id, user_id)
);

-- ---------------------------------------------------------------------------
-- Billing, usage, configuration, audit
-- ---------------------------------------------------------------------------

create table public.subscriptions (
  id                       uuid primary key default gen_random_uuid(),
  user_id                  uuid not null references public.profiles (id) on delete cascade,
  plan                     text not null check (plan in ('free', 'pro', 'business')),
  status                   text not null check (status in (
                             'active', 'in_grace_period', 'in_billing_retry', 'expired', 'revoked')),
  store                    text not null default 'app_store' check (store in ('app_store')),
  product_id               text not null,
  original_transaction_id  text not null unique,
  environment              text not null check (environment in ('sandbox', 'production')),
  expires_at               timestamptz,
  last_verified_at         timestamptz not null default now(),
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now()
);
create index subscriptions_user_idx on public.subscriptions (user_id);

-- Configurable plan limits (no "unlimited" values; null means "feature disabled").
create table public.plan_limits (
  plan                     text primary key check (plan in ('free', 'pro', 'business')),
  daily_chat_requests      integer,
  monthly_output_tokens    bigint,
  daily_image_analyses     integer,
  daily_document_searches  integer,
  max_output_tokens        integer not null,
  max_attachment_bytes     bigint not null,
  updated_at               timestamptz not null default now()
);
-- Conservative starting points (see docs/COST_MANAGEMENT.md). Review against real usage
-- before launch; change with an UPDATE, not a migration rewrite.
insert into public.plan_limits values
  ('free',      20,   60000,   3,   5,  800, 10485760, now()),
  ('pro',      100,  750000,  30, 100, 2000, 26214400, now()),
  ('business', 100,  750000,  30, 100, 2000, 26214400, now());

create table public.usage_events (
  id                  uuid primary key default gen_random_uuid(),
  -- set null on account deletion so aggregate cost history survives without PII
  user_id             uuid references public.profiles (id) on delete set null,
  request_id          text not null,
  event_type          text not null check (event_type in (
                        'chat', 'image_analysis', 'pdf_analysis', 'document_ingestion',
                        'embedding', 'search')),
  provider            text,
  model               text,
  input_tokens        integer not null default 0 check (input_tokens >= 0),
  output_tokens       integer not null default 0 check (output_tokens >= 0),
  image_count         integer not null default 0 check (image_count >= 0),
  estimated_cost_usd  numeric(12, 6) not null default 0 check (estimated_cost_usd >= 0),
  created_at          timestamptz not null default now()
);
create index usage_events_user_time_idx on public.usage_events (user_id, created_at desc);
create index usage_events_time_idx on public.usage_events (created_at);

create table public.ai_provider_configurations (
  id                       uuid primary key default gen_random_uuid(),
  provider                 text not null check (provider in ('mock', 'openai', 'anthropic', 'gemini', 'self_hosted')),
  model                    text not null,
  purpose                  text not null check (purpose in ('chat_simple', 'chat_complex', 'vision', 'embedding', 'title')),
  enabled                  boolean not null default false,
  priority                 integer not null default 100,  -- lower = preferred; next enabled row is the fallback
  -- NAME of the Cloudflare Worker secret holding the key (e.g. "ANTHROPIC_API_KEY"). Never the value.
  secret_name              text check (secret_name ~ '^[A-Z][A-Z0-9_]{2,63}$'),
  max_output_tokens        integer not null default 1500,
  timeout_ms               integer not null default 60000,
  input_cost_per_mtok_usd  numeric(10, 4) not null default 0,
  output_cost_per_mtok_usd numeric(10, 4) not null default 0,
  created_at               timestamptz not null default now(),
  updated_at               timestamptz not null default now(),
  unique (provider, model, purpose)
);

create table public.audit_logs (
  id           uuid primary key default gen_random_uuid(),
  actor_id     uuid references public.profiles (id) on delete set null,
  action       text not null,        -- e.g. 'document.remove', 'repair_case.approve', 'account.delete'
  target_table text,
  target_id    uuid,
  request_id   text,
  metadata     jsonb not null default '{}'::jsonb,  -- never put conversation content here
  created_at   timestamptz not null default now()
);
create index audit_logs_time_idx on public.audit_logs (created_at desc);

-- ---------------------------------------------------------------------------
-- updated_at triggers
-- ---------------------------------------------------------------------------

do $$
declare t text;
begin
  foreach t in array array[
    'profiles', 'user_preferences', 'manufacturers', 'equipment_models', 'technical_documents',
    'document_versions', 'document_permissions', 'fault_codes', 'user_equipment',
    'diagnostic_sessions', 'diagnostic_steps', 'diagnostic_measurements', 'repair_cases',
    'conversations', 'messages', 'response_feedback', 'subscriptions',
    'ai_provider_configurations']
  loop
    execute format(
      'create trigger %I before update on public.%I for each row execute function public.set_updated_at()',
      t || '_set_updated_at', t);
  end loop;
end;
$$;

-- ---------------------------------------------------------------------------
-- New user bootstrap: create profile + preferences when an auth user is created.
-- ---------------------------------------------------------------------------

create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id) values (new.id);
  insert into public.user_preferences (user_id) values (new.id);
  return new;
end;
$$;

create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();
