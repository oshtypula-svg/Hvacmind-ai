# Roadmap

Each phase ends with tests passing in CI, `DEVELOPMENT_STATUS.md` updated, and a phase report. A phase does not start until the previous one is verified.

## Phase 0: Architecture and planning ✅ (this PR)
- Project structure, architecture, schema (+ RLS), API contracts, provider interface, testing strategy, cost/credential list, safety policy.
- Exit: docs reviewed by owner; DB and TS tests green.

## Phase 1: Native iOS foundation ✅ code complete, pending Xcode verification
- SwiftUI app: home, slide-over sidebar, chat with streaming Markdown (tables, code, formulas), local SwiftData history, search/rename/delete/save, attachments (camera, photos, PDF), settings (theme, units, default mode), light/dark, mock streaming provider.
- Exit: app builds and tests pass on macOS CI and owner's Xcode; owner runs it on Simulator/device.

## Phase 2: Backend and AI (code complete 2026-12-01; deploy pending owner setup)
1. Create Supabase project (approval), apply migrations, verify RLS on a branch.
2. Cloudflare Worker: `/v1/me`, conversations CRUD, `/v1/chat/stream` with SSE, cancel endpoint, request ids, structured errors, size limits, rate limiting (Durable Object or KV counter).
3. One real provider adapter (recommendation: Anthropic, Haiku 5.5 for simple + Sonnet 5.5 for diagnostics), plus the mock adapter for staging.
4. Usage events, quotas, spend cap, kill switch.
5. iOS: Sign in with Apple via Supabase Auth, Keychain token storage, `RemoteChatProvider`, conversation sync.
- Exit: end-to-end chat on TestFlight-less dev build; abuse/quota tests; no secrets in app binary (verified by string scan in CI).

## Phase 3: Technical knowledge (code complete 2026-12-24; first documents wait on owner permission records)
1. Admin ingestion CLI/Worker job: upload authorized PDF → validate → extract text per page (preserve page numbers) → detect manufacturer/models/doc type/revision → chunk by section → embed → store; duplicate detection by SHA-256; version history; removal.
2. Licensing workflow: `license_status` + `document_permissions`; nothing is retrievable without an `internal_retrieval` grant.
3. Hybrid retrieval wired into chat; citations UI (expandable references with page, revision, link).
4. Initial collection: a small set of Lennox and Carrier documents **with documented permission**.
5. Citation-accuracy and fabrication evals.
- Exit: retrieval evals pass thresholds; every citation maps to a retrieved chunk.

## Phase 4: Equipment and diagnostics (code complete 2026-12-24; needs HVAC professional review before release)
- Nameplate scanner (Apple Vision OCR on device) → field extraction with confidence → user confirmation → equipment library.
- Photo and PDF analysis via multimodal provider, observation vs interpretation labeling.
- Structured diagnostic sessions: state machine, measurements with units, findings classification, resolve + repair outcome, consented repair-case submission + reviewer queue.
- Exit: diagnostic-state tests; HVAC professional review of diagnostic flows before release.

## Phase 5: Professional tools
- Calculation engine (deterministic, unit-tested): Ohm's law, power, superheat/subcooling (requires licensed/authorized P-T data), ΔT, sensible heat, airflow, BTU conversions, duct sizing, velocity, static pressure, preliminary load estimate (clearly not Manual J), ventilation. Enable Engineering mode.
- Learning mode (lessons, quizzes, scenarios), voice dictation (Speech framework), diagnostic reports (PDF export).

## Phase 6: Commercial preparation
- StoreKit 2 subscriptions, server-side verification (App Store Server API), restore, entitlements.
- Privacy controls: data export, account deletion end-to-end, retention settings UI.
- Security testing, prompt-injection red-team, technical validation by qualified HVAC professionals, privacy policy + terms (legal review), App Store assets, TestFlight beta.

## Future
iPad (NavigationSplitView), web app, Android, real-time voice, live camera assistance, company accounts (Business plan), EstiFast integration, advanced commercial HVAC knowledge, advanced engineering tools, optional self-hosted open-weight models (provider adapter `self_hosted`).
