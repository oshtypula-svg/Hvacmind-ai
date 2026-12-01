import Anthropic from "@anthropic-ai/sdk";
import { ProviderError, type AIProvider, type ContentPart, type GenerateRequest, type ProviderStreamEvent } from "./types.ts";

/**
 * Anthropic adapter (Claude). Runs only inside the Worker; the key comes from the
 * Worker secret named in ai_provider_configurations.secret_name.
 *
 * Behaviour:
 * - Streams text deltas; thinking is adaptive (the model decides) and its text is never shown.
 * - A refusal BEFORE any text is raised as a retryable ProviderError so the router can try the
 *   next configured model; a refusal after text started ends the answer with "content_filter"
 *   (we never splice two models' output into one answer).
 * - Cancellation: the request's AbortSignal is passed to the SDK, which aborts the HTTP stream.
 */

/** Minimal surface of the SDK we use; lets tests inject a fake client. */
export interface AnthropicLike {
  messages: { stream(params: Anthropic.MessageStreamParams, options?: { signal?: AbortSignal }): AsyncIterable<Anthropic.MessageStreamEvent> };
}

export interface AnthropicProviderOptions {
  apiKey?: string;
  client?: AnthropicLike;
}

export class AnthropicProvider implements AIProvider {
  readonly id = "anthropic" as const;
  readonly isMock = false;
  private readonly client: AnthropicLike;

  constructor(opts: AnthropicProviderOptions) {
    if (opts.client) this.client = opts.client;
    else if (opts.apiKey) this.client = new Anthropic({ apiKey: opts.apiKey, maxRetries: 1 });
    else throw new Error("AnthropicProvider needs an apiKey or a client");
  }

  supportsImages(): boolean { return true; }
  supportsDocuments(): boolean { return true; }

  async *stream(model: string, req: GenerateRequest): AsyncIterable<ProviderStreamEvent> {
    const params: Anthropic.MessageStreamParams = {
      model,
      max_tokens: req.maxOutputTokens,
      system: [{ type: "text", text: req.system }],
      messages: req.turns.map((t) => ({ role: t.role, content: t.content.map(toBlock) })),
      thinking: { type: "adaptive" },
      output_config: { effort: req.effort ?? "medium" },
      // Automatic prompt caching: repeated turns of one conversation reuse the cached prefix.
      cache_control: { type: "ephemeral" },
    };

    let inputTokens = 0;
    let outputTokens = 0;
    let emittedText = false;
    let stopReason: Anthropic.StopReason | null = null;

    try {
      for await (const ev of this.client.messages.stream(params, { signal: req.signal })) {
        switch (ev.type) {
          case "message_start": {
            const u = ev.message.usage;
            inputTokens = u.input_tokens + (u.cache_creation_input_tokens ?? 0) + (u.cache_read_input_tokens ?? 0);
            outputTokens = u.output_tokens;
            break;
          }
          case "content_block_delta":
            if (ev.delta.type === "text_delta" && ev.delta.text.length > 0) {
              emittedText = true;
              yield { type: "delta", text: ev.delta.text };
            }
            break;
          case "message_delta":
            outputTokens = ev.usage.output_tokens;
            if (ev.usage.input_tokens !== null && ev.usage.input_tokens !== undefined) {
              inputTokens = ev.usage.input_tokens + (ev.usage.cache_creation_input_tokens ?? 0) + (ev.usage.cache_read_input_tokens ?? 0);
            }
            stopReason = ev.delta.stop_reason ?? stopReason;
            break;
          default:
            break;
        }
      }
    } catch (e) {
      if (req.signal.aborted) {
        yield { type: "usage", inputTokens, outputTokens };
        yield { type: "finish", reason: "cancelled" };
        return;
      }
      throw mapError(e);
    }

    if (stopReason === "refusal" && !emittedText) {
      throw new ProviderError("model declined the request", "anthropic", "refused", true);
    }
    yield { type: "usage", inputTokens, outputTokens };
    yield { type: "finish", reason: mapStop(stopReason) };
  }
}

function mapStop(r: Anthropic.StopReason | null): "stop" | "length" | "content_filter" {
  switch (r) {
    case "max_tokens":
    case "model_context_window_exceeded":
      return "length";
    case "refusal":
      return "content_filter";
    default:
      return "stop";
  }
}

export function mapError(e: unknown): ProviderError {
  if (e instanceof ProviderError) return e;
  if (e instanceof Anthropic.APIUserAbortError) return new ProviderError("cancelled", "anthropic", "cancelled", false);
  if (e instanceof Anthropic.APIConnectionTimeoutError) return new ProviderError("timeout", "anthropic", "timeout", true);
  if (e instanceof Anthropic.APIConnectionError) return new ProviderError("connection failed", "anthropic", "unavailable", true);
  if (e instanceof Anthropic.AuthenticationError || e instanceof Anthropic.PermissionDeniedError)
    return new ProviderError("provider rejected credentials", "anthropic", "auth", true);
  if (e instanceof Anthropic.RateLimitError) return new ProviderError("provider rate limited", "anthropic", "rate_limit", true);
  if (e instanceof Anthropic.InternalServerError) return new ProviderError("provider unavailable", "anthropic", "unavailable", true);
  if (e instanceof Anthropic.BadRequestError || e instanceof Anthropic.NotFoundError)
    return new ProviderError("provider rejected the request", "anthropic", "bad_request", false);
  if (e instanceof Anthropic.APIError) return new ProviderError(`provider error ${String(e.status)}`, "anthropic", "unavailable", true);
  return new ProviderError(e instanceof Error ? e.message : String(e), "anthropic", "unavailable", true);
}

function toBlock(p: ContentPart): Anthropic.ContentBlockParam {
  switch (p.type) {
    case "text":
      return { type: "text", text: p.text };
    case "image":
      return { type: "image", source: { type: "base64", media_type: p.mimeType as "image/jpeg" | "image/png" | "image/gif" | "image/webp", data: toBase64(p.data) } };
    case "document":
      return { type: "document", source: { type: "base64", media_type: "application/pdf", data: toBase64(p.data) } };
  }
}

export function toBase64(bytes: Uint8Array): string {
  let bin = "";
  const chunk = 0x8000;
  for (let i = 0; i < bytes.length; i += chunk) bin += String.fromCharCode(...bytes.subarray(i, i + chunk));
  return btoa(bin);
}
