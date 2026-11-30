# Development status

_Last updated: 2026-11-30 · Version 0.1.0 · Phases 0 and 1_

## Summary

| Phase | Status |
|---|---|
| 0 Architecture and planning | ✅ Complete, awaiting owner review |
| 1 Native iOS foundation | ✅ Code complete; builds and all tests pass on CI (iOS Simulator, Xcode 16 / iOS 26 runtime). Awaiting owner hands-on check in Xcode. |
| 2 Backend and AI | Not started (needs owner approval to create Supabase/Cloudflare/AI provider accounts) |
| 3–6 | Not started |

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

## Test results (CI run on commit `d26a86e`)

| Suite | Result |
|---|---|
| Backend typecheck + unit tests | ✅ 13/13 |
| Database migrations + RLS/retrieval/deletion | ✅ 34/34 |
| `HVACMindCore` (swift test, macOS) | ✅ 15/15 |
| App unit tests (`ChatViewModelTests`, iOS Simulator) | ✅ 10/10 |
| UI smoke tests with screenshots (light + dark) | ✅ 2/2 |

Screenshots are attached to each CI run as the `ios-screenshots` artifact (Actions tab → run → Artifacts).

## Pending tasks

- Owner: run the app in Xcode on a simulator and a device, review look and feel.
- Owner decisions for Phase 2: AI provider to start with, Supabase + Cloudflare account creation, domain.
- App icon and brand assets (placeholder icon set is empty).

## Known issues / limitations

- Auto-scroll follows streaming output even if the user scrolls up mid-stream (improve with scroll-position tracking in Phase 2).
- Editing a message drops the attachments of the edited message (re-attach to resend).
- Markdown: inline LaTeX (`$…$`) renders as plain text; display formulas render in a styled monospace/serif block, not typeset math.
- Phone layout only (`TARGETED_DEVICE_FAMILY = 1`); iPad layout planned.
- No sync, accounts or real AI yet by design.
- Local data is not encrypted beyond iOS Data Protection (adequate for Phase 1; revisit for sensitive customer data).

## Technical decisions (log)

| Date | Decision |
|---|---|
| 2026-11-30 | Private GitHub repo `hvacmind-ai`; XcodeGen instead of committed `.xcodeproj`. |
| 2026-11-30 | Platform-neutral `HVACMindCore` Swift package for testable logic. |
| 2026-11-30 | Text + CHECK instead of Postgres enums; RLS forced on all tables; assistant messages and citations backend-only. |
| 2026-11-30 | Conservative default plan limits (Free 20 req/day; Pro 100 req/day, 750k output tokens/month) pending real usage data. |
| 2026-11-30 | Swift 5 language mode with targeted strict concurrency. |
