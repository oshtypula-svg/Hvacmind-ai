/**
 * AI provider abstraction. The Worker talks ONLY to this interface; each vendor
 * (OpenAI, Anthropic, Gemini, self-hosted) is an adapter. Keys come from Worker
 * secrets resolved by name and never leave the backend.
 */

export type ProviderId = "mock" | "openai" | "anthropic" | "gemini" | "self_hosted";
export type ModelPurpose = "chat_simple" | "chat_complex" | "vision" | "embedding" | "title";

export interface ProviderModelConfig {
  provider: ProviderId;
  model: string;
  purpose: ModelPurpose;
  enabled: boolean;
  priority: number;                 // lower first; next enabled entry is the fallback
  secretName: string | null;        // e.g. "ANTHROPIC_API_KEY" — resolved from env at call time
  maxOutputTokens: number;
  timeoutMs: number;
  inputCostPerMTokUsd: number;
  outputCostPerMTokUsd: number;
}

/** Content parts are provider-neutral; adapters translate them. */
export type ContentPart =
  | { type: "text"; text: string }
  | { type: "image"; mimeType: string; data: Uint8Array }
  | { type: "document"; mimeType: "application/pdf"; data: Uint8Array };

export interface ChatTurn { role: "user" | "assistant"; content: ContentPart[] }

export interface GenerateRequest {
  system: string;
  /** Short label of the route (e.g. mode) — adapters may use it to pick effort. Never user text. */
  effort?: "low" | "medium" | "high";                   // server-assembled; clients never supply system text
  turns: ChatTurn[];
  maxOutputTokens: number;
  temperature?: number;
  signal: AbortSignal;              // cancellation from client disconnect / cancel endpoint / timeout
}

export type ProviderStreamEvent =
  | { type: "delta"; text: string }
  | { type: "usage"; inputTokens: number; outputTokens: number }
  | { type: "finish"; reason: "stop" | "length" | "cancelled" | "content_filter" };

export type ProviderErrorKind = "auth" | "rate_limit" | "timeout" | "unavailable" | "bad_request" | "cancelled" | "refused";

export class ProviderError extends Error {
  readonly provider: ProviderId;
  readonly kind: ProviderErrorKind;
  readonly retryable: boolean;
  constructor(message: string, provider: ProviderId, kind: ProviderErrorKind, retryable: boolean) {
    super(message);
    this.name = "ProviderError";
    this.provider = provider;
    this.kind = kind;
    this.retryable = retryable;
  }
}

export interface AIProvider {
  readonly id: ProviderId;
  readonly isMock: boolean;
  supportsImages(model: string): boolean;
  supportsDocuments(model: string): boolean;
  /** Streams text deltas. MUST stop promptly when `signal` aborts and emit finish("cancelled"). */
  stream(model: string, req: GenerateRequest): AsyncIterable<ProviderStreamEvent>;
  embed?(model: string, texts: string[], signal: AbortSignal): Promise<number[][]>;
}
