# Security and privacy

## Principles

- Provider API keys, the Supabase service-role key and signing material never appear in the app, the repo, logs, or database rows. They live in Cloudflare Worker secrets (and CI secrets for deploy tokens).
- Least privilege: the iOS app only ever holds the user's own session token.
- Defense in depth: Worker authorization **and** Postgres RLS (forced on every table, tested).
- Private customer data (conversations, photos, equipment, locations) is never used for model training or shared knowledge without explicit, revocable consent (`user_preferences.consent_*`, default off).

## Implemented in Phase 0/1

| Area | Control | Where |
|---|---|---|
| Data isolation | RLS on all tables, owner policies, link-ownership checks, forced RLS, `anon` revoked | `20261130000002_rls_and_functions.sql`, tested in `rls_test.sql` (34 checks) |
| Privilege escalation | Users cannot change `app_role` (trigger); cannot write assistant messages, citations, usage, subscriptions | same |
| Licensed content | Raw chunks admin-only; retrieval function service-role only; license gate inside SQL | same |
| Storage paths | Attachment rows must point inside the user's own folder; bucket policies by folder | migrations 0002/0003 |
| Secrets in DB | Provider config stores only secret *names* (regex-validated) | `ai_provider_configurations` |
| Prompt injection | Retrieved text fenced, tag look-alikes neutralized, explicit data-not-instructions framing | `systemPrompt.ts` (+ tests) |
| Local files (iOS) | Attachments in Application Support with `NSFileProtectionComplete`, excluded from backup | `AttachmentStore.swift` |
| Image metadata | Re-encode to JPEG on import (drops EXIF/GPS) — tested | `AttachmentStore.swift`, `ChatViewModelTests` |
| File validation | MIME allowlist, size limits, PDF magic bytes + PDFKit parse, attachment count | `AttachmentPolicy.swift` |
| Git hygiene | `.gitignore` blocks `.env`, `.dev.vars`, keys | `.gitignore` |

## Planned (Phase 2+)

- **Auth**: Supabase Auth (Sign in with Apple first). Access token in Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), refresh handled by the client; never in UserDefaults.
- **Transport**: HTTPS only (ATS default), HSTS on the API domain. Certificate pinning evaluated, not default.
- **Worker**: JWT verification on every request; input validation (schema) and body size limits; per-user and per-IP rate limits; request ids; provider timeouts; structured errors without internals.
- **Logging**: no message content, attachment content, or tokens in logs. Log ids, sizes, timings, error codes. Audit log for admin actions, document removal, role changes, account deletion.
- **Prompt injection, output side**: validate citation ordinals; strip links/markup not from retrieved sources; the model has no tools that can read other users' data; web research results are treated like documents (fenced, cited, never followed as instructions).
- **Uploads**: signed upload URLs (10-min expiry), server-side verification of size/MIME/hash on `complete`, malware scanning for documents before ingestion.
- **Abuse**: quotas, spend cap, kill switch; App Attest/DeviceCheck in Phase 6.
- **Account deletion**: deletes auth user (cascade), Storage folder, and revokes sessions; data export as JSON.
- **Retention**: per-user retention days → `purge_expired_conversations()` daily via pg_cron.
- **Admin access**: admins can manage the knowledge base but RLS does not grant admins access to users' conversations; support access to user data would require an explicit, audited mechanism.
- **Secrets rotation**: provider keys rotated on suspicion or staff change; Worker supports two keys during rotation.

## Before launch

- Privacy policy and terms of service drafted, then legal review (data collected, purposes, retention, AI processors, deletion, children, US state privacy laws).
- App Store privacy "nutrition label" and AI disclosure.
- Third-party security review / penetration test of the API.
- Dependency and secret scanning in CI.

## Reporting

Security issues: report privately to the owner (contact to be added before launch). Do not open public issues.
