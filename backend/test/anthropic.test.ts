import { test } from "node:test";
import assert from "node:assert/strict";
import Anthropic from "@anthropic-ai/sdk";
import { AnthropicProvider, mapError, toBase64, type AnthropicLike } from "../src/providers/anthropic.ts";
import { ProviderError, type GenerateRequest, type ProviderStreamEvent } from "../src/providers/types.ts";

function fakeClient(events: Anthropic.MessageStreamEvent[], capture: { params?: Anthropic.MessageStreamParams } = {}, failWith?: unknown): AnthropicLike {
  return {
    messages: {
      stream(params) {
        capture.params = params;
        return (async function* () {
          for (const e of events) yield e;
          if (failWith) throw failWith;
        })();
      },
    },
  };
}

const usage = (input: number, output: number) => ({ input_tokens: input, output_tokens: output, cache_creation_input_tokens: 0, cache_read_input_tokens: 5 });
const start = { type: "message_start", message: { usage: usage(100, 1) } } as unknown as Anthropic.MessageStreamEvent;
const text = (t: string) => ({ type: "content_block_delta", index: 0, delta: { type: "text_delta", text: t } }) as unknown as Anthropic.MessageStreamEvent;
const thinking = { type: "content_block_delta", index: 0, delta: { type: "thinking_delta", thinking: "hidden" } } as unknown as Anthropic.MessageStreamEvent;
const end = (stop: string, output = 42) => ({ type: "message_delta", delta: { stop_reason: stop }, usage: { ...usage(100, output) } }) as unknown as Anthropic.MessageStreamEvent;

const req = (o: Partial<GenerateRequest> = {}): GenerateRequest => ({
  system: "SYSTEM", turns: [{ role: "user", content: [{ type: "text", text: "Hi" }] }], maxOutputTokens: 4000, signal: new AbortController().signal, ...o,
});
async function collect(it: AsyncIterable<ProviderStreamEvent>) { const out: ProviderStreamEvent[] = []; for await (const e of it) out.push(e); return out; }

test("streams only text (never thinking), reports usage incl. cache reads, maps finish", async () => {
  const cap: { params?: Anthropic.MessageStreamParams } = {};
  const p = new AnthropicProvider({ client: fakeClient([start, thinking, text("Check "), text("the flame sensor."), end("end_turn")], cap) });
  const evs = await collect(p.stream("claude-haiku-5-5", req({ effort: "low" })));
  assert.deepEqual(evs, [
    { type: "delta", text: "Check " }, { type: "delta", text: "the flame sensor." },
    { type: "usage", inputTokens: 105, outputTokens: 42 }, { type: "finish", reason: "stop" },
  ]);
  assert.equal(cap.params?.model, "claude-haiku-5-5");
  assert.deepEqual(cap.params?.thinking, { type: "adaptive" });
  assert.deepEqual(cap.params?.output_config, { effort: "low" });
  assert.equal(cap.params?.max_tokens, 4000);
  assert.deepEqual(cap.params?.cache_control, { type: "ephemeral" });
});

test("max_tokens maps to length; refusal after text maps to content_filter", async () => {
  const a = await collect(new AnthropicProvider({ client: fakeClient([start, text("x"), end("max_tokens")]) }).stream("m", req()));
  assert.deepEqual(a.at(-1), { type: "finish", reason: "length" });
  const b = await collect(new AnthropicProvider({ client: fakeClient([start, text("x"), end("refusal")]) }).stream("m", req()));
  assert.deepEqual(b.at(-1), { type: "finish", reason: "content_filter" });
});

test("refusal before any text is a retryable error so the router can fall back", async () => {
  const p = new AnthropicProvider({ client: fakeClient([start, end("refusal", 0)]) });
  await assert.rejects(collect(p.stream("m", req())), (e: unknown) => e instanceof ProviderError && e.kind === "refused" && e.retryable);
});

test("cancellation yields usage and a cancelled finish", async () => {
  const ac = new AbortController();
  const p = new AnthropicProvider({ client: fakeClient([start, text("a")], {}, new Anthropic.APIUserAbortError()) });
  const out: ProviderStreamEvent[] = [];
  for await (const e of p.stream("m", req({ signal: ac.signal }))) { out.push(e); if (e.type === "delta") ac.abort(); }
  assert.deepEqual(out.at(-1), { type: "finish", reason: "cancelled" });
});

test("SDK errors map to provider error kinds", () => {
  const h = new Headers();
  assert.equal(mapError(new Anthropic.RateLimitError(429, undefined, "x", h)).kind, "rate_limit");
  assert.equal(mapError(new Anthropic.AuthenticationError(401, undefined, "x", h)).kind, "auth");
  assert.equal(mapError(new Anthropic.InternalServerError(500, undefined, "x", h)).kind, "unavailable");
  const bad = mapError(new Anthropic.BadRequestError(400, undefined, "x", h));
  assert.equal(bad.kind, "bad_request");
  assert.equal(bad.retryable, false);
  assert.equal(mapError(new Anthropic.APIConnectionTimeoutError()).kind, "timeout");
});

test("images and PDFs are sent as base64 blocks", async () => {
  const cap: { params?: Anthropic.MessageStreamParams } = {};
  const p = new AnthropicProvider({ client: fakeClient([start, end("end_turn")], cap) });
  await collect(p.stream("m", req({ turns: [{ role: "user", content: [
    { type: "image", mimeType: "image/jpeg", data: new Uint8Array([1, 2, 3]) },
    { type: "document", mimeType: "application/pdf", data: new Uint8Array([4]) },
    { type: "text", text: "what is this" },
  ] }] })));
  const content = cap.params?.messages[0]?.content as Anthropic.ContentBlockParam[];
  assert.deepEqual(content.map((b) => b.type), ["image", "document", "text"]);
  assert.equal(toBase64(new Uint8Array([1, 2, 3])), "AQID");
});
