# HVACMind AI

**Your senior technician. Always available.**

HVACMind AI is a specialized technical assistant for HVAC professionals: residential and commercial technicians, refrigeration techs, installers, apprentices, engineers and business owners. It combines a conversational interface with authorized manufacturer documentation, structured diagnostics, equipment scanning and deterministic engineering calculators. Owned by Aurora Development Group LLC.

> **Status: Phase 1 prototype.** The iOS app runs fully offline with a clearly labeled **mock** AI provider. No real AI, backend, or paid service is connected yet. See [DEVELOPMENT_STATUS](docs/DEVELOPMENT_STATUS.md).

## Repository

| Path | What |
|---|---|
| `ios/` | SwiftUI app (`HVACMind/`), platform-neutral Swift package (`Packages/HVACMindCore`), tests, XcodeGen spec |
| `backend/` | API contracts, AI provider abstraction, Supabase migrations and database tests (Cloudflare Worker arrives in Phase 2) |
| `docs/` | Architecture, roadmap, schema, API, AI instructions, knowledge base, security, safety, testing, cost |

## Run the iOS app

Requirements: a Mac with Xcode 16 or later. No accounts or API keys needed.

```bash
brew install xcodegen          # one time
cd ios
xcodegen generate              # creates HVACMind.xcodeproj
open HVACMind.xcodeproj
```

Choose the **HVACMind** scheme and an iPhone simulator, then Run (⌘R). Tests: ⌘U.
To run on your own iPhone, select your Apple ID team under *Signing & Capabilities* (a free Apple ID works for personal testing; builds expire after 7 days).

## Run backend tests

```bash
cd backend
npm ci
npm run typecheck && npm test
sudo npm run test:db   # needs PostgreSQL 16 + pgvector installed locally
```

## Documentation

[Architecture](docs/ARCHITECTURE.md) · [Roadmap](docs/ROADMAP.md) · [Development status](docs/DEVELOPMENT_STATUS.md) · [Database schema](docs/DATABASE_SCHEMA.md) · [API contracts](docs/API_CONTRACTS.md) · [AI system prompt](docs/AI_SYSTEM_PROMPT.md) · [Knowledge base](docs/KNOWLEDGE_BASE.md) · [Security](docs/SECURITY.md) · [Safety policy](docs/SAFETY_POLICY.md) · [Testing](docs/TESTING.md) · [Cost management](docs/COST_MANAGEMENT.md) · [Changelog](CHANGELOG.md)

## Principles

- No fabricated technical information. Answers cite retrieved, authorized documents or say they could not be verified.
- Safety first: never help bypass safety devices; hazardous work gets clear boundaries.
- No provider lock-in: the backend chooses models behind one interface; keys never ship in the app.
- Costs near zero during development; nothing paid without owner approval.

© Aurora Development Group LLC. All rights reserved.
