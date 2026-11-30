# CLAUDE.md

Guidance for AI coding agents working in this repository.

## Product

HVACMind AI: specialized HVAC technical assistant (iOS first, backend on Cloudflare Workers + Supabase). Full requirements live in the owner's master spec; the docs in `docs/` capture the decisions. Read `docs/ARCHITECTURE.md` and `docs/DEVELOPMENT_STATUS.md` before changing anything.

## Hard rules

- Never add fake functionality or fabricated HVAC data (fault codes, model numbers, specs, part numbers, citations). Mock data must be labeled mock in code and UI. Test fixtures use obviously synthetic names ("TEST Manufacturer").
- Never put API keys or secrets in the app, repo, or database rows. Keys are Cloudflare Worker secrets; the DB stores only secret *names*.
- Never purchase services, create paid accounts, deploy production infrastructure, or ingest third-party documents at scale without the owner's explicit approval.
- Implement one phase at a time (`docs/ROADMAP.md`); update `docs/DEVELOPMENT_STATUS.md` and `CHANGELOG.md` at each milestone.
- Safety rules in `docs/SAFETY_POLICY.md` are product requirements.

## Layout and commands

- iOS: `ios/project.yml` (XcodeGen; `.xcodeproj` is generated, not committed). Pure logic goes in `ios/Packages/HVACMindCore` (no UIKit/SwiftUI/SwiftData) so it's testable with `swift test`. App code: `ios/HVACMind/{App,Persistence,Services,Design,Features/*}`.
- Backend: `backend/src` (TypeScript, Node 22 type stripping, no build step for tests). `npm run typecheck`, `npm test`, `npm run test:db`.
- Contracts: `backend/src/contracts/api.ts` is the source of truth. Mirror changes in `HVACMindCore` and `docs/API_CONTRACTS.md`; keep the shared SSE and mode-suggestion fixtures passing on both sides.
- Migrations: add new files in `backend/supabase/migrations/` (never edit applied ones after deployment); every new table gets RLS + policies + tests in `rls_test.sql`.
- System prompt: change `backend/src/prompt/systemPrompt.ts` and `docs/AI_SYSTEM_PROMPT.md` together and bump the version.

## Verification

- The Linux cloud environment has no Swift toolchain. iOS code is verified by the `iOS (build + unit tests)` job in `.github/workflows/ci.yml` (macOS runner). Do not claim iOS code compiles unless that job (or Xcode) passed.
- Swift style: Swift 5 language mode with targeted strict concurrency; `@Observable` view models on the main actor; dependency injection via `AppDependencies`.
