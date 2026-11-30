# API contracts (v1)

Source of truth: `backend/src/contracts/api.ts` (types) and `backend/src/contracts/sse.ts` (stream framing). The Swift client mirrors the stream contract in `HVACMindCore` (`ChatStreamEvent`, `SSEParser`), and both sides test against the same wire fixtures.

## General

- Base URL: `https://api.<domain>/v1` (Cloudflare Worker). HTTPS only.
- Auth: `Authorization: Bearer <Supabase access token>` on every endpoint. Tokens are verified in the Worker (JWT signature, expiry, audience); the user id comes only from the token.
- Every response carries `x-request-id` (also in error bodies). Clients may send `x-client-request-id` for correlation.
- Request bodies: JSON, max 64 KB (chat content max 20,000 chars). Larger → `413 payload_too_large`. Attachments never go through the Worker (signed upload URLs).
- Timestamps ISO-8601 UTC; ids UUID; pagination by opaque `cursor`.
- Idempotency: chat uses `client_message_id`; create endpoints accept client-generated `id`.
- Versioning: breaking changes go to `/v2`; additive fields are allowed in v1 and clients must ignore unknown fields and unknown SSE event types.

### Errors

```json
{ "error": { "code": "quota_exceeded", "message": "Daily limit reached. Resets at 12:00 AM.", "request_id": "req_…", "retryable": false } }
```

| HTTP | code | retryable |
|---|---|---|
| 400 | `validation_failed` (with `details[]`) | no |
| 401 | `unauthenticated` | no (refresh token, then retry) |
| 402 | `quota_exceeded` | no |
| 403 | `forbidden` | no |
| 404 | `not_found` | no |
| 409 | `conflict` | no |
| 413 / 415 | `payload_too_large` / `unsupported_media_type` | no |
| 429 | `rate_limited` (+ `retry_after_seconds`, `Retry-After` header) | yes |
| 500 | `internal` | yes |
| 503 | `provider_unavailable`, `ai_disabled` | yes |
| 504 | `provider_timeout` | yes |

Messages never include stack traces, secrets, provider raw errors, or other users' data.

## Endpoints

| Method & path | Purpose | Body → Response |
|---|---|---|
| `GET /v1/me` | Validate auth, get role + entitlements | → `Me` |
| `POST /v1/chat/stream` | Send a message, stream the reply | `ChatStreamRequest` → `text/event-stream` |
| `POST /v1/chat/{request_id}/cancel` | Stop generation | → `ChatCancelResponse` |
| `GET /v1/conversations` | List (cursor, `saved` filter) | → `Page<Conversation>` |
| `POST /v1/conversations` | Create | `CreateConversationRequest` → `Conversation` |
| `GET /v1/conversations/{id}` | Fetch with messages | → `Conversation & {messages}` |
| `PATCH /v1/conversations/{id}` | Rename, save, change mode | `UpdateConversationRequest` → `Conversation` |
| `DELETE /v1/conversations/{id}` | Delete with messages/attachments | → 204 |
| `GET /v1/conversations/search?q=` | Full-text search over own messages | → `Page<ConversationSearchHit>` |
| `POST /v1/attachments` | Reserve upload, get signed URL | `CreateAttachmentRequest` → `CreateAttachmentResponse` |
| `POST /v1/attachments/{id}/complete` | Verify size/type/hash after upload | → `Attachment` |
| `DELETE /v1/attachments/{id}` | Delete | → 204 |
| `POST /v1/equipment/scan-results` | Normalize on-device OCR output, match manufacturer/model | `NameplateScanResult` → `NameplateScanReview` |
| `GET/POST /v1/equipment`, `GET/PATCH/DELETE /v1/equipment/{id}` | Equipment library | `UserEquipment` |
| `POST /v1/documents/search` | Hybrid document search (Pro) | `DocumentSearchRequest` → `DocumentSearchHit[]` |
| `POST /v1/diagnostics`, `GET/PATCH /v1/diagnostics/{id}` | Diagnostic sessions | session + `DiagnosticState` |
| `POST /v1/diagnostics/{id}/measurements` | Add measurement | `MeasurementInput` → measurement |
| `POST /v1/diagnostics/{id}/resolve` | Record final repair/outcome, optionally share (consent) | `ResolveDiagnosticRequest` |
| `POST /v1/messages/{id}/feedback` | 👍/👎 | `FeedbackRequest` → 204 |
| `POST /v1/subscriptions/verify` | Verify StoreKit 2 signed transaction | `VerifySubscriptionRequest` → `Entitlements` |
| `GET /v1/usage` | Usage vs limits | → `UsageSummary` |
| `POST /v1/account/export` | Request data export | → 202 |
| `DELETE /v1/account` | Delete account and all private data | → 202 |

## Chat streaming

`POST /v1/chat/stream` responds `200 text/event-stream`. Pre-stream failures (auth, validation, quota) return normal JSON errors. Each frame:

```
event: <type>
data: <json>

```

Event order: `meta` → (`mode_suggestion`)? → `delta`* interleaved with `citation`* → `usage` → `done`. On mid-stream failure: `error` then the stream closes. Comment lines (`: keep-alive`) are sent every 15 s.

| Event | Data |
|---|---|
| `meta` | `request_id, user_message_id, assistant_message_id, mode, mode_was_suggested, provider, model, is_mock` |
| `delta` | `text` (append verbatim) |
| `citation` | `citation: Citation` (only for chunks actually retrieved for this request) |
| `mode_suggestion` | `mode, reason` |
| `usage` | `input_tokens, output_tokens` |
| `done` | `finish_reason`: `stop` \| `length` \| `cancelled` \| `error` \| `content_filter` |
| `error` | `error: ApiError.error` |

Cancellation: closing the connection or calling the cancel endpoint aborts the provider request; the partial reply is saved with status `stopped` and the tokens generated are billed to usage.

Edit/regenerate: `replaces_message_id` (edit-and-resend: server soft-truncates later messages) or `regenerate: true` (replace last assistant reply).
