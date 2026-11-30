# Database schema

Source of truth: `backend/supabase/migrations/*.sql`. Tests: `backend/supabase/tests/rls_test.sql` (run with `npm run test:db` in `backend/`).

## Conventions

- UUID primary keys (`gen_random_uuid()`); client-generated UUIDs accepted for conversations/messages so local records keep their ids when synced.
- `created_at`/`updated_at` on every mutable table, `updated_at` maintained by trigger.
- Constrained `text` columns with `CHECK` instead of Postgres enums.
- RLS enabled **and forced** on every table. Explicit grants: `anon` gets nothing; `authenticated` gets DML gated by policies; `service_role` (Worker only) bypasses RLS.
- Provider credentials are never stored in tables; `ai_provider_configurations.secret_name` holds the *name* of a Worker secret.

## Entities

| Table | Purpose | Ownership / access | Delete behavior |
|---|---|---|---|
| `profiles` | One row per auth user; `app_role` (user/reviewer/admin), trade role | Own row; admin all. Users cannot change `app_role` (trigger) | Cascades from `auth.users` |
| `user_preferences` | Units (imperial default), default mode, appearance, retention days, consents (default **off**) | Own row | Cascade |
| `conversations` | Title, mode, saved flag, links to equipment/diagnostic session | Owner only; links must reference own rows | Cascade on user; links set null |
| `messages` | User and assistant messages, status, provider/model, token counts, `replaces_message_id` for edits | Owner reads/deletes; **users may insert only `role='user'` into own conversations**; assistant rows written by backend | Cascade on conversation |
| `message_attachments` | Image/PDF metadata; bytes in private Storage at `<user_id>/…` | Owner; path must start with own uid | Cascade on message (Worker deletes Storage objects) |
| `citations` | Bibliographic snapshot of a retrieved chunk used in an answer | Owner reads; **backend-only writes** | Cascade on message; chunk link set null if document removed |
| `response_feedback` | 👍/👎 with reason (incl. `unsafe`, `fabricated`) | Owner, on own messages | Cascade |
| `manufacturers` | Name, slug, aliases, parent brand | Read: authenticated; write: admin | Restrict while referenced |
| `equipment_models` | Model numbers (+ normalized), type; `verified` requires a source document | Read: authenticated; write: admin | Restrict |
| `technical_documents` | Title, type, source URL, **license_status**, status, applicable models | Read: authenticated sees only active + permitted; write: admin | Cascade to versions/chunks/permissions |
| `document_versions` | Revision, publication date, storage path, **SHA-256 unique** (duplicate detection) | Admin | Cascade |
| `document_chunks` | Page range, section, content, `tsvector`, `vector(1536)`, model numbers | Admin only (clients never read raw text) | Cascade |
| `document_permissions` | Per-document grants: internal_retrieval, quote_excerpts, display_full, redistribute + basis/evidence/expiry | Admin | Cascade |
| `fault_codes` | Code + meaning, **must reference the source chunk**, `verified` flag | Read: verified only; write: admin | Cascade with source chunk |
| `user_equipment` | Confirmed nameplate data, location label (no full addresses) | Owner | Cascade |
| `diagnostic_sessions` | Equipment, symptoms, fault codes, conditions, structured `state`, status, final repair, outcome | Owner | Cascade |
| `diagnostic_steps` | Ordered questions/tests/observations/findings with purpose, result, finding status | Owner (session must be own) | Cascade |
| `diagnostic_measurements` | Typed value + unit + measurement point | Owner (session must be own) | Cascade |
| `repair_cases` | Consented user-reported repairs; **never auto-verified** | Submitter reads own; reviewers read/update | Submitter set null on account deletion |
| `repair_case_reviews` | Reviewer decisions | Reviewers | Cascade |
| `subscriptions` | App Store subscription state | Owner reads; backend writes | Cascade |
| `plan_limits` | Configurable quotas per plan | Read: authenticated; update: admin | — |
| `usage_events` | Tokens, images, provider, model, estimated cost | Owner/admin read; backend writes | `user_id` set null (aggregate cost history kept without identity) |
| `ai_provider_configurations` | Model routing, priority, timeouts, cost rates, secret **name** | Admin | — |
| `audit_logs` | Admin and security-relevant actions (no conversation content) | Admin read; backend writes; no updates | Actor set null |

## Functions

- `search_document_chunks(query_text, query_embedding, manufacturer_ids, document_types, model_numbers, match_count, rrf_k)`: hybrid retrieval with reciprocal-rank fusion; enforces licensing and current-version rules; `service_role` only.
- `purge_expired_conversations()`: deletes unsaved conversations older than each user's retention setting; schedule daily (pg_cron) after deployment.
- `normalize_model_number(text)`: uppercase alphanumeric normalization for exact model matching.
- `is_admin()`, `is_reviewer()`: role checks for policies.
- `handle_new_user()`: creates profile + preferences on sign-up.

## Storage (Supabase only)

`attachments` bucket (private, 25 MiB, jpeg/png/heic/pdf) with owner-folder policies; `documents` bucket (private) with no end-user policies.

## Retention and deletion

- Account deletion: delete `auth.users` row (Worker, via admin API) → cascades all private data; Worker also deletes the user's Storage folder. Usage cost rows remain without user id; audit log keeps the action with actor null.
- Conversation deletion cascades messages, attachments, citations, feedback.
- Document removal: set status `removed` or delete → chunks and embeddings deleted via cascade; citations keep their bibliographic snapshot.
