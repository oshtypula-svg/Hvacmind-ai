# Cost management, external services and credentials

Principle: development costs stay near zero; nothing is purchased, deployed or signed up for without the owner's approval. Every price below is an estimate to verify at purchase time.

## External services

| Service | Needed for | Phase | Free option | Paid trigger (estimate) | Credential | Approval needed |
|---|---|---|---|---|---|---|
| Apple Developer Program | Running on your own iPhone beyond 7-day free provisioning, TestFlight, App Store, StoreKit testing in sandbox | 1 (optional), 6 (required) | Xcode + free Apple ID runs the app on the Simulator and on a personal device (re-sign every 7 days) | $99/year | Apple ID / team, signing certs (in Xcode, never in repo) | **Yes** |
| GitHub | Code, CI | 0 | Private repos free; Actions includes 2,000 min/month on private repos, macOS minutes count 10× (≈200 macOS min) | Only if CI exceeds the free allowance (default spending limit is $0, so it stops instead of billing) | Existing account | No |
| Supabase | Postgres, auth, storage, pgvector | 2 | Free tier: small DB and storage; free projects pause after a period of inactivity | Pro plan (≈$25/month) at launch for backups, no pausing | Project URL, anon key (client-safe), **service-role key (Worker secret only)** | **Yes** to create the project |
| Cloudflare Workers | API backend | 2 | Free plan: daily request quota, CPU-time limits | Workers Paid (≈$5/month) if limits are hit or for longer CPU time | API token for deploys (CI secret), Worker secrets for keys | **Yes** to create the account/deploy |
| AI provider (one to start) | Chat, vision | 2 | None for production use; the mock provider covers development | Pay per token (below). Set a hard monthly budget in the provider console | Provider API key → Worker secret | **Yes** |
| Embeddings provider | Vector search | 3 | Full-text + model-number search work without embeddings | Pay per token; small at our document volume | API key → Worker secret | **Yes** |
| Domain + email | Privacy policy URL, support email, Sign in with Apple relay | 6 | — | ≈$10–20/year | Registrar account | **Yes** |
| Legal review | Privacy policy, terms, safety disclaimers | 6 | — | Varies | — | **Yes** |
| Error monitoring (optional) | Crash/error reports | 6 | Several have free tiers | Varies | DSN | Yes |

Nothing here is required for Phase 1, which runs entirely offline with the mock provider.

## AI model pricing (Anthropic, cached 2026-11-03; verify before relying on it)

| Model | Use | Input $/1M tokens | Output $/1M tokens |
|---|---|---|---|
| Claude Haiku 5.5 (`claude-haiku-5-5`) | Simple Q&A, titles, mode routing | $0.10 | $0.50 |
| Claude Sonnet 5.5 (`claude-sonnet-5-5`) | Diagnostics, research with documents, vision | $2.00 | $10.00 |
| Claude Opus 5.5 (`claude-opus-5-5`) | Hard multi-step diagnostics (sparingly) | $4.00 | $20.00 |

OpenAI and Gemini have comparable tiers; prices change often, so they are configured per row in `ai_provider_configurations` (input/output cost per 1M tokens) rather than hard-coded. The router records `estimated_cost_usd` on every request from those columns.

## Per-request estimates

A typical field question with retrieved context: ~4,000 input tokens (system prompt + history + excerpts) and ~500 output tokens.

| Model | Cost per turn |
|---|---|
| Haiku 5.5 | ≈ $0.00065 |
| Sonnet 5.5 | ≈ $0.013 |
| Opus 5.5 | ≈ $0.026 |

Images add input tokens (roughly 1–2k per downscaled photo); PDFs add per page.

## Monthly estimates per user

| Profile | Assumption | Estimated AI cost / month |
|---|---|---|
| Free user | 5 turns/day, Haiku only | ≈ $0.10 |
| Pro, typical | 20 turns/day, 70% Haiku / 30% Sonnet | ≈ $2.60 |
| Pro, heavy | 100 turns/day cap, 50/50 | ≈ $20 |
| Pro, worst case | hits 750k output-token monthly cap on Sonnet | ≈ $20 |

At a proposed $19.99/month (before Apple's 15–30% commission), typical Pro usage is healthy, but a heavy user at the cap roughly breaks even. That is why the seed limits in `plan_limits` are conservative (Pro: 100 requests/day, 750k output tokens/month) and why "unlimited" is never offered. Revisit after beta usage data.

Infrastructure at early scale (hundreds of users) is expected to fit Supabase Pro (≈$25) + Workers Paid (≈$5) per month.

## Controls built in from day one

- **Usage tracking**: `usage_events` row per AI call: provider, model, tokens in/out, images, estimated cost, request id.
- **Per-user quotas**: daily requests, monthly output tokens, daily image analyses, daily document searches (`plan_limits`, editable without deploys). Decision logic: `backend/src/usage/cost.ts` `checkQuota`.
- **Max response length**: `max_output_tokens` per plan and per provider config; the router takes the smaller.
- **Context management** (Phase 2): send the last N turns plus a running diagnostic-state summary instead of full history; cap retrieved excerpts (≤ 8 chunks, ≤ ~3k tokens).
- **Global daily spend cap**: `checkQuota` rejects all AI calls once today's total estimated spend reaches the cap (Worker env var).
- **Emergency shutdown**: `AI_DISABLED=true` Worker variable stops every provider call immediately (`AIDisabledError` → HTTP 503 `ai_disabled`).
- **Model tiering**: `chat_simple` (Haiku-class) by default; escalate to `chat_complex` for diagnostic mode, attachments, or retrieval-heavy turns.
- **Caching**: stable system prompt first so provider prompt caching applies; cache identical document searches briefly.
- **Abuse protection**: per-IP and per-user rate limits, request size limits, auth required for every AI endpoint, App Attest considered for Phase 6.
- **Provider-side budget**: set a monthly hard limit in each provider console as a last line of defense.
