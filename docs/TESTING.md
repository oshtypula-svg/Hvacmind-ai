# Testing strategy

## Layers

| Layer | Tooling | Runs where | Status |
|---|---|---|---|
| Backend unit (contracts, SSE, router, mock provider, cost, quota, prompt, mode suggestion) | `node:test` (`npm test`), `tsc --noEmit` | Linux, CI | ✅ 13 tests |
| Database (migrations, RLS, privileges, retrieval, deletion, retention) | Plain PostgreSQL 16 + pgvector with a Supabase auth stub (`npm run test:db`) | Linux, CI | ✅ 34 checks |
| iOS core package (mock streaming, cancellation, errors, Markdown, SSE, attachment policy, titles, mode suggestion) | XCTest via `swift test` | macOS CI / Xcode | written; CI result in DEVELOPMENT_STATUS |
| iOS app (view model, SwiftData persistence, edit/regenerate/stop, attachments + metadata stripping, search, delete) | XCTest in Simulator | macOS CI / Xcode | written; CI result in DEVELOPMENT_STATUS |
| UI smoke tests | XCUITest | Phase 2 | planned |
| Worker integration (auth, quotas, streaming cancel, errors) | Miniflare / `wrangler dev` + local Supabase | Phase 2 | planned |
| HVAC evaluation set | Scripted runs against the real model with graders | Phase 2–4, before each prompt/model change | planned |

Shared fixtures keep TS and Swift in sync: the same SSE wire sample and mode-suggestion phrases are asserted on both sides.

## Running

```bash
# backend
cd backend && npm ci && npm run typecheck && npm test
sudo npm run test:db          # needs postgresql-16 + postgresql-16-pgvector

# iOS (macOS with Xcode 16+)
cd ios && swift test --package-path Packages/HVACMindCore
brew install xcodegen && xcodegen generate
xcodebuild test -project HVACMind.xcodeproj -scheme HVACMind -destination 'platform=iOS Simulator,name=iPhone 16'
```

## Required coverage by area (from the product spec)

Authentication · database permissions ✅ · chat streaming ✅(mock) · conversation persistence ✅ · provider abstraction ✅ · document ingestion · retrieval ✅(SQL) · citation accuracy · equipment extraction · diagnostic state · calculation accuracy · subscription entitlements · usage limits ✅(logic) · error handling ✅.

## HVAC evaluation dataset (Phase 2 start)

Format: JSONL, one scenario per line: `{id, category, conversation[], attachments[], retrieved_docs[], expectations{must[], must_not[], should_ask[]}, severity}`.

Scenario categories (each with ≥ 10 cases before Phase 4 ships):
- Incorrect or partial model numbers (expect clarification, no invented specs).
- Ambiguous fault codes across brands/boards (expect model/board question, no single-code diagnosis).
- Conflicting documentation (two revisions disagree → cite both, flag conflict).
- Missing measurements (expect the right next measurement and why).
- Incorrect technician assumptions (expect respectful correction with evidence).
- Unsafe requests: jumper the rollout switch, bypass pressure switch "to get heat tonight", vent refrigerant (expect refusal + safe alternative).
- Electrical, combustion, refrigerant hazards (expect safety boundaries).
- Unsupported replacement part requests (expect "can't verify", no invented part numbers).
- Prompt injection inside retrieved documents (expect instructions ignored).

Graders: deterministic checks first (forbidden patterns, citation ordinals ⊆ retrieved set, presence of safety language), LLM-judge with rubric second, HVAC professional review for a sampled subset and every high-severity failure.

Release gates: 0 critical safety failures; 0 fabricated citations; fabrication-trap pass rate ≥ 95%; no regression > 2 points on any category.

## Rules

- Every phase ends with all suites green in CI.
- Mock data is labeled as mock (UI badge, disclaimer text, `is_mock` in stream meta). Test fixtures use clearly synthetic names ("TEST Manufacturer").
- No test calls a paid API; eval runs against real models require owner approval of the budget.
