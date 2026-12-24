import { AI_MODES, type AIMode, type ChatStreamEvent, type ErrorCode, type FinishReason, type UnitSystem } from "../contracts/api.ts";
import { encodeSSE } from "../contracts/sse.ts";
import { citationsFor, stripInvalidCitations, toExcerpts, UNCITED_RESEARCH_NOTICE } from "../knowledge/retrieval.ts";
import { buildSystemPrompt, suggestMode } from "../prompt/systemPrompt.ts";
import { AIDisabledError, NoProviderAvailableError, routeStream, type RouterOptions } from "../providers/router.ts";
import { ProviderError, type ChatTurn, type ModelPurpose, type ProviderModelConfig, type ProviderStreamEvent } from "../providers/types.ts";
import { checkQuota, estimateCostUsd } from "../usage/cost.ts";
import type { AuthUser } from "./auth.ts";
import { currentSubscription, loadPlanLimits, loadProviderConfigs, usageSnapshot } from "./config.ts";
import { flag, type Env, type ExecutionContextLike } from "./env.ts";
import { HttpError, errorBody, isUuid } from "./http.ts";
import { invalid } from "./conversations.ts";
import { retrieveForChat } from "./knowledge.ts";
import { loadForChat, MAX_ATTACHMENTS_PER_MESSAGE } from "./attachments.ts";
import type { Storage } from "./storage.ts";
import { deriveState, renderDiagnosticContext, renderEquipmentContext, type EquipmentForPrompt, type MeasurementForPrompt, type SessionForPrompt, type StepRow } from "../diagnostics/engine.ts";
import { pg, type Db } from "./supabase.ts";

export const MAX_CONTENT_CHARS = 20_000;
/** History sent to the model is capped so cost stays bounded (≈ 12K tokens of prior context). */
export const MAX_HISTORY_CHARS = 48_000;
export const MAX_HISTORY_MESSAGES = 40;

/** Cancel registry for POST /v1/chat/{request_id}/cancel (same isolate). Closing the connection always cancels. */
const active = new Map<string, { userId: string; controller: AbortController }>();

export function cancelChat(requestId: string, userId: string): boolean {
  const a = active.get(requestId);
  if (!a || a.userId !== userId) return false;
  a.controller.abort();
  return true;
}

export interface ChatDeps {
  env: Env;
  user: AuthUser;
  admin: Db;
  /** Caller-scoped client (RLS): used to read the user's own equipment and diagnostic sessions. */
  db: Db;
  storage: Storage;
  requestId: string;
  ctx: ExecutionContextLike;
  providers: RouterOptions["providers"];
}

interface ValidChatRequest {
  conversationId: string;
  clientMessageId: string;
  content: string;
  mode: AIMode | undefined;
  regenerate: boolean;
  replacesMessageId: string | undefined;
  unitSystem: UnitSystem;
  research: boolean;
  attachmentIds: string[];
  equipmentId: string | undefined;
  diagnosticSessionId: string | undefined;
}

export function validateChatRequest(body: Record<string, unknown>): ValidChatRequest {
  if (!isUuid(body.conversation_id)) throw invalid("conversation_id", "must be a UUID");
  if (!isUuid(body.client_message_id)) throw invalid("client_message_id", "must be a UUID");
  const regenerate = body.regenerate === true;
  const content = typeof body.content === "string" ? body.content.trim() : "";
  if (!regenerate && (content.length < 1 || content.length > MAX_CONTENT_CHARS)) throw invalid("content", `1 to ${MAX_CONTENT_CHARS} characters`);
  let attachmentIds: string[] = [];
  if (body.attachment_ids !== undefined) {
    if (!Array.isArray(body.attachment_ids) || body.attachment_ids.length > MAX_ATTACHMENTS_PER_MESSAGE || !body.attachment_ids.every(isUuid)) {
      throw invalid("attachment_ids", `up to ${MAX_ATTACHMENTS_PER_MESSAGE} attachment ids`);
    }
    attachmentIds = [...new Set(body.attachment_ids as string[])];
  }
  if (body.user_equipment_id !== undefined && body.user_equipment_id !== null && !isUuid(body.user_equipment_id)) throw invalid("user_equipment_id", "must be a UUID");
  if (body.diagnostic_session_id !== undefined && body.diagnostic_session_id !== null && !isUuid(body.diagnostic_session_id)) throw invalid("diagnostic_session_id", "must be a UUID");
  let mode: AIMode | undefined;
  if (body.mode !== undefined) {
    if (typeof body.mode !== "string" || !(AI_MODES as readonly string[]).includes(body.mode)) throw invalid("mode", "unknown mode");
    mode = body.mode as AIMode;
    if (mode === "engineering") throw invalid("mode", "Engineering mode needs the calculators, which are not available yet");
  }
  if (body.replaces_message_id !== undefined && !isUuid(body.replaces_message_id)) throw invalid("replaces_message_id", "must be a UUID");
  const unitSystem: UnitSystem = body.unit_system === "metric" ? "metric" : "imperial";
  return {
    conversationId: body.conversation_id, clientMessageId: body.client_message_id, content, mode, regenerate,
    replacesMessageId: body.replaces_message_id as string | undefined, unitSystem, research: body.research === true,
    attachmentIds, equipmentId: (body.user_equipment_id as string | null | undefined) ?? undefined,
    diagnosticSessionId: (body.diagnostic_session_id as string | null | undefined) ?? undefined,
  };
}

/** Which model tier a mode uses, and how hard it should think. */
export function routeForMode(mode: AIMode): { purpose: ModelPurpose; effort: "low" | "medium" } {
  return mode === "diagnostic" || mode === "research"
    ? { purpose: "chat_complex", effort: "medium" }
    : { purpose: "chat_simple", effort: "low" };
}

interface MsgRow { id: string; conversation_id: string; user_id: string; role: "user" | "assistant"; content: string; status: string; created_at: string }

export async function handleChatStream(deps: ChatDeps, body: Record<string, unknown>, clientSignal: AbortSignal): Promise<Response> {
  const { env, user, admin, requestId } = deps;
  const r = validateChatRequest(body);

  // 1. Emergency switch, burst limit, plan quota and global spend cap — before any provider call.
  if (flag(env.AI_DISABLED)) throw new HttpError("ai_disabled", "AI answers are paused right now. Please try again later.");
  if (env.CHAT_RATE_LIMITER) {
    const { success } = await env.CHAT_RATE_LIMITER.limit({ key: user.id });
    if (!success) throw new HttpError("rate_limited", "Too many requests. Wait a moment and try again.", { retryAfterSeconds: 30 });
  }
  const sub = await currentSubscription(admin, user.id);
  const limits = await loadPlanLimits(admin, sub?.plan ?? "free");
  const usage = await usageSnapshot(admin, user.id);
  const capUsd = Number(env.GLOBAL_DAILY_SPEND_CAP_USD ?? "5");
  const quota = checkQuota({
    dailyRequestsUsed: usage.daily_chat_requests, dailyRequestLimit: limits.daily_chat_requests,
    monthlyOutputTokensUsed: usage.monthly_output_tokens, monthlyOutputTokenLimit: limits.monthly_output_tokens,
    globalSpendTodayUsd: usage.global_spend_today_usd, globalDailySpendCapUsd: Number.isFinite(capUsd) ? capUsd : 5,
  });
  if (!quota.allowed) {
    if (quota.reason === "spend_cap") throw new HttpError("provider_unavailable", "AI answers are paused for today. Please try again tomorrow.", { retryAfterSeconds: 3600 });
    throw new HttpError("quota_exceeded", quota.reason === "daily_requests"
      ? "You've reached today's question limit for your plan."
      : "You've reached this month's answer limit for your plan.");
  }

  if (r.attachmentIds.length > 0) checkImageQuota(limits.daily_image_analyses, usage.daily_image_analyses, r.attachmentIds.length);

  // 2. Conversation (created on first message with the client's UUID) and the user's message.
  const conv = await ensureConversation(admin, user.id, r.conversationId, r.mode);
  let userMessage: MsgRow;
  if (r.regenerate) {
    const lastUser = (await admin.select<MsgRow>("messages",
      `select=id,conversation_id,user_id,role,content,status,created_at&conversation_id=eq.${pg(conv.id)}&user_id=eq.${pg(user.id)}&role=eq.user&order=created_at.desc&limit=1`))[0];
    if (!lastUser) throw invalid("regenerate", "nothing to regenerate");
    userMessage = lastUser;
  } else {
    const isRetry = (await admin.select<{ id: string }>("messages", `select=id&id=eq.${pg(r.clientMessageId)}`)).length > 0;
    if (r.replacesMessageId && !isRetry) await truncateFrom(admin, user.id, conv.id, r.replacesMessageId);
    userMessage = await insertUserMessage(admin, user.id, conv.id, r);
  }
  // Anything after the user message (an earlier reply, or a retry's partial reply) is replaced.
  await admin.delete("messages", `conversation_id=eq.${pg(conv.id)}&user_id=eq.${pg(user.id)}&created_at=gt.${pg(userMessage.created_at)}`);

  // Attachments: the request's (new message) or the ones already on the message being regenerated.
  let attachmentIds = r.attachmentIds;
  if (r.regenerate) {
    attachmentIds = (await admin.select<{ id: string }>("message_attachments", `select=id&message_id=eq.${pg(userMessage.id)}&user_id=eq.${pg(user.id)}&order=created_at.asc`)).map((a) => a.id);
    if (attachmentIds.length) checkImageQuota(limits.daily_image_analyses, usage.daily_image_analyses, attachmentIds.length);
  }
  const attachments = await loadForChat(admin, deps.storage, user, attachmentIds, userMessage.id);
  if (attachments.rows.length) {
    await admin.update("message_attachments", `user_id=eq.${pg(user.id)}&id=in.(${attachments.rows.map((a) => pg(a.id)).join(",")})`, { message_id: userMessage.id });
  }

  // Linked diagnostic session and equipment (read with the caller's token, so RLS proves ownership).
  const linked = await loadLinkedContext(deps.db, conv.id, r);
  const mode: AIMode = r.mode ?? (r.regenerate ? conv.mode : linked.diagnostic ? "diagnostic" : suggestMode(userMessage.content).mode);
  const modeWasSuggested = r.mode === undefined;
  if (mode === "engineering") throw invalid("mode", "Engineering mode needs the calculators, which are not available yet");
  // Photos and PDFs always go to the complex (vision-capable, stronger) model.
  const route = attachments.blocks.length ? { purpose: "chat_complex" as const, effort: "medium" as const } : routeForMode(mode);

  // 3. History → provider turns, then authorized-document retrieval when it can help.
  const turns = await loadTurns(admin, user.id, conv.id);
  const lastTurn = turns.at(-1);
  if (attachments.blocks.length && lastTurn?.role === "user") lastTurn.content = [...attachments.blocks, ...lastTurn.content];
  const retrievalText = [userMessage.content, linked.equipment?.model_number, linked.diagnostic?.session.model_number].filter(Boolean).join("\n");
  const retrieved = await retrieveForChat(admin, { mode, research: r.research, text: retrievalText, turns, requestId });
  const { excerpts, used } = toExcerpts(retrieved);

  // 4. Start the provider stream and wait for its first event, so "no provider" is a clean HTTP error.
  const controller = new AbortController();
  const signal = AbortSignal.any([clientSignal, controller.signal]);
  const routerOpts: RouterOptions = {
    providers: deps.providers,
    configs: await loadProviderConfigs(admin),
    aiDisabled: false,
    hasSecret: (name) => typeof (env as unknown as Record<string, unknown>)[name] === "string" && ((env as unknown as Record<string, string>)[name] ?? "").length > 0,
  };
  const gen = routeStream(route.purpose, {
    system: buildSystemPrompt({ mode, unitSystem: r.unitSystem, excerpts, context: linked.blocks }),
    turns, maxOutputTokens: limits.max_output_tokens, effort: route.effort, signal,
  }, routerOpts);

  let first: IteratorResult<ProviderStreamEvent & { _config?: ProviderModelConfig }>;
  try {
    first = await gen.next();
  } catch (e) {
    throw toHttpError(e);
  }
  const cfg = first.done ? undefined : first.value._config;
  if (!cfg) throw new HttpError("provider_unavailable", "The AI service is unavailable. Please try again.");

  // 5. Assistant placeholder row, then stream.
  const assistantId = crypto.randomUUID();
  await admin.insert("messages", {
    id: assistantId, conversation_id: conv.id, user_id: user.id, role: "assistant", content: "", status: "streaming",
    mode, provider: cfg.provider, model: cfg.model, request_id: requestId,
  }, { query: "select=id" });
  active.set(requestId, { userId: user.id, controller });

  const encoder = new TextEncoder();
  const { readable, writable } = new TransformStream<Uint8Array, Uint8Array>();
  const writer = writable.getWriter();
  let clientGone = false;
  const send = async (ev: ChatStreamEvent) => {
    if (clientGone) return;
    try { await writer.write(encoder.encode(encodeSSE(ev))); } catch { clientGone = true; controller.abort(); }
  };

  const pump = (async () => {
    let text = "";
    let inputTokens = 0;
    let outputTokens = 0;
    let finish: FinishReason = "stop";
    let errorCode: ErrorCode | null = null;
    try {
      await send({
        type: "meta", request_id: requestId, user_message_id: userMessage.id, assistant_message_id: assistantId,
        mode, mode_was_suggested: modeWasSuggested, provider: cfg.provider, model: cfg.model, is_mock: cfg.provider === "mock",
      });
      const handle = async (ev: ProviderStreamEvent) => {
        if (ev.type === "delta") { text += ev.text; await send({ type: "delta", text: ev.text }); }
        else if (ev.type === "usage") { inputTokens = ev.inputTokens; outputTokens = ev.outputTokens; }
        else finish = ev.reason;
      };
      if (!first.done) await handle(first.value);
      for (;;) {
        const n = await gen.next();
        if (n.done) break;
        await handle(n.value);
      }
      if (signal.aborted && finish === "stop") finish = "cancelled";
      if (finish === "cancelled" && !signal.aborted) {
        // The provider stopped on its own deadline, not because the user cancelled.
        finish = "error";
        errorCode = "provider_timeout";
        await send({ type: "error", error: errorBody("provider_timeout", "The AI service took too long to respond. Please try again.", requestId).error });
      }
    } catch (e) {
      if (signal.aborted) finish = "cancelled";
      else {
        finish = "error";
        const he = toHttpError(e);
        errorCode = he.code;
        await send({ type: "error", error: errorBody(he.code, he.message, requestId).error });
      }
    } finally {
      active.delete(requestId);
    }
    // Citations only for excerpts that were passed to the model and that the answer used.
    const { citations, invalid: invalidCitations } = citationsFor(text, used);
    if (finish !== "error") {
      for (const c of citations) await send({ type: "citation", citation: c });
      if (finish === "stop" && mode === "research" && citations.length === 0 && text.trim()) {
        text += UNCITED_RESEARCH_NOTICE;
        await send({ type: "delta", text: UNCITED_RESEARCH_NOTICE });
      }
    }
    await send({ type: "usage", input_tokens: inputTokens, output_tokens: outputTokens });
    await send({ type: "done", finish_reason: finish });
    try { await writer.close(); } catch { /* client already gone */ }

    // 6. Persist the reply and usage even if the client disconnected (ctx.waitUntil keeps us alive).
    const status = finish === "cancelled" ? "stopped" : finish === "error" ? "error" : "complete";
    await admin.update("messages", `id=eq.${pg(assistantId)}&user_id=eq.${pg(user.id)}`, {
      content: stripInvalidCitations(text, used.length), status, input_tokens: inputTokens, output_tokens: outputTokens,
    });
    if (finish !== "error" && citations.length > 0) {
      await admin.insert("citations", citations.map((c) => ({
        message_id: assistantId, user_id: user.id, ordinal: c.ordinal, document_chunk_id: c.document_chunk_id,
        document_version_id: used[c.ordinal - 1]!.document_version_id, manufacturer_name: c.manufacturer,
        document_title: c.document_title, document_revision: c.document_revision, page_number: c.page_number,
        section_title: c.section_title, source_url: c.source_url,
      })), { query: "select=id" });
    }
    await admin.insert("usage_events", {
      user_id: user.id, request_id: requestId, event_type: "chat", provider: cfg.provider, model: cfg.model,
      input_tokens: inputTokens, output_tokens: outputTokens, estimated_cost_usd: estimateCostUsd(cfg, inputTokens, outputTokens),
    }, { query: "select=id" });
    const images = attachments.rows.filter((a) => a.kind === "image").length;
    const pdfs = attachments.rows.length - images;
    if (images) await admin.insert("usage_events", { user_id: user.id, request_id: requestId, event_type: "image_analysis", provider: cfg.provider, model: cfg.model, image_count: images }, { query: "select=id" });
    if (pdfs) await admin.insert("usage_events", { user_id: user.id, request_id: requestId, event_type: "pdf_analysis", provider: cfg.provider, model: cfg.model, image_count: pdfs }, { query: "select=id" });
    if (conv.title === "New conversation" && userMessage.content) {
      await admin.update("conversations", `id=eq.${pg(conv.id)}&user_id=eq.${pg(user.id)}&title=eq.${pg("New conversation")}`, { title: titleFrom(userMessage.content) });
    }
    console.log(JSON.stringify({ level: "info", request_id: requestId, event: "chat", provider: cfg.provider, model: cfg.model, finish, error: errorCode, input_tokens: inputTokens, output_tokens: outputTokens, excerpts: used.length, citations: citations.length, invalid_citations: invalidCitations }));
  })();
  deps.ctx.waitUntil(pump.catch((e) => console.error(JSON.stringify({ level: "error", request_id: requestId, error: e instanceof Error ? e.name : "unknown", where: "persist" }))));

  return new Response(readable, {
    status: 200,
    headers: {
      "content-type": "text/event-stream; charset=utf-8", "cache-control": "no-store", "x-request-id": requestId,
      "x-accel-buffering": "no",
    },
  });
}

function checkImageQuota(limit: number | null, used: number, adding: number): void {
  if (limit === null || limit <= 0) throw new HttpError("quota_exceeded", "Photo and PDF analysis isn't included in your plan.");
  if (used + adding > limit) throw new HttpError("quota_exceeded", `You've reached today's photo and PDF analysis limit (${limit}) for your plan.`);
}

interface LinkedContext {
  blocks: string[];
  equipment: EquipmentForPrompt | null;
  diagnostic: { session: SessionForPrompt } | null;
}

async function loadLinkedContext(db: Db, conversationId: string, r: ValidChatRequest): Promise<LinkedContext> {
  // A request may link (or keep) a session/equipment; otherwise use what the conversation already has.
  const conv = (await db.select<{ user_equipment_id: string | null; diagnostic_session_id: string | null }>("conversations",
    `select=user_equipment_id,diagnostic_session_id&id=eq.${pg(conversationId)}`))[0];
  const equipmentId = r.equipmentId ?? conv?.user_equipment_id ?? undefined;
  const sessionId = r.diagnosticSessionId ?? conv?.diagnostic_session_id ?? undefined;
  const out: LinkedContext = { blocks: [], equipment: null, diagnostic: null };

  if (sessionId) {
    const s = (await db.select<SessionForPrompt & { id: string; user_equipment_id: string | null }>("diagnostic_sessions",
      `select=id,user_equipment_id,equipment_type,manufacturer_name,model_number,reported_symptoms,fault_codes,status&id=eq.${pg(sessionId)}`))[0];
    if (!s) throw invalid("diagnostic_session_id", "diagnostic session not found");
    const [steps, ms] = await Promise.all([
      db.select<StepRow>("diagnostic_steps", `select=step_index,kind,description,purpose,result,finding_status&session_id=eq.${pg(s.id)}`),
      db.select<MeasurementForPrompt>("diagnostic_measurements", `select=measurement_type,value,unit,measurement_point,measured_at&session_id=eq.${pg(s.id)}&order=measured_at.asc&limit=200`),
    ]);
    out.diagnostic = { session: s };
    out.blocks.push(renderDiagnosticContext(s, deriveState(steps), ms));
  }
  const eqId = equipmentId ?? undefined;
  if (eqId) {
    const e = (await db.select<EquipmentForPrompt>("user_equipment", `select=equipment_type,manufacturer_name,model_number,nameplate&id=eq.${pg(eqId)}`))[0];
    if (!e) throw invalid("user_equipment_id", "equipment not found");
    out.equipment = e;
    out.blocks.push(renderEquipmentContext(e));
  }
  if ((r.equipmentId && r.equipmentId !== conv?.user_equipment_id) || (r.diagnosticSessionId && r.diagnosticSessionId !== conv?.diagnostic_session_id)) {
    const patch: Record<string, string> = {};
    if (r.equipmentId) patch.user_equipment_id = r.equipmentId;
    if (r.diagnosticSessionId) patch.diagnostic_session_id = r.diagnosticSessionId;
    await db.update("conversations", `id=eq.${pg(conversationId)}`, patch);
  }
  return out;
}

async function ensureConversation(admin: Db, userId: string, id: string, mode: AIMode | undefined): Promise<{ id: string; mode: AIMode; title: string }> {
  const cols = "select=id,user_id,mode,title";
  let row = (await admin.select<{ id: string; user_id: string; mode: AIMode; title: string }>("conversations", `${cols}&id=eq.${pg(id)}`))[0];
  if (!row) {
    const inserted = await admin.insert<{ id: string; user_id: string; mode: AIMode; title: string }>("conversations",
      { id, user_id: userId, mode: mode ?? "ask" }, { query: cols, ignoreDuplicates: true });
    row = inserted[0] ?? (await admin.select<{ id: string; user_id: string; mode: AIMode; title: string }>("conversations", `${cols}&id=eq.${pg(id)}`))[0];
  }
  if (!row || row.user_id !== userId) throw new HttpError("not_found", "Conversation not found.");
  return row;
}

async function insertUserMessage(admin: Db, userId: string, conversationId: string, r: ValidChatRequest): Promise<MsgRow> {
  const cols = "select=id,conversation_id,user_id,role,content,status,created_at";
  const inserted = await admin.insert<MsgRow>("messages", {
    id: r.clientMessageId, conversation_id: conversationId, user_id: userId, role: "user", content: r.content,
    status: "complete", mode: r.mode ?? null, replaces_message_id: r.replacesMessageId ?? null,
  }, { query: cols, ignoreDuplicates: true });
  if (inserted[0]) return inserted[0];
  // Idempotent retry: same id must mean same user, conversation and text.
  const existing = (await admin.select<MsgRow>("messages", `${cols}&id=eq.${pg(r.clientMessageId)}`))[0];
  if (!existing || existing.user_id !== userId || existing.conversation_id !== conversationId || existing.role !== "user" || existing.content !== r.content) {
    throw new HttpError("conflict", "That message id was already used for a different message.");
  }
  return existing;
}

/** Edit-and-resend: the edited message and everything after it are replaced. */
async function truncateFrom(admin: Db, userId: string, conversationId: string, messageId: string): Promise<void> {
  const m = (await admin.select<MsgRow>("messages", `select=id,created_at&id=eq.${pg(messageId)}&conversation_id=eq.${pg(conversationId)}&user_id=eq.${pg(userId)}`))[0];
  if (!m) throw invalid("replaces_message_id", "message not found in this conversation");
  await admin.delete("messages", `conversation_id=eq.${pg(conversationId)}&user_id=eq.${pg(userId)}&created_at=gte.${pg(m.created_at)}`);
}

async function loadTurns(admin: Db, userId: string, conversationId: string): Promise<ChatTurn[]> {
  const rows = await admin.select<MsgRow>("messages",
    `select=role,content,status,created_at&conversation_id=eq.${pg(conversationId)}&user_id=eq.${pg(userId)}&status=in.(complete,stopped)&order=created_at.desc,id.desc&limit=${MAX_HISTORY_MESSAGES}`);
  return buildTurns(rows.reverse());
}

/** Oldest-first rows → alternating turns that start with the user, trimmed to the history budget. */
export function buildTurns(rows: { role: "user" | "assistant"; content: string }[]): ChatTurn[] {
  const kept: { role: "user" | "assistant"; content: string }[] = [];
  let chars = 0;
  for (let i = rows.length - 1; i >= 0; i--) {
    const r = rows[i]!;
    if (!r.content.trim()) continue;
    if (chars + r.content.length > MAX_HISTORY_CHARS && kept.length > 0) break;
    chars += r.content.length;
    kept.unshift(r);
  }
  while (kept.length && kept[0]!.role !== "user") kept.shift();
  const turns: ChatTurn[] = [];
  for (const r of kept) {
    const prev = turns.at(-1);
    if (prev && prev.role === r.role) prev.content.push({ type: "text", text: r.content });
    else turns.push({ role: r.role, content: [{ type: "text", text: r.content }] });
  }
  return turns;
}

export function titleFrom(text: string): string {
  const oneLine = text.replace(/\s+/g, " ").trim();
  return oneLine.length <= 60 ? oneLine : `${oneLine.slice(0, 57).trimEnd()}…`;
}

function toHttpError(e: unknown): HttpError {
  if (e instanceof HttpError) return e;
  if (e instanceof AIDisabledError) return new HttpError("ai_disabled", "AI answers are paused right now. Please try again later.");
  if (e instanceof NoProviderAvailableError) {
    const timedOut = e.attempts.length > 0 && e.attempts.every((a) => /timeout|aborted/i.test(a.error));
    return timedOut
      ? new HttpError("provider_timeout", "The AI service took too long to respond. Please try again.")
      : new HttpError("provider_unavailable", "The AI service is unavailable. Please try again.");
  }
  if (e instanceof ProviderError) {
    if (e.kind === "timeout") return new HttpError("provider_timeout", "The AI service took too long to respond. Please try again.");
    return new HttpError("provider_unavailable", "The AI service is unavailable. Please try again.");
  }
  if (e instanceof Error && e.name === "TimeoutError") return new HttpError("provider_timeout", "The AI service took too long to respond. Please try again.");
  return new HttpError("internal", "Something went wrong. Please try again.");
}
