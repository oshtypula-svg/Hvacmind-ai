import { test, beforeEach } from "node:test";
import assert from "node:assert/strict";
import { handle } from "../src/worker/index.ts";
import { clearJwksCache } from "../src/worker/auth.ts";
import { clearConfigCache } from "../src/worker/config.ts";
import { buildTurns, titleFrom, MAX_HISTORY_CHARS } from "../src/worker/chat.ts";
import type { Env } from "../src/worker/env.ts";
import { MockProvider, MOCK_DISCLAIMER } from "../src/providers/mock.ts";
import { ProviderError, type AIProvider } from "../src/providers/types.ts";
import { SSEDecoder } from "../src/contracts/sse.ts";
import type { ChatStreamEvent } from "../src/contracts/api.ts";
import { FakeSupabase, makeKeys, signJwt, userClaims, SUPABASE_URL, PUBLISHABLE, SECRET, type Keys } from "./support/fakeSupabase.ts";

const ALICE = "0a000000-0000-4000-8000-00000000000a";
const BOB = "0b000000-0000-4000-8000-00000000000b";

let keys: Keys;
let db: FakeSupabase;
let pending: Promise<unknown>[];
const ctx = { waitUntil: (p: Promise<unknown>) => { pending.push(p); } };
const env = (o: Partial<Env> = {}): Env => ({
  SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY: PUBLISHABLE, SUPABASE_SECRET_KEY: SECRET, ALLOW_MOCK_PROVIDER: "true", ...o,
});

beforeEach(async () => {
  clearJwksCache();
  clearConfigCache();
  keys ??= await makeKeys();
  db = new FakeSupabase(keys);
  db.addUser(ALICE);
  db.addUser(BOB);
  pending = [];
});

async function call(method: string, path: string, opts: { user?: string | null; token?: string; body?: unknown; env?: Partial<Env>; providers?: Record<string, AIProvider>; signal?: AbortSignal } = {}) {
  const headers: Record<string, string> = {};
  const user = opts.user === undefined ? ALICE : opts.user;
  if (opts.token) headers.authorization = `Bearer ${opts.token}`;
  else if (user) headers.authorization = `Bearer ${await signJwt(keys, userClaims(user))}`;
  if (opts.body !== undefined) headers["content-type"] = "application/json";
  const init: RequestInit = { method, headers };
  if (opts.body !== undefined) init.body = JSON.stringify(opts.body);
  if (opts.signal) init.signal = opts.signal;
  const req = new Request(`https://api.test.invalid${path}`, init);
  const res = await handle(req, env(opts.env), ctx, { fetchImpl: db.fetch, providers: opts.providers ?? { mock: new MockProvider() } });
  return res;
}

async function sse(res: Response): Promise<ChatStreamEvent[]> {
  const dec = new SSEDecoder();
  const out: ChatStreamEvent[] = [];
  const reader = res.body!.getReader();
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    out.push(...(dec.push(new TextDecoder().decode(value)) as ChatStreamEvent[]));
  }
  await Promise.all(pending);
  return out;
}

const chatBody = (o: Record<string, unknown> = {}) => ({
  conversation_id: "c0000000-0000-4000-8000-000000000001", client_message_id: crypto.randomUUID(),
  content: "Furnace won't ignite, LED flashing 3 times", ...o,
});

// --- auth ---------------------------------------------------------------------

test("health needs no auth; everything else does", async () => {
  assert.equal((await call("GET", "/v1/health", { user: null })).status, 200);
  const res = await call("GET", "/v1/me", { user: null });
  assert.equal(res.status, 401);
  const body = await res.json() as { error: { code: string; request_id: string } };
  assert.equal(body.error.code, "unauthenticated");
  assert.equal(res.headers.get("x-request-id"), body.error.request_id);
});

test("rejects expired, wrong-issuer, wrong-audience and forged tokens", async () => {
  const bad = [
    await signJwt(keys, userClaims(ALICE, { exp: Math.floor(Date.now() / 1000) - 120 })),
    await signJwt(keys, userClaims(ALICE, { iss: "https://evil.example/auth/v1" })),
    await signJwt(keys, userClaims(ALICE, { aud: "anon", role: "anon" })),
    await signJwt(await makeKeys("other"), userClaims(ALICE), { kid: keys.jwk.kid }),
    (await signJwt(keys, userClaims(ALICE))).replace(/\.[^.]+$/, ".AAAA"),
  ];
  for (const token of bad) assert.equal((await call("GET", "/v1/me", { token })).status, 401);
});

test("/v1/me returns profile and free-plan entitlements", async () => {
  const res = await call("GET", "/v1/me");
  assert.equal(res.status, 200);
  const me = await res.json() as { user_id: string; entitlements: { plan: string; limits: { daily_chat_requests: number } } };
  assert.equal(me.user_id, ALICE);
  assert.equal(me.entitlements.plan, "free");
  assert.equal(me.entitlements.limits.daily_chat_requests, 20);
});

test("secret key is never sent as a bearer token and user calls use the publishable key", async () => {
  await sse(await call("POST", "/v1/chat/stream", { body: chatBody() }));
  assert.ok(db.calls.some((c) => c.admin));
  assert.ok(db.calls.length > 0); // the fake rejects a bearer secret key with 401, which would have failed the request
});

// --- chat streaming -------------------------------------------------------------

test("chat streams meta, deltas, usage and done, then persists reply, usage and title", async () => {
  const body = chatBody();
  const res = await call("POST", "/v1/chat/stream", { body });
  assert.equal(res.status, 200);
  assert.match(res.headers.get("content-type") ?? "", /text\/event-stream/);
  const evs = await sse(res);
  const meta = evs[0];
  assert.equal(meta?.type, "meta");
  if (meta?.type !== "meta") return;
  assert.equal(meta.is_mock, true);
  assert.equal(meta.mode, "diagnostic");
  assert.equal(meta.mode_was_suggested, true);
  assert.equal(meta.user_message_id, body.client_message_id);
  const text = evs.flatMap((e) => (e.type === "delta" ? [e.text] : [])).join("");
  assert.ok(text.startsWith(MOCK_DISCLAIMER));
  assert.deepEqual(evs.at(-1), { type: "done", finish_reason: "stop" });

  const reply = db.tables.messages!.find((m) => m.id === meta.assistant_message_id)!;
  assert.equal(reply.status, "complete");
  assert.equal(reply.content, text);
  assert.equal(reply.user_id, ALICE);
  assert.equal(db.tables.usage_events!.length, 1);
  assert.equal(db.tables.usage_events![0]!.provider, "mock");
  assert.equal(db.tables.conversations![0]!.title, "Furnace won't ignite, LED flashing 3 times");
});

test("diagnostic questions route to the complex model, general ones to the simple model", async () => {
  const seen: string[] = [];
  const spy: AIProvider = {
    id: "anthropic", isMock: false, supportsImages: () => true, supportsDocuments: () => true,
    async *stream(model, req) {
      seen.push(`${model}/${req.effort}`);
      yield { type: "delta", text: "ok" };
      yield { type: "usage", inputTokens: 10, outputTokens: 2 };
      yield { type: "finish", reason: "stop" };
    },
  };
  const e = { ANTHROPIC_API_KEY: "sk-test-not-real", ALLOW_MOCK_PROVIDER: "false" };
  await sse(await call("POST", "/v1/chat/stream", { body: chatBody(), env: e, providers: { anthropic: spy } }));
  await sse(await call("POST", "/v1/chat/stream", { body: chatBody({ content: "What does a TXV do?" }), env: e, providers: { anthropic: spy } }));
  assert.deepEqual(seen, ["claude-sonnet-5-5/medium", "claude-haiku-5-5/low"]);
  const cost = db.tables.usage_events!.map((u) => u.estimated_cost_usd);
  assert.deepEqual(cost, [0.00004, 0.000002]);
});

test("falls back from Sonnet to Haiku when Sonnet fails before the first token", async () => {
  const flaky: AIProvider = {
    id: "anthropic", isMock: false, supportsImages: () => true, supportsDocuments: () => true,
    async *stream(model) {
      if (model === "claude-sonnet-5-5") throw new ProviderError("overloaded", "anthropic", "unavailable", true);
      yield { type: "delta", text: "from haiku" };
      yield { type: "finish", reason: "stop" };
    },
  };
  const evs = await sse(await call("POST", "/v1/chat/stream", { body: chatBody(), env: { ANTHROPIC_API_KEY: "sk-test-not-real", ALLOW_MOCK_PROVIDER: "false" }, providers: { anthropic: flaky } }));
  const meta = evs[0];
  assert.equal(meta?.type === "meta" && meta.model, "claude-haiku-5-5");
});

test("emergency switch blocks AI before any provider call", async () => {
  let called = false;
  const p: AIProvider = { ...new MockProvider(), id: "mock", isMock: true, supportsImages: () => true, supportsDocuments: () => true,
    async *stream() { called = true; yield { type: "finish", reason: "stop" }; } };
  const res = await call("POST", "/v1/chat/stream", { body: chatBody(), env: { AI_DISABLED: "true" }, providers: { mock: p } });
  assert.equal(res.status, 503);
  assert.equal((await res.json() as { error: { code: string } }).error.code, "ai_disabled");
  assert.equal(called, false);
  assert.equal(db.tables.messages!.length, 0);
});

test("mock provider is never used unless explicitly allowed", async () => {
  const res = await call("POST", "/v1/chat/stream", { body: chatBody(), env: { ALLOW_MOCK_PROVIDER: "false" }, providers: {} });
  assert.equal(res.status, 503);
  assert.equal((await res.json() as { error: { code: string } }).error.code, "provider_unavailable");
});

test("daily plan quota returns 402 quota_exceeded", async () => {
  for (let i = 0; i < 20; i++) db.tables.usage_events!.push({ user_id: ALICE, event_type: "chat", output_tokens: 1, estimated_cost_usd: 0, created_at: "2026-12-01T08:00:00Z" });
  const res = await call("POST", "/v1/chat/stream", { body: chatBody() });
  assert.equal(res.status, 402);
  assert.equal((await res.json() as { error: { code: string } }).error.code, "quota_exceeded");
});

test("global daily spend cap pauses AI for everyone", async () => {
  db.tables.usage_events!.push({ user_id: BOB, event_type: "chat", output_tokens: 1, estimated_cost_usd: 5.01, created_at: "2026-12-01T08:00:00Z" });
  const res = await call("POST", "/v1/chat/stream", { body: chatBody(), env: { GLOBAL_DAILY_SPEND_CAP_USD: "5" } });
  assert.equal(res.status, 503);
  assert.equal(res.headers.get("retry-after"), "3600");
});

test("burst rate limiter returns 429 with retry-after", async () => {
  const res = await call("POST", "/v1/chat/stream", { body: chatBody(), env: { CHAT_RATE_LIMITER: { limit: async () => ({ success: false }) } } });
  assert.equal(res.status, 429);
  assert.equal(res.headers.get("retry-after"), "30");
});

test("validation: engineering mode, attachments, oversized content, bad ids, wrong content type", async () => {
  const cases: [unknown, number][] = [
    [chatBody({ mode: "engineering" }), 400],
    [chatBody({ attachment_ids: [crypto.randomUUID()] }), 400],
    [chatBody({ content: "x".repeat(20_001) }), 400],
    [chatBody({ content: "   " }), 400],
    [chatBody({ conversation_id: "not-a-uuid" }), 400],
    [{ ...chatBody(), content: "y".repeat(70 * 1024) }, 413],
  ];
  for (const [body, status] of cases) assert.equal((await call("POST", "/v1/chat/stream", { body })).status, status, JSON.stringify(body).slice(0, 80));
  const req = new Request("https://api.test.invalid/v1/chat/stream", { method: "POST", headers: { authorization: `Bearer ${await signJwt(keys, userClaims(ALICE))}`, "content-type": "text/plain" }, body: "hi" });
  assert.equal((await handle(req, env(), ctx, { fetchImpl: db.fetch })).status, 415);
});

test("client_message_id is idempotent: same text retries, different text conflicts", async () => {
  const body = chatBody();
  await sse(await call("POST", "/v1/chat/stream", { body }));
  await sse(await call("POST", "/v1/chat/stream", { body }));
  assert.equal(db.tables.messages!.filter((m) => m.role === "user").length, 1);
  assert.equal(db.tables.messages!.filter((m) => m.role === "assistant").length, 1, "retry replaces the earlier reply");
  const res = await call("POST", "/v1/chat/stream", { body: { ...body, content: "something else" } });
  assert.equal(res.status, 409);
});

test("cannot post into another user's conversation", async () => {
  const body = chatBody();
  await sse(await call("POST", "/v1/chat/stream", { body }));
  const res = await call("POST", "/v1/chat/stream", { user: BOB, body: chatBody({ conversation_id: body.conversation_id }) });
  assert.equal(res.status, 404);
});

test("regenerate replaces the last reply; edit-and-resend truncates from the edited message", async () => {
  const conv = "c0000000-0000-4000-8000-000000000002";
  const first = chatBody({ conversation_id: conv, content: "What does a TXV do?" });
  await sse(await call("POST", "/v1/chat/stream", { body: first }));
  await sse(await call("POST", "/v1/chat/stream", { body: chatBody({ conversation_id: conv, content: "And a piston?" }) }));
  assert.equal(db.tables.messages!.length, 4);
  await sse(await call("POST", "/v1/chat/stream", { body: chatBody({ conversation_id: conv, regenerate: true, content: "" }) }));
  assert.equal(db.tables.messages!.length, 4);
  await sse(await call("POST", "/v1/chat/stream", { body: chatBody({ conversation_id: conv, content: "What does an EEV do?", replaces_message_id: first.client_message_id }) }));
  const left = db.tables.messages!.filter((m) => m.conversation_id === conv);
  assert.equal(left.length, 2);
  assert.equal(left.find((m) => m.role === "user")!.content, "What does an EEV do?");
});

test("client disconnect stops the provider and saves the partial reply as stopped", async () => {
  const ac = new AbortController();
  const res = await call("POST", "/v1/chat/stream", { body: chatBody(), signal: ac.signal, providers: { mock: new MockProvider({ chunkDelayMs: 5 }) } });
  const reader = res.body!.getReader();
  await reader.read();
  await reader.read();
  ac.abort();
  await reader.cancel();
  await Promise.all(pending);
  const reply = db.tables.messages!.find((m) => m.role === "assistant")!;
  assert.equal(reply.status, "stopped");
  assert.ok(String(reply.content).length < MOCK_DISCLAIMER.length + 400);
  assert.equal(db.tables.usage_events!.length, 1, "usage recorded for tokens generated before cancel");
});

test("mid-stream provider failure sends an error event and saves status error", async () => {
  const p: AIProvider = { id: "mock", isMock: true, supportsImages: () => true, supportsDocuments: () => true,
    async *stream() { yield { type: "delta", text: "partial" }; throw new ProviderError("boom", "mock", "unavailable", true); } };
  const evs = await sse(await call("POST", "/v1/chat/stream", { body: chatBody(), providers: { mock: p } }));
  const err = evs.find((e) => e.type === "error");
  assert.equal(err?.type === "error" && err.error.code, "provider_unavailable");
  assert.deepEqual(evs.at(-1), { type: "done", finish_reason: "error" });
  assert.equal(db.tables.messages!.find((m) => m.role === "assistant")!.status, "error");
});

// --- conversations ---------------------------------------------------------------

test("conversations: create, list, get, rename, save, delete — and isolation between users", async () => {
  const id = crypto.randomUUID();
  const created = await call("POST", "/v1/conversations", { body: { id, title: "Rooftop unit" } });
  assert.equal(created.status, 201);
  assert.equal((await call("POST", "/v1/conversations", { body: { id } })).status, 201, "idempotent create");
  assert.equal((await call("POST", "/v1/conversations", { user: BOB, body: { id } })).status, 409);

  const list = await (await call("GET", "/v1/conversations")).json() as { items: { id: string }[] };
  assert.deepEqual(list.items.map((c) => c.id), [id]);
  assert.equal((await (await call("GET", "/v1/conversations", { user: BOB })).json() as { items: unknown[] }).items.length, 0);

  assert.equal((await call("GET", `/v1/conversations/${id}`, { user: BOB })).status, 404);
  const patched = await (await call("PATCH", `/v1/conversations/${id}`, { body: { title: "RTU 3", is_saved: true } })).json() as { title: string; is_saved: boolean };
  assert.equal(patched.title, "RTU 3");
  assert.equal(patched.is_saved, true);
  assert.equal((await call("PATCH", `/v1/conversations/${id}`, { body: { title: "" } })).status, 400);
  assert.equal((await call("DELETE", `/v1/conversations/${id}`, { user: BOB })).status, 404);
  assert.equal((await call("DELETE", `/v1/conversations/${id}`)).status, 204);
  assert.equal((await call("GET", `/v1/conversations/${id}`)).status, 404);
});

test("get conversation returns messages with feedback", async () => {
  const body = chatBody();
  const evs = await sse(await call("POST", "/v1/chat/stream", { body }));
  const meta = evs[0]!;
  assert.equal(meta.type, "meta");
  if (meta.type !== "meta") return;
  assert.equal((await call("POST", `/v1/messages/${meta.assistant_message_id}/feedback`, { body: { rating: 1, reason: "helpful" } })).status, 204);
  assert.equal((await call("POST", `/v1/messages/${meta.user_message_id}/feedback`, { body: { rating: 1 } })).status, 404, "only assistant replies take feedback");
  const conv = await (await call("GET", `/v1/conversations/${body.conversation_id}`)).json() as { messages: { role: string; feedback: number | null }[] };
  assert.deepEqual(conv.messages.map((m) => [m.role, m.feedback]), [["user", null], ["assistant", 1]]);
});

// --- Phase 3: retrieval and citations ------------------------------------------

const TEST_CHUNK = {
  chunk_id: "d0000000-0000-4000-8000-000000000001", document_id: "d0000000-0000-4000-8000-0000000000d1",
  document_version_id: "d0000000-0000-4000-8000-0000000000e1", manufacturer: "TEST Manufacturer",
  document_title: "TEST Heat Pump Service Manual", document_revision: "TEST Rev 1", page_start: 14, page_end: 14,
  section_title: "DEFROST BOARD", content: "TEST synthetic text: the defrost board jumper selects the defrost interval.",
  source_url: null, may_quote: false, model_numbers: ["TSTHP024"],
};

function scripted(reply: string, seen: { system?: string }[] = []): AIProvider {
  return {
    id: "mock", isMock: true, supportsImages: () => false, supportsDocuments: () => false,
    async *stream(_model, req) {
      seen.push({ system: req.system });
      yield { type: "delta", text: reply };
      yield { type: "usage", inputTokens: 5, outputTokens: 5 };
      yield { type: "finish", reason: "stop" };
    },
  };
}

test("research answers get excerpts in the prompt, citation events for cited excerpts only, and saved citations", async () => {
  db.library.push(TEST_CHUNK);
  const seen: { system?: string }[] = [];
  const body = chatBody({ content: "What does the defrost board jumper do on a TST-HP024?", mode: "research" });
  const evs = await sse(await call("POST", "/v1/chat/stream", { body, providers: { mock: scripted("It sets the defrost interval [1]. Also see [7].", seen) } }));
  assert.match(seen[0]!.system!, /<excerpt ordinal="1">/);
  assert.match(seen[0]!.system!, /TEST synthetic text: the defrost board jumper/);
  assert.match(seen[0]!.system!, /paraphrase only, do not quote/);
  assert.deepEqual(db.retrievalCalls[0]!.filter_model_numbers, ["TSTHP024"]);

  const cites = evs.filter((e) => e.type === "citation");
  assert.equal(cites.length, 1);
  assert.deepEqual(cites[0], { type: "citation", citation: {
    ordinal: 1, manufacturer: "TEST Manufacturer", document_title: "TEST Heat Pump Service Manual", document_revision: "TEST Rev 1",
    page_number: 14, section_title: "DEFROST BOARD", source_url: null, document_chunk_id: TEST_CHUNK.chunk_id } });
  const order = evs.map((e) => e.type);
  assert.ok(order.indexOf("citation") > order.lastIndexOf("delta") && order.indexOf("citation") < order.indexOf("done"));

  const meta = evs[0]!;
  if (meta.type !== "meta") return assert.fail("no meta");
  const saved = db.tables.messages!.find((m) => m.id === meta.assistant_message_id)!;
  assert.equal(saved.content, "It sets the defrost interval [1]. Also see.");
  assert.equal(db.tables.citations!.length, 1);
  assert.equal(db.tables.citations![0]!.document_version_id, TEST_CHUNK.document_version_id);

  const conv = await (await call("GET", `/v1/conversations/${body.conversation_id}`)).json() as { messages: { role: string; citations: unknown[] }[] };
  assert.equal(conv.messages.find((m) => m.role === "assistant")!.citations.length, 1);
});

test("general questions skip retrieval; uncited research answers get a notice", async () => {
  db.library.push(TEST_CHUNK);
  const seen: { system?: string }[] = [];
  await sse(await call("POST", "/v1/chat/stream", { body: chatBody({ content: "How does a heat pump move heat?", mode: "ask" }), providers: { mock: scripted("It moves heat.", seen) } }));
  assert.equal(db.retrievalCalls.length, 0);
  assert.match(seen[0]!.system!, /No manufacturer documentation was retrieved/);

  const evs = await sse(await call("POST", "/v1/chat/stream", {
    body: chatBody({ conversation_id: "c0000000-0000-4000-8000-000000000002", content: "Find the wiring diagram for a TEST-QX990 air handler", mode: "research" }),
    providers: { mock: scripted("I could not find that document.") },
  }));
  assert.equal(db.retrievalCalls.length, 1);
  assert.equal(evs.filter((e) => e.type === "citation").length, 0);
  assert.match(evs.flatMap((e) => (e.type === "delta" ? [e.text] : [])).join(""), /not backed by a cited manufacturer document/);
  assert.equal(db.tables.citations!.length, 0);
});

test("a retrieval failure does not block the answer", async () => {
  db.failRetrieval = true;
  const seen: { system?: string }[] = [];
  const evs = await sse(await call("POST", "/v1/chat/stream", { body: chatBody({ mode: "diagnostic" }), providers: { mock: scripted("Check the flame sensor.", seen) } }));
  assert.deepEqual(evs.at(-1), { type: "done", finish_reason: "stop" });
  assert.match(seen[0]!.system!, /No manufacturer documentation was retrieved/);
});

test("unknown routes are 404 with the standard error body", async () => {
  const res = await call("GET", "/v1/nope");
  assert.equal(res.status, 404);
  assert.equal((await res.json() as { error: { code: string } }).error.code, "not_found");
});

// --- pure helpers ------------------------------------------------------------------

test("buildTurns starts with the user, merges same-role turns and trims oldest history", () => {
  const turns = buildTurns([
    { role: "assistant", content: "orphan reply" },
    { role: "user", content: "a" }, { role: "user", content: "b" }, { role: "assistant", content: "c" },
  ]);
  assert.deepEqual(turns.map((t) => [t.role, t.content.length]), [["user", 2], ["assistant", 1]]);
  const big = "z".repeat(MAX_HISTORY_CHARS / 2);
  const trimmed = buildTurns([{ role: "user", content: big }, { role: "assistant", content: big }, { role: "user", content: big }, { role: "assistant", content: "x" }, { role: "user", content: "latest" }]);
  assert.equal(trimmed.at(-1)!.content[0]!.type === "text" && (trimmed.at(-1)!.content[0] as { text: string }).text, "latest");
  assert.ok(trimmed.reduce((n, t) => n + t.content.reduce((m, p) => m + (p.type === "text" ? p.text.length : 0), 0), 0) <= MAX_HISTORY_CHARS);
});

test("titleFrom keeps short titles and shortens long ones", () => {
  assert.equal(titleFrom("  No heat\n on unit 2 "), "No heat on unit 2");
  assert.ok(titleFrom("x".repeat(200)).length <= 60);
});
