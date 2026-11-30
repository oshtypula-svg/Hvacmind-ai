/**
 * HVACMind AI — API v1 contracts (shared source of truth).
 *
 * The Swift client mirrors these types in ios/Packages/HVACMindCore/Sources/HVACMindCore/API.
 * Any change here is a contract change: bump docs/API_CONTRACTS.md and keep v1 backward compatible.
 * All timestamps are ISO-8601 UTC strings. All ids are UUID strings.
 */

export const API_VERSION = "v1" as const;

// ---------------------------------------------------------------------------
// Shared enums
// ---------------------------------------------------------------------------

export const AI_MODES = ["ask", "diagnostic", "research", "learning", "engineering"] as const;
export type AIMode = (typeof AI_MODES)[number];

export type UnitSystem = "imperial" | "metric";
export type MessageRole = "user" | "assistant";
export type MessageStatus = "streaming" | "complete" | "stopped" | "error";
export type AttachmentKind = "image" | "pdf";
export type Plan = "free" | "pro" | "business";

// ---------------------------------------------------------------------------
// Errors — every non-2xx response has this body.
// ---------------------------------------------------------------------------

export const ERROR_CODES = [
  "unauthenticated",       // 401: missing/invalid/expired token
  "forbidden",             // 403: authenticated but not allowed
  "not_found",             // 404
  "validation_failed",     // 400: body/params invalid; `details` lists fields
  "payload_too_large",     // 413
  "unsupported_media_type",// 415
  "rate_limited",          // 429: `retry_after_seconds` set
  "quota_exceeded",        // 402: plan quota used up; upgrade or wait for reset
  "provider_unavailable",  // 503: all configured AI providers failed or are disabled
  "provider_timeout",      // 504
  "ai_disabled",           // 503: emergency shutdown switch is on
  "conflict",              // 409: e.g. idempotency key reused with different body
  "internal",              // 500
] as const;
export type ErrorCode = (typeof ERROR_CODES)[number];

export interface ApiError {
  error: {
    code: ErrorCode;
    message: string;           // safe for display; never contains secrets or other users' data
    request_id: string;        // also returned as the `x-request-id` header
    retryable: boolean;
    retry_after_seconds?: number;
    details?: { field: string; issue: string }[];
  };
}

// ---------------------------------------------------------------------------
// Chat streaming — POST /v1/chat/stream  (response: text/event-stream)
// ---------------------------------------------------------------------------

export interface ChatStreamRequest {
  conversation_id: string;           // created client-side (UUID) or via POST /v1/conversations
  client_message_id: string;         // idempotency key for the user message
  content: string;                   // 1..20_000 chars
  attachment_ids?: string[];         // ids from POST /v1/attachments (max 6)
  mode?: AIMode;                     // omitted = server suggests a mode
  research?: boolean;                // force retrieval / research behaviour
  replaces_message_id?: string;      // edit-and-resend of an earlier user message
  regenerate?: boolean;              // regenerate the last assistant reply (content ignored)
  user_equipment_id?: string;
  diagnostic_session_id?: string;
  unit_system?: UnitSystem;
}

/** Server-sent events. Each SSE frame is `event: <type>\ndata: <json>\n\n`. */
export type ChatStreamEvent =
  | { type: "meta"; request_id: string; user_message_id: string; assistant_message_id: string;
      mode: AIMode; mode_was_suggested: boolean; provider: string; model: string; is_mock: boolean }
  | { type: "delta"; text: string }
  | { type: "citation"; citation: Citation }
  | { type: "mode_suggestion"; mode: AIMode; reason: string }
  | { type: "usage"; input_tokens: number; output_tokens: number }
  | { type: "done"; finish_reason: FinishReason }
  | { type: "error"; error: ApiError["error"] };

export type FinishReason = "stop" | "length" | "cancelled" | "error" | "content_filter";

/**
 * Cancellation: the client closes the HTTP connection, or calls
 * POST /v1/chat/{request_id}/cancel. The server stops the provider request,
 * saves the partial reply with status "stopped", and records usage for tokens generated.
 */
export interface ChatCancelResponse { request_id: string; cancelled: boolean }

// ---------------------------------------------------------------------------
// Citations — only ever produced from chunks actually retrieved for this request.
// ---------------------------------------------------------------------------

export interface Citation {
  ordinal: number;                 // [1], [2] ... as referenced in the answer text
  manufacturer: string | null;
  document_title: string;
  document_revision: string | null;
  page_number: number | null;
  section_title: string | null;
  source_url: string | null;
  document_chunk_id: string | null;
}

// ---------------------------------------------------------------------------
// Conversations
// ---------------------------------------------------------------------------

export interface Conversation {
  id: string;
  title: string;
  mode: AIMode;
  is_saved: boolean;
  user_equipment_id: string | null;
  diagnostic_session_id: string | null;
  last_message_at: string;
  created_at: string;
  updated_at: string;
}

export interface Message {
  id: string;
  conversation_id: string;
  role: MessageRole;
  content: string;
  status: MessageStatus;
  mode: AIMode | null;
  replaces_message_id: string | null;
  attachments: Attachment[];
  citations: Citation[];
  feedback: -1 | 1 | null;
  created_at: string;
}

export interface Page<T> { items: T[]; next_cursor: string | null }

// GET    /v1/conversations?cursor=&limit=&saved=          -> Page<Conversation>
// POST   /v1/conversations      CreateConversationRequest  -> Conversation
// GET    /v1/conversations/{id}                            -> Conversation & { messages: Message[] }
// PATCH  /v1/conversations/{id} UpdateConversationRequest  -> Conversation
// DELETE /v1/conversations/{id}                            -> 204 (messages, attachments, citations removed)
// GET    /v1/conversations/search?q=&cursor=               -> Page<ConversationSearchHit>
export interface CreateConversationRequest { id?: string; title?: string; mode?: AIMode }
export interface UpdateConversationRequest { title?: string; is_saved?: boolean; mode?: AIMode }
export interface ConversationSearchHit { conversation: Conversation; snippet: string; message_id: string }

// ---------------------------------------------------------------------------
// Attachments (two-step upload; bytes never pass through the Worker)
// POST   /v1/attachments           CreateAttachmentRequest -> CreateAttachmentResponse
// PUT    <upload_url>              raw bytes (Supabase Storage signed URL, expires in 10 min)
// POST   /v1/attachments/{id}/complete                     -> Attachment (server validates type/size/hash)
// DELETE /v1/attachments/{id}                              -> 204
// ---------------------------------------------------------------------------

export interface CreateAttachmentRequest {
  kind: AttachmentKind;
  mime_type: "image/jpeg" | "image/png" | "image/heic" | "application/pdf";
  byte_size: number;          // validated against plan_limits.max_attachment_bytes
  sha256: string;             // hex; verified on /complete
}
export interface CreateAttachmentResponse { attachment_id: string; upload_url: string; expires_at: string }
export interface Attachment {
  id: string; kind: AttachmentKind; mime_type: string; byte_size: number;
  width: number | null; height: number | null; page_count: number | null;
  download_url: string | null; // short-lived signed URL
}

// ---------------------------------------------------------------------------
// Equipment
// POST /v1/equipment/scan-results  NameplateScanResult -> NameplateScanReview (server-side normalization only;
//                                   OCR happens on-device with Apple Vision)
// GET/POST /v1/equipment, GET/PATCH/DELETE /v1/equipment/{id}
// ---------------------------------------------------------------------------

export interface NameplateField { value: string; unit?: string; confidence: number; source: "scan" | "manual" }
export interface NameplateScanResult {
  raw_text_lines: string[];
  fields: Partial<Record<NameplateFieldKey, NameplateField>>;
}
export type NameplateFieldKey =
  | "manufacturer" | "model_number" | "serial_number" | "voltage" | "phase" | "frequency_hz"
  | "refrigerant_type" | "refrigerant_charge" | "heating_capacity" | "cooling_capacity"
  | "rla" | "lra" | "fla" | "mca" | "mocp" | "manufacture_date";
export interface NameplateScanReview {
  fields: Partial<Record<NameplateFieldKey, NameplateField>>;
  matched_manufacturer_id: string | null;
  matched_equipment_model_id: string | null;
  warnings: string[]; // e.g. "Serial number date decoding not available for this manufacturer"
}
export interface UserEquipment {
  id: string; nickname: string | null; manufacturer_name: string | null; model_number: string | null;
  serial_number: string | null; equipment_type: string | null; location_label: string | null;
  nameplate: Partial<Record<NameplateFieldKey, NameplateField>>; confirmed_at: string | null;
  created_at: string; updated_at: string;
}

// ---------------------------------------------------------------------------
// Documents — POST /v1/documents/search (Pro)
// ---------------------------------------------------------------------------

export interface DocumentSearchRequest {
  query: string;
  manufacturer_ids?: string[];
  document_types?: string[];
  model_numbers?: string[];
  limit?: number; // 1..20
}
export interface DocumentSearchHit { citation: Citation; excerpt: string; score: number }

// ---------------------------------------------------------------------------
// Diagnostics
// POST /v1/diagnostics, GET/PATCH /v1/diagnostics/{id},
// POST /v1/diagnostics/{id}/measurements, POST /v1/diagnostics/{id}/resolve
// ---------------------------------------------------------------------------

export type MeasurementType =
  | "voltage_ac" | "voltage_dc" | "resistance" | "current" | "capacitance" | "temperature"
  | "static_pressure" | "refrigerant_pressure" | "superheat" | "subcooling" | "flame_signal"
  | "airflow" | "gas_pressure" | "other";
export interface MeasurementInput {
  measurement_type: MeasurementType; value: number; unit: string;
  measurement_point?: string; notes?: string; step_id?: string;
}
export interface DiagnosticState {
  confirmed_findings: string[];
  possible_causes: { cause: string; supporting_evidence: string[]; citation_ordinals: number[] }[];
  unverified_assumptions: string[];
  required_tests: { test: string; purpose: string }[];
}
export interface ResolveDiagnosticRequest {
  final_repair: string;
  repair_outcome: "fixed" | "partially_fixed" | "not_fixed" | "unknown";
  share_as_repair_case: boolean; // requires consent_share_repairs; goes to reviewer queue, never auto-verified
}

// ---------------------------------------------------------------------------
// Feedback, subscription, usage, account
// ---------------------------------------------------------------------------

// POST /v1/messages/{id}/feedback
export interface FeedbackRequest {
  rating: -1 | 1;
  reason?: "incorrect" | "unsafe" | "fabricated" | "unhelpful" | "too_long" | "missing_citation" | "helpful" | "other";
  comment?: string;
}

// POST /v1/subscriptions/verify   body: StoreKit 2 signed transaction (JWS); server verifies with Apple
export interface VerifySubscriptionRequest { signed_transaction: string }
export interface Entitlements {
  plan: Plan; status: "active" | "in_grace_period" | "in_billing_retry" | "expired" | "revoked" | "none";
  expires_at: string | null;
  limits: { daily_chat_requests: number | null; daily_image_analyses: number | null; max_output_tokens: number };
}

// GET /v1/usage  -> UsageSummary
export interface UsageSummary {
  plan: Plan;
  today: { chat_requests: number; image_analyses: number; document_searches: number };
  month: { output_tokens: number };
  resets_at: string;
}

// GET /v1/me -> auth validation; DELETE /v1/account -> 202; POST /v1/account/export -> 202 (emailed link)
export interface Me { user_id: string; display_name: string | null; app_role: "user" | "reviewer" | "admin"; entitlements: Entitlements }
