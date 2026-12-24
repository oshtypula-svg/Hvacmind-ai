# Changelog

All notable changes to this project. Format based on Keep a Changelog; versions follow the iOS marketing version.

## [0.4.0] - 2026-12-24 (in progress)

### Added
- **Phase 4 equipment and diagnostics (backend)**: photo/PDF uploads through signed Storage URLs (`POST /v1/attachments`, `/complete` checks size, type bytes and SHA-256, `DELETE`); attachments sent with a chat message are passed to the model as image/PDF blocks and counted against the daily image quota (402 when the plan has none left).
- Equipment library API (`/v1/equipment`, `POST /v1/equipment/scan-results`): scan review normalizes on-device OCR fields and matches only catalogue manufacturers and verified models; no serial-number decoding is attempted.
- Diagnostic sessions API (`/v1/diagnostics`, steps, measurements with unit validation, resolve): derived state (confirmed findings, possible causes, unverified assumptions, tests still needed) comes only from recorded steps. Linked sessions and equipment are added to the chat as fenced context without the serial number.
- Consent-gated repair sharing: anonymized repair cases go to a reviewer queue (`/v1/review/repair-cases`) only when the user has turned sharing on and chooses it for the session. `GET/PATCH /v1/preferences`.
- Daily housekeeping cron (07:15 UTC): purges expired conversations and unlinked uploads older than 24 hours, with their files.
- Migration `20261224000002_phase4_equipment_diagnostics.sql`: pending/ready attachment status, `purge_orphan_attachments()`, `usage_snapshot()` counts image analyses.
- System prompt `2026-12-24.2`: observation vs interpretation for photos and PDFs; session context section.
- **Phase 4 iOS**: on-device nameplate reading (Apple Vision) with a field parser that flags low-confidence values; confirm-before-save equipment editor; equipment library and detail; diagnostic sessions (new, steps, results, readings with unit picker and range checks, resolve with optional sharing, abandon/reopen); "Discuss in chat" links a new conversation to the session; "Share repair outcomes" setting. Without backend settings, equipment and sessions are stored in a local file (offline prototype). Photos and PDFs are now uploaded and analyzed when signed in.

## [0.3.0] - 2026-12-24 (in progress)

### Added
- **Phase 3 technical knowledge**: PDF validation (size, magic bytes, encryption), per-page text extraction with page numbers (`unpdf`), section-aware chunking with overlap, model-number candidate detection that matches the SQL normalizer, document-type and manufacturer suggestions.
- Admin library tool `npm run library` (`backend/src/admin/ingest.ts`): `inspect`, `add`, `grant`, `revoke`, `remove`, `list`, `add-manufacturer`. Uploads to the private `documents` bucket, indexes in one transaction, and cleans up the upload if indexing fails. Nothing is retrievable until a permission basis is recorded.
- Migration `20261224000001_phase3_knowledge.sql`: `retrieve_document_chunks()`, `ingest_document_version()` (duplicate detection, new revisions supersede old ones), `remove_document()`; ingestion and removal are audit-logged. All service-role only.
- Retrieval in chat: runs for Research and Diagnostic modes, the research toggle, model numbers and documentation questions; excerpts are fenced as untrusted data within a 12K-character budget; the answer's `[n]` markers become `citation` events and saved `citations` rows only when they map to a retrieved excerpt; invalid markers are removed from the saved reply; uncited Research answers get a notice. Documents without a `quote_excerpts` grant are marked "paraphrase only".
- System prompt `2026-12-24.1`.
- iOS: "Sources" list under each answer (manufacturer, title, revision, page, section, link), stored with the message and restored by sync.

## [0.2.0] - 2026-12-01

### Added
- **Phase 2 backend**: Cloudflare Worker API (`backend/src/worker`) with Supabase JWT verification (JWKS, ES256/RS256), conversations CRUD under row-level security, SSE chat streaming, cancel, feedback, usage summary, structured errors and request ids.
- Anthropic provider adapter using the official SDK: Claude Haiku 5.5 for general questions, Claude Sonnet 5.5 for diagnostics/research with Haiku fallback, adaptive thinking (hidden), prompt caching, refusal handling.
- Cost controls: `AI_DISABLED` kill switch, per-user burst limit, plan quotas, global daily spend cap, usage events with estimated cost.
- Migration `20261201000001_phase2_backend.sql`: `usage_snapshot()` (service role only), provider configuration seed, plan limits adjusted for thinking tokens.
- iOS: Sign in with Apple via Supabase Auth, Keychain session storage with token refresh, `RemoteChatProvider`, conversation sync (push rename/save/delete, pull missing conversations), Account screen. Builds without backend settings keep the labelled mock.
- CI: Worker bundle dry run, repository secret scan, built-app secret scan.
- `docs/SETUP_PHASE2.md`: owner steps for Supabase, Apple, Anthropic and Cloudflare.

## [0.1.0] - 2026-11-30

### Added
- **Phase 0**: architecture, roadmap, schema, API contracts, AI system prompt, knowledge-base, security, safety, testing and cost documentation.
- Supabase migrations: 25 tables with forced row-level security, ownership and admin policies, licensing-gated hybrid retrieval function (full-text + pgvector + exact model number), retention purge, storage buckets.
- Database test harness (plain PostgreSQL + pgvector) with 34 permission/retrieval/deletion checks.
- Backend TypeScript: API v1 contract types, SSE encoder/decoder, provider-neutral `AIProvider` interface, router with fallback, timeouts and emergency shutdown, mock provider, cost estimation and quota decisions, server-side system prompt builder with prompt-injection fencing, mode suggestion. 13 unit tests.
- **Phase 1** iOS prototype (SwiftUI, iOS 17+): home screen with suggested actions, slide-over sidebar (search, recent, saved, rename, delete, workspace links), streaming chat with Markdown (tables, code blocks, formulas), stop/regenerate/edit/copy/share/feedback, local SwiftData history, camera/photo/PDF attachments with compression and metadata stripping, settings (theme, units, default mode, delete all), light and dark mode, labeled mock streaming provider.
- `HVACMindCore` Swift package with 15 unit tests; app-level tests for the chat view model, persistence and attachments.
- GitHub Actions CI: backend on Linux, iOS build and tests on macOS.
