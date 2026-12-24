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
| `GET/POST /v1/diagnostics`, `GET/PATCH /v1/diagnostics/{id}` | Diagnostic sessions | session + `DiagnosticState` |
| `POST /v1/diagnostics/{id}/steps`, `PATCH /v1/diagnostics/{id}/steps/{step_id}` | Add a step, record its result/finding | step |
| `POST /v1/diagnostics/{id}/measurements` | Add measurement | `MeasurementInput` → measurement |
| `POST /v1/diagnostics/{id}/resolve` | Record final repair/outcome, optionally share (consent) | `ResolveDiagnosticRequest` |
| `GET/PATCH /v1/preferences` | User preferences incl. `consent_share_repairs` | preferences |
| `GET /v1/review/repair-cases`, `POST /v1/review/repair-cases/{id}` | Reviewer queue (reviewer/admin only) | approve / reject / needs_info |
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

## Phase 2 implementation notes (v1, 2026-12-01)

Implemented in `backend/src/worker`: `GET /v1/health` (no auth), `GET /v1/me`, `GET /v1/usage`,
conversations CRUD, `POST /v1/chat/stream`, `POST /v1/chat/{request_id}/cancel`, `POST /v1/messages/{id}/feedback`.
Not yet implemented (return 404): conversation search (the app searches locally), attachments, equipment,
documents, diagnostics, subscriptions, account export/deletion.

Chat stream behaviour:
- `conversation_id` may be new: the conversation is created for the caller on the first message.
- `client_message_id` becomes the user message's id. Re-sending the same id with the same text is a retry
  (the earlier reply is replaced); the same id with different text is `409 conflict`.
- `regenerate: true` replaces the last reply to the last user message (`content` ignored).
- `replaces_message_id` deletes the edited message and everything after it, then answers the new text.
- `attachment_ids` is rejected with `400 validation_failed` until server-side image/PDF analysis ships.
- `mode: "engineering"` is rejected until the deterministic calculators exist.
- Order of checks before any AI call: kill switch (`503 ai_disabled`) → burst limit (`429`) →
  global daily spend cap (`503 provider_unavailable`, `retry-after: 3600`) → plan quota (`402 quota_exceeded`).
- If no provider can start, the response is a plain JSON error (`503`/`504`), not an SSE stream.
- Errors after streaming began arrive as an `error` event followed by `done` with `finish_reason: "error"`.
- Cancel: closing the connection always stops generation and saves the partial reply as `stopped`.
  The cancel endpoint works when it reaches the same Worker instance and returns `cancelled: false` otherwise.

## Phase 3 implementation notes (v1, 2026-12-24)

- `citation` events are sent after the last `delta` and before `usage`/`done`, one per cited excerpt, ordered by ordinal. They are only sent for `[n]` markers that map to an excerpt the server passed to the model. `document_chunk_id` is included for reference; clients may ignore it.
- A Research-mode answer with no valid citation ends with one extra `delta` carrying a "not backed by a cited manufacturer document" notice.
- `GET /v1/conversations/{id}` returns `citations` on assistant messages (saved snapshot: still renders if the document is later removed; `document_chunk_id` becomes null then).
- `research: true` on `POST /v1/chat/stream` forces retrieval in any mode.
- The saved assistant `content` has invalid citation markers removed, so it can differ slightly from the streamed text.

## Phase 4 implementation notes (v1, 2026-12-24)

- Upload flow: `POST /v1/attachments` `{kind, mime_type, byte_size, sha256, conversation_id?}` → `{attachment, upload: {url, token, expires_in}}`. The client `PUT`s the bytes to `upload.url` with no Authorization header, then calls `POST /v1/attachments/{id}/complete`. On a size, signature or hash mismatch the server deletes the row and file and returns 400. Allowed: `image/jpeg`, `image/png`, `application/pdf`; size limit from the plan (`max_attachment_bytes`, default 10 MB).
- `POST /v1/chat/stream` accepts up to 6 `attachment_ids` (ready, unlinked or already on the same message). They are linked to the user message. A regenerate reuses the message's attachments. With attachments the request is routed to the diagnostic model; it needs image quota (402 `quota_exceeded` when the plan allows none or the day's limit is reached).
- `user_equipment_id` / `diagnostic_session_id` on the chat request link the conversation; a linked session defaults the mode to `diagnostic`. The server reads both under the caller's RLS.
- `POST /v1/equipment/scan-results` `{lines, fields}` → `{fields, matched_manufacturer_id, matched_equipment_model_id, warnings}`. Field keys are snake_case (`model_number`, `serial_number`, …); each field has `value`, `unit?`, `confidence`, `source`.
- `POST /v1/equipment` with `confirmed: true` sets `confirmed_at`.
- Measurements are validated per type (allowed units, non-negative where physical); 400 `validation_failed` with a message otherwise.
- Session status: `open → resolved | abandoned`, `abandoned → open`; resolved is final (409). Steps and measurements need an open session.
- `POST /v1/diagnostics/{id}/resolve` `{final_repair, repair_outcome, share_as_repair_case}`: sharing requires `consent_share_repairs` (400 `validation_failed` otherwise) and creates a `repair_cases` row with status `submitted`. Symptoms and repair text are anonymized; no serial number or location is copied. `submitted_by` is stored on the row for access control; reviewers work from the case content.
- Cron `15 7 * * *` runs `purge_expired_conversations` and `purge_orphan_attachments('24 hours')`, deleting the returned Storage objects.
