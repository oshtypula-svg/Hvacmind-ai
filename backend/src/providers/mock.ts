import { ProviderError, type AIProvider, type GenerateRequest, type ProviderStreamEvent } from "./types.ts";

/**
 * Development-only provider. Produces clearly-labelled placeholder text so the
 * whole pipeline (streaming, cancellation, usage, persistence) can be exercised
 * with zero API spend. It NEVER produces technical HVAC claims.
 */
export const MOCK_DISCLAIMER =
  "**Mock response (development only).** This text is generated locally without an AI model and is not HVAC guidance.";

export interface MockOptions {
  chunkDelayMs?: number;
  /** Fail the first N calls, to test fallback. */
  failFirst?: number;
}

export class MockProvider implements AIProvider {
  readonly id = "mock" as const;
  readonly isMock = true;
  private calls = 0;
  private readonly opts: MockOptions;

  constructor(opts: MockOptions = {}) {
    this.opts = opts;
  }

  supportsImages(): boolean { return true; }
  supportsDocuments(): boolean { return true; }

  async *stream(_model: string, req: GenerateRequest): AsyncIterable<ProviderStreamEvent> {
    this.calls += 1;
    if (this.opts.failFirst && this.calls <= this.opts.failFirst) {
      throw new ProviderError("mock failure", "mock", "unavailable", true);
    }
    const lastUser = [...req.turns].reverse().find((t) => t.role === "user");
    const userText = lastUser?.content.flatMap((p) => (p.type === "text" ? [p.text] : [])).join(" ") ?? "";
    const attachments = lastUser?.content.filter((p) => p.type !== "text").length ?? 0;
    const text = buildMockReply(userText, attachments);
    const words = text.split(/(?<=\s)/);
    let emitted = 0;
    for (const w of words) {
      if (req.signal.aborted) {
        yield { type: "usage", inputTokens: estimateTokens(userText), outputTokens: emitted };
        yield { type: "finish", reason: "cancelled" };
        return;
      }
      if (emitted >= req.maxOutputTokens) {
        yield { type: "usage", inputTokens: estimateTokens(userText), outputTokens: emitted };
        yield { type: "finish", reason: "length" };
        return;
      }
      if (this.opts.chunkDelayMs) await new Promise((r) => setTimeout(r, this.opts.chunkDelayMs));
      emitted += 1;
      yield { type: "delta", text: w };
    }
    yield { type: "usage", inputTokens: estimateTokens(userText), outputTokens: emitted };
    yield { type: "finish", reason: "stop" };
  }

  async embed(_model: string, texts: string[]): Promise<number[][]> {
    // Deterministic pseudo-embeddings for tests only.
    return texts.map((t) => {
      const v = new Array(1536).fill(0);
      for (let i = 0; i < t.length; i++) v[i % 1536] += t.charCodeAt(i) / 1000;
      return v;
    });
  }
}

export function buildMockReply(userText: string, attachmentCount: number): string {
  const preview = userText.trim().slice(0, 120);
  return [
    MOCK_DISCLAIMER,
    "",
    `You asked: "${preview}${userText.length > 120 ? "…" : ""}"`,
    attachmentCount > 0 ? `\nAttachments received: ${attachmentCount}.` : "",
    "",
    "When a real provider is configured, this is where the answer streams in. Formatting check:",
    "",
    "| Item | Status |",
    "|---|---|",
    "| Streaming | working |",
    "| Markdown table | rendered |",
    "",
    "- Bullet one",
    "- Bullet two",
  ].join("\n");
}

/** Rough token estimate (≈4 chars/token) used only when a provider doesn't report usage. */
export function estimateTokens(text: string): number {
  return Math.ceil(text.length / 4);
}
