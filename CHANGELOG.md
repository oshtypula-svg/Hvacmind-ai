# Changelog

All notable changes to this project. Format based on Keep a Changelog; versions follow the iOS marketing version.

## [0.1.0] - 2026-11-30

### Added
- **Phase 0**: architecture, roadmap, schema, API contracts, AI system prompt, knowledge-base, security, safety, testing and cost documentation.
- Supabase migrations: 25 tables with forced row-level security, ownership and admin policies, licensing-gated hybrid retrieval function (full-text + pgvector + exact model number), retention purge, storage buckets.
- Database test harness (plain PostgreSQL + pgvector) with 34 permission/retrieval/deletion checks.
- Backend TypeScript: API v1 contract types, SSE encoder/decoder, provider-neutral `AIProvider` interface, router with fallback, timeouts and emergency shutdown, mock provider, cost estimation and quota decisions, server-side system prompt builder with prompt-injection fencing, mode suggestion. 13 unit tests.
- **Phase 1** iOS prototype (SwiftUI, iOS 17+): home screen with suggested actions, slide-over sidebar (search, recent, saved, rename, delete, workspace links), streaming chat with Markdown (tables, code blocks, formulas), stop/regenerate/edit/copy/share/feedback, local SwiftData history, camera/photo/PDF attachments with compression and metadata stripping, settings (theme, units, default mode, delete all), light and dark mode, labeled mock streaming provider.
- `HVACMindCore` Swift package with 15 unit tests; app-level tests for the chat view model, persistence and attachments.
- GitHub Actions CI: backend on Linux, iOS build and tests on macOS.
