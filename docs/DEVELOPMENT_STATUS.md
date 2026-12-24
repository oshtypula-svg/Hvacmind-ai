# Development status

_Last updated: 2026-12-24 · Version 0.4.0 · Phases 0–1 done, Phases 2–4 code complete (not deployed)_

## Summary

| Phase | Status |
|---|---|
| 0 Architecture and planning | ✅ Complete, awaiting owner review |
| 1 Native iOS foundation | ✅ Code complete; builds and all tests pass on CI (iOS Simulator, Xcode 16 / iOS 26 runtime). Awaiting owner hands-on check in Xcode. |
| 2 Backend and AI | 🟡 Code complete and tested; waiting on owner account steps in `docs/SETUP_PHASE2.md` (free Supabase org, Apple, Anthropic key, Worker deploy) |
| 3 Technical knowledge | 🟡 Code complete and tested; needs the deployed database plus documents with recorded permission (none are ingested) |
| 4 Equipment and diagnostics | 🟡 Code complete; backend and database tests pass; iOS verified by macOS CI on the PR. Needs HVAC professional review of the diagnostic flow before release. |
| 5–6 | Not started |

## Completed functionality

**Phase 0**
- Docs: architecture (with risk register), roadmap, schema, API contracts, AI system prompt, knowledge base, security, safety policy, testing strategy, cost/credentials.
- Supabase migrations: 25 tables, forced RLS, ownership/admin/reviewer policies, privilege grants, profile bootstrap trigger, licensing-gated hybrid search function, retention purge, storage buckets.
- Backend TypeScript: API v1 contract types, SSE encode/decode, `AIProvider` interface, provider router (priority, fallback before first token, timeouts, missing-secret skip, emergency shutdown), mock provider, cost estimate, quota decision, system-prompt builder with untrusted-context fencing, mode suggestion.

**Phase 1 (iOS, SwiftUI, iOS 17+)**
- Home: title, sidebar and new-chat buttons, "What are we working on?", six suggested actions (calculations show an honest "coming later" notice).
- Composer: multiline text, camera, photo library (multi-select), PDF import, mode menu (Engineering disabled until calculators exist), research toggle, live mode suggestion, dictation button (uses keyboard dictation; full voice mode is Phase 5), send/stop.
- Chat: streaming replies, Markdown (headings, lists, tables, code blocks with copy, quotes, display formulas), copy, share, regenerate, edit-and-resend, stop, thumbs up/down, "Mock provider" badge, error and stopped states, auto-scroll, interactive keyboard dismissal.
- Sidebar: new chat, search (titles + message text), saved and recent conversations, rename, save/unsave, delete with confirmation, links to Diagnostic sessions, Equipment library, Technical documents, HVAC tools, Settings, Account, Subscription (planned features say which phase delivers them).
- Settings: theme (system/light/dark), units (imperial default/metric), default mode, provider info, delete all conversations, version.
- Local storage: SwiftData conversations/messages/attachments; attachment files with complete file protection, excluded from backup; images downscaled to 2048 px and re-encoded (metadata stripped); PDF validation.
- Mock streaming provider (`HVACMindCore`), clearly labeled, with realistic timing and cancellation.

**Phase 2 (backend and AI)**
- Cloudflare Worker API: health, me, usage, conversations CRUD (RLS with the caller's JWT), SSE chat stream, cancel, feedback. Request ids, structured errors, 64 KB body limit.
- Supabase JWT verification via JWKS (ES256/RS256) with optional legacy HS256.
- Anthropic adapter (official SDK): Haiku 5.5 for ask/learning (effort low), Sonnet 5.5 for diagnostic/research (effort medium) with Haiku fallback; hidden adaptive thinking; prompt caching; refusal-before-text falls back, refusal-after-text ends the answer.
- Cost controls: kill switch, per-user burst limit, plan quotas, global daily spend cap ($5 default), usage events with cost.
- iOS: Sign in with Apple → Supabase, Keychain session with refresh, RemoteChatProvider, conversation sync, Account screen. Offline mock when backend settings are empty.
- CI: Worker bundle dry run and secret scans of the repo and the built app.

**Phase 3 (technical knowledge)**
- Admin library tool: inspect a PDF offline, add (upload + index in one transaction), grant/revoke permissions with a recorded basis, remove (chunks and files), list, add manufacturer.
- Pipeline: PDF checks (size, type, encryption), per-page text with page numbers, section-aware chunks (~600 tokens, overlap), model-number candidates, scanned-page warning.
- Database: `retrieve_document_chunks`, `ingest_document_version` (duplicates rejected, new revision supersedes old), `remove_document`, audit log entries. Nothing is retrievable without `license_status = permitted` and an unexpired `internal_retrieval` grant.
- Chat: retrieval gate, fenced excerpts with "paraphrase only" for documents without a quoting grant, citation events and rows only for excerpts the model was given, invalid markers stripped from the saved reply, notice on uncited Research answers. Conversations API returns saved citations.
- iOS: Sources list under answers, persisted locally and restored by sync.

## Test results (Phase 1 CI run on commit `d26a86e`)

| Suite | Result |
|---|---|
| Backend typecheck + unit tests | ✅ 13/13 |
| Database migrations + RLS/retrieval/deletion | ✅ 34/34 |
| `HVACMindCore` (swift test, macOS) | ✅ 15/15 |
| App unit tests (`ChatViewModelTests`, iOS Simulator) | ✅ 10/10 |
| UI smoke tests with screenshots (light + dark) | ✅ 2/2 |

Screenshots are attached to each CI run as the `ios-screenshots` artifact (Actions tab → run → Artifacts).

Phase 2 additions: backend 42/42 (Worker, Anthropic adapter, core), database 40/40, `HVACMindCore` 28/28 including 13 new networking/auth tests, app unit + UI tests green on macOS CI (commit `bcee3f9`).

Phase 3 additions: backend 63/63 (21 new: pipeline, citations, fabrication checks, library tool, chat retrieval), database 69/69 (29 new: ingestion, licence gating, expiry, revisions, removal, retrieval ranking evals), `HVACMindCore` 32/32 with 4 new citation tests; app build, unit and UI tests green on macOS CI (PR #3).

**Phase 4 (equipment and diagnostics)**
- Uploads: signed Storage URLs, server checks of size, file signature and SHA-256 before an upload can be used; HEIC refused (the app sends JPEG); unlinked uploads purged after 24 hours by the daily cron.
- Chat: images and PDFs go to the model as content blocks with the observation/interpretation rule; image quota enforced; linked equipment and sessions added as fenced context (no serial numbers).
- Equipment: on-device OCR (Vision), parser with per-field confidence, server review that matches only catalogue data, confirm-before-save editor, library CRUD.
- Diagnostics: sessions, steps, results, measurements with unit and range validation, derived state from recorded findings only, resolve with outcome, abandon/reopen, consented anonymized repair cases and a reviewer queue.
- Offline prototype: equipment and sessions saved to a protected local JSON file when no backend is configured; sharing refused offline.

Phase 4 additions: backend 77/77, database 79/79, new `HVACMindCore` field tests (parser, diagnostics rules, coding, local store, upload sequence) and a UI flow test (add equipment → start session); iOS results come from macOS CI on the Phase 4 PR.

## Pending tasks

- HVAC professional review of diagnostic flows and wording (Phase 4 exit criterion).
- Repair-case reviewer tools exist only as API endpoints; there is no reviewer screen yet.

- Owner: send the first documents together with the permission for each (who allowed it and how). Claude then ingests them with the library tool; until then retrieval returns nothing and answers say documentation could not be verified.

- Owner: Phase 2 account steps in `docs/SETUP_PHASE2.md`.

- Owner: run the app in Xcode on a simulator and a device, review look and feel.
- Owner decisions for Phase 2: AI provider to start with, Supabase + Cloudflare account creation, domain.
- App icon and brand assets (placeholder icon set is empty).

## Known issues / limitations

- Auto-scroll follows streaming output even if the user scrolls up mid-stream (improve with scroll-position tracking in Phase 2).
- Editing a message drops the attachments of the edited message (re-attach to resend).
- Markdown: inline LaTeX (`$…$`) renders as plain text; display formulas render in a styled monospace/serif block, not typeset math.
- Phone layout only (`TARGETED_DEVICE_FAMILY = 1`); iPad layout planned.
- Editing a message that had photos drops them (re-attach to resend); regenerate reuses them.
- Nameplate reading works best on clear, straight photos; the parser recognizes common label wording only, and every field must be checked by the technician. Serial numbers are never decoded into dates or specs.
- The offline prototype keeps equipment and sessions on the device only; they are not moved to the account after sign-in.
- Feedback (thumbs) is stored on the device only; not sent to the server yet.
- Sync downloads conversations missing on the device and pushes rename/save/delete; it does not merge new messages into a conversation that already exists on both devices.
- Conversations started in the offline prototype keep their old messages on the device; the server only knows messages sent after sign-in.
- The cancel endpoint only works when it reaches the same Worker instance; closing the connection (what the app does) always works.
- Sign in with Apple needs a paid Apple Developer Program membership.
- Retrieval is full-text plus exact model-number match. Vector embeddings are not generated yet (that needs an embedding provider account, which is a cost decision); the search function already fuses vectors when present.
- Scanned (image-only) PDFs are not searchable yet: no OCR. The library tool warns when a PDF looks scanned.
- Fault codes are not auto-extracted into `fault_codes`; answers rely on cited document text.
- `POST /v1/documents/search` (direct document search for Pro) is not implemented; research happens through chat.
- Citation markers are removed from the saved reply when invalid, but the live stream shows them until the reply is reloaded.
- Local data is not encrypted beyond iOS Data Protection (adequate for Phase 1; revisit for sensitive customer data).

## Technical decisions (log)

| Date | Decision |
|---|---|
| 2026-11-30 | Private GitHub repo `hvacmind-ai`; XcodeGen instead of committed `.xcodeproj`. |
| 2026-11-30 | Platform-neutral `HVACMindCore` Swift package for testable logic. |
| 2026-11-30 | Text + CHECK instead of Postgres enums; RLS forced on all tables; assistant messages and citations backend-only. |
| 2026-11-30 | Conservative default plan limits (Free 20 req/day; Pro 100 req/day, 750k output tokens/month) pending real usage data. |
| 2026-11-30 | Swift 5 language mode with targeted strict concurrency. |
| 2026-12-01 | Owner chose Anthropic (Haiku 5.5 + Sonnet 5.5), Sign in with Apple, and a separate free Supabase organization (the existing one is Pro, so a new project there would cost money). |
| 2026-12-01 | Worker reaches Postgres through PostgREST (no driver, no Hyperdrive); user-scoped calls use the caller's JWT so RLS applies, secret key only for backend-only writes. |
| 2026-12-24 | Phase 3 started before Phase 2 is deployed, on the owner's "finish this app, go with all steps". Ingestion runs as an admin CLI on the owner's machine (no admin HTTP endpoints to secure). Embeddings deferred until an embedding provider is approved. |
| 2026-12-24 | Phase 4: OCR on device, server only normalizes and matches catalogue data. Equipment/sessions use local storage when no backend is configured so the prototype stays usable. Repair sharing needs both the account setting and a per-session choice. |
| 2026-12-01 | Plan limits raised for thinking models: max output 4000 (free) / 8000 (paid) tokens, free monthly output 300k tokens. |
