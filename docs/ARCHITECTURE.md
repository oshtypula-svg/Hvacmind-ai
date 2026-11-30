# Architecture

HVACMind AI is a specialized technical-assistance platform for HVAC professionals, not a chatbot with an HVAC prompt. The architecture separates **what the model says** from **what the system knows**: authorized documents, verified fault codes, deterministic calculators and structured diagnostic state live in our own systems, and the model is a replaceable component that reasons over them.

## System overview

```
┌──────────────────────────────┐        HTTPS (JWT)         ┌──────────────────────────────────┐
│ iOS app (SwiftUI)            │ ─────────────────────────▶ │ Cloudflare Worker  /v1/*         │
│  • HVACMindCore (pure Swift) │ ◀──── SSE chat stream ──── │  • auth (Supabase JWT)           │
│  • SwiftData local store     │                            │  • quotas / rate limits / kill   │
│  • Vision OCR (on device)    │                            │    switch / spend cap            │
│  • Keychain (session token)  │                            │  • prompt assembly + RAG         │
└──────────────┬───────────────┘                            │  • provider router + fallback    │
               │ signed upload URL                          │  • usage + audit logging         │
               ▼                                            └───────┬───────────────┬──────────┘
┌──────────────────────────────┐                                    │ service role  │ API keys (Worker secrets)
│ Supabase Storage (private)   │ ◀──────────────────────────────────┤               ▼
└──────────────────────────────┘                                    │   ┌───────────────────────────┐
┌──────────────────────────────┐                                    │   │ AI providers (adapters)   │
│ Supabase Postgres            │ ◀──────────────────────────────────┘   │ OpenAI · Anthropic ·      │
│  • RLS on every table        │                                        │ Gemini · self-hosted ·    │
│  • pgvector + full-text      │                                        │ mock                      │
│  • search_document_chunks()  │                                        └───────────────────────────┘
└──────────────────────────────┘
```

### Trust boundaries

1. **Device**: untrusted. Holds only the user's session token (Keychain) and their own data. Never holds provider keys, system prompts, or other users' data.
2. **Worker**: trusted. The only component with the Supabase service-role key and AI provider keys (Cloudflare secrets). It decides model, token limits, retrieval, and records usage.
3. **Database**: enforces ownership with row-level security even for direct client access (Supabase exposes PostgREST), so a Worker bug cannot by itself expose another user's rows to the client SDK.
4. **Retrieved documents and web content**: untrusted *data*. Fenced and sanitized before reaching the model (see `SECURITY.md`).

## Repository layout

```
hvacmind-ai/
├── README.md  CLAUDE.md  CHANGELOG.md
├── docs/                     architecture, roadmap, schema, API, safety, testing, cost …
├── backend/
│   ├── src/contracts/        API v1 types + SSE encoding (source of truth)
│   ├── src/providers/        AIProvider interface, router (fallback, kill switch), mock
│   ├── src/prompt/           server-side system prompt, retrieval fencing, mode suggestion
│   ├── src/usage/            cost estimation, quota decisions
│   ├── test/                 node:test unit tests
│   └── supabase/
│       ├── migrations/       SQL migrations (schema, RLS, functions, storage)
│       └── tests/            plain-Postgres harness: migrations + RLS + retrieval tests
├── ios/
│   ├── project.yml           XcodeGen spec (generates HVACMind.xcodeproj)
│   ├── Packages/HVACMindCore platform-neutral Swift: domain, provider protocol, mock,
│   │                         SSE parser, Markdown parser, attachment policy, mode suggester
│   ├── HVACMind/             app: App, Persistence (SwiftData), Services, Design, Features/*
│   └── HVACMindTests/        app-level tests (view model, persistence, attachments)
└── .github/workflows/ci.yml  backend tests on Linux, iOS build + tests on macOS
```

The Cloudflare Worker (`backend/worker/`) is added in Phase 2 and imports `backend/src/*` unchanged.

## iOS app

- **Layers**: `Features/*` (SwiftUI views + `@Observable` view models) → `Services` (ConversationStore, AttachmentStore) → `Persistence` (SwiftData models) and `HVACMindCore` (no UI frameworks).
- **Dependency injection**: `AppDependencies` is the composition root, injected via `.environment`. Swapping `MockChatProvider` for the Phase 2 `RemoteChatProvider` is a one-line change there.
- **Provider protocol**: `ChatStreamingProvider.stream(_:) -> AsyncThrowingStream<ChatStreamEvent, Error>`. Cancellation is structured: cancelling the consuming task terminates the stream, which cancels the producer.
- **Persistence**: SwiftData records with client-generated UUIDs that become server ids when sync arrives (no id remapping). Attachment bytes are files in Application Support with `completeFileProtection`, excluded from backup; records store only file names.
- **Images**: downscaled to ≤2048 px and re-encoded as JPEG, which strips EXIF/GPS.
- **Markdown**: block parsing in `HVACMindCore` (testable, tolerant of half-streamed text); inline styling via `AttributedString(markdown:)`. No third-party dependencies.
- **Layout**: phone-first slide-over sidebar. iPad (future) moves to `NavigationSplitView`; views already cap content width at 760 pt.

## Backend (Phase 2+)

- **Chat request path**: authenticate JWT → load entitlements + quota counters → validate/size-limit body → persist user message (idempotent on `client_message_id`) → suggest/confirm mode → (if needed) extract equipment info and call `search_document_chunks` → assemble system prompt (`buildSystemPrompt`) → `routeStream` to a provider → stream SSE to client while buffering → persist assistant message, citations, `usage_events` → audit if relevant.
- **Provider router**: ordered configs per purpose (`chat_simple`, `chat_complex`, `vision`, `embedding`, `title`) from `ai_provider_configurations`; skips disabled configs and those whose secret is absent; falls back only before the first token; per-call timeout; global `AI_DISABLED` switch and daily spend cap.
- **Retrieval**: hybrid reciprocal-rank fusion of Postgres full-text, pgvector cosine and exact normalized model-number match. Only current versions of active documents with `license_status = 'permitted'` and an unexpired `internal_retrieval` grant are eligible, enforced inside the SQL function.
- **Citations** are written by the Worker from the chunk rows it actually passed to the model; users cannot insert citations (RLS).

## Key decisions

| Decision | Choice | Why |
|---|---|---|
| Xcode project | XcodeGen `project.yml` | Reviewable text diffs, no merge conflicts in `.pbxproj`, reproducible in CI. |
| Swift language mode | Swift 5 + targeted strict concurrency | Swift 6 mode adopted once the codebase is verified on Xcode; low risk to switch later. |
| Enum-like DB columns | `text` + `CHECK` | Values can evolve with a simple migration; PG enums are painful to alter. |
| Embedding dimension | 1536 | Matches common low-cost embedding models; changing it is a planned migration (see `KNOWLEDGE_BASE.md`). |
| Conversation storage | Local first, sync in Phase 2 | Phase 1 must run with zero paid services. |
| Assistant messages | Written only by backend | Prevents forged "AI said" content and forged citations. |
| Shared contracts | TypeScript source of truth, Swift mirror + tests on both sides | Catch drift with the same fixture tests (SSE, mode suggestion). |

## Architectural risks

| Risk | Impact | Mitigation |
|---|---|---|
| Model fabricates specs, fault codes, part numbers | Safety + liability | Retrieval-first answers, citation only from retrieved chunks, "could not verify" rule, eval set with fabrication traps, reviewer gate before high-risk features ship. |
| Document licensing | Legal | `license_status` + `document_permissions` enforced in SQL; ingestion only from authorized sources; removal deletes chunks and embeddings. |
| Prompt injection via manuals/web | Model hijack, data leak | Fenced untrusted context, tag neutralization, no tool access to user data from retrieved text, output citation validation. |
| AI cost runaway | Financial | Per-user quotas, max output tokens, global daily spend cap, kill switch, cheap model for simple turns, usage tracked from day one. |
| Single-provider dependency | Availability, pricing | Provider abstraction + router + per-purpose configs; mock provider for dev. |
| Hazardous advice (gas, electrical, refrigerant) | Physical harm | `SAFETY_POLICY.md`, safety evals, refusal to bypass safety devices, qualified-professional boundaries. |
| Image-only "diagnosis" | Wrong repairs | Prompt rule to separate observation from interpretation; UI labels; no defect claims from images alone. |
| User repair reports polluting knowledge | Bad knowledge spreads | Consent + reviewer workflow; reports never auto-verified. |
| Unverifiable iOS build in this environment | Integration bugs | macOS CI job builds and tests every PR. |
| Embedding model change | Re-index cost | Store `embedding_model` per chunk; migration path documented. |
