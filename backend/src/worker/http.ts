import type { ApiError, ErrorCode } from "../contracts/api.ts";

const STATUS: Record<ErrorCode, number> = {
  unauthenticated: 401, forbidden: 403, not_found: 404, validation_failed: 400, payload_too_large: 413,
  unsupported_media_type: 415, rate_limited: 429, quota_exceeded: 402, provider_unavailable: 503,
  provider_timeout: 504, ai_disabled: 503, conflict: 409, internal: 500,
};
const RETRYABLE = new Set<ErrorCode>(["rate_limited", "provider_unavailable", "provider_timeout", "ai_disabled", "internal"]);

/** Thrown anywhere in a handler; converted to the standard error body. */
export class HttpError extends Error {
  readonly code: ErrorCode;
  readonly details: { field: string; issue: string }[] | undefined;
  readonly retryAfterSeconds: number | undefined;
  constructor(code: ErrorCode, message: string, opts: { details?: { field: string; issue: string }[]; retryAfterSeconds?: number } = {}) {
    super(message);
    this.name = "HttpError";
    this.code = code;
    this.details = opts.details;
    this.retryAfterSeconds = opts.retryAfterSeconds;
  }
  get status(): number { return STATUS[this.code]; }
}

export function errorBody(code: ErrorCode, message: string, requestId: string, extra: { details?: { field: string; issue: string }[]; retryAfterSeconds?: number } = {}): ApiError {
  const err: ApiError["error"] = { code, message, request_id: requestId, retryable: RETRYABLE.has(code) };
  if (extra.retryAfterSeconds !== undefined) err.retry_after_seconds = extra.retryAfterSeconds;
  if (extra.details) err.details = extra.details;
  return { error: err };
}

export function json(body: unknown, requestId: string, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "x-request-id": requestId, "cache-control": "no-store" },
  });
}

export function noContent(requestId: string): Response {
  return new Response(null, { status: 204, headers: { "x-request-id": requestId } });
}

export function errorResponse(e: unknown, requestId: string): Response {
  if (e instanceof HttpError) {
    const res = json(errorBody(e.code, e.message, requestId, { details: e.details, retryAfterSeconds: e.retryAfterSeconds }), requestId, e.status);
    if (e.retryAfterSeconds !== undefined) res.headers.set("retry-after", String(e.retryAfterSeconds));
    return res;
  }
  // Never leak internals: log the type only, return a generic message.
  console.error(JSON.stringify({ level: "error", request_id: requestId, error: e instanceof Error ? e.name : "unknown" }));
  return json(errorBody("internal", "Something went wrong. Please try again.", requestId), requestId, 500);
}

export const MAX_JSON_BODY_BYTES = 64 * 1024;

/** Reads and parses a JSON object body with a hard size limit. */
export async function readJson(req: Request): Promise<Record<string, unknown>> {
  const type = req.headers.get("content-type") ?? "";
  if (!type.toLowerCase().startsWith("application/json")) throw new HttpError("unsupported_media_type", "Expected application/json.");
  const declared = Number(req.headers.get("content-length") ?? "0");
  if (declared > MAX_JSON_BODY_BYTES) throw new HttpError("payload_too_large", "Request body is too large.");
  const text = await req.text();
  if (new TextEncoder().encode(text).byteLength > MAX_JSON_BODY_BYTES) throw new HttpError("payload_too_large", "Request body is too large.");
  let parsed: unknown;
  try { parsed = JSON.parse(text); } catch { throw new HttpError("validation_failed", "Body is not valid JSON."); }
  if (parsed === null || typeof parsed !== "object" || Array.isArray(parsed)) throw new HttpError("validation_failed", "Body must be a JSON object.");
  return parsed as Record<string, unknown>;
}

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
export const isUuid = (v: unknown): v is string => typeof v === "string" && UUID_RE.test(v);

export function newRequestId(): string {
  return `req_${crypto.randomUUID().replace(/-/g, "")}`;
}
