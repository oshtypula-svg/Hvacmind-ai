# Changelog

All notable changes to this project. Format based on Keep a Changelog; versions follow the iOS marketing version.

## [0.2.0] - 2026-12-01 (in progress)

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
