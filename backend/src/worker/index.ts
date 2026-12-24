import { MockProvider } from "../providers/mock.ts";
import { AnthropicProvider } from "../providers/anthropic.ts";
import type { RouterOptions } from "../providers/router.ts";
import type { Me, UsageSummary } from "../contracts/api.ts";
import { authenticate, type AuthUser } from "./auth.ts";
import { cancelChat, handleChatStream } from "./chat.ts";
import { currentSubscription, loadPlanLimits, usageSnapshot } from "./config.ts";
import { createConversation, deleteConversation, getConversation, listConversations, setFeedback, updateConversation } from "./conversations.ts";
import { flag, type Env, type ExecutionContextLike } from "./env.ts";
import { HttpError, errorResponse, json, newRequestId, noContent, readJson } from "./http.ts";
import { Db, pg } from "./supabase.ts";
import { Storage } from "./storage.ts";
import { BUCKET as ATTACHMENTS_BUCKET, completeAttachment, createAttachment, deleteAttachment } from "./attachments.ts";
import { createEquipment, deleteEquipment, getEquipment, listEquipment, reviewScan, updateEquipment } from "./equipment.ts";
import {
  addMeasurement, addStep, createSession, getPreferences, getSession, listRepairCases, listSessions, resolveSession, reviewRepairCase,
  updatePreferences, updateSession, updateStep,
} from "./diagnostics.ts";

/**
 * HVACMind API v1 — Cloudflare Worker entry point.
 * Every response carries `x-request-id`. Errors use the ApiError body from contracts/api.ts.
 */
export default {
  async fetch(req: Request, env: Env, ctx: ExecutionContextLike): Promise<Response> {
    return handle(req, env, ctx);
  },
  /** Daily housekeeping (cron in wrangler.jsonc): retention purge and unlinked uploads. */
  async scheduled(_event: unknown, env: Env, ctx: ExecutionContextLike): Promise<void> {
    ctx.waitUntil(housekeeping(env));
  },
};

export async function housekeeping(env: Env, fetchImpl?: typeof fetch): Promise<{ conversations: number; attachments: number }> {
  requireConfig(env);
  const cfg = { url: env.SUPABASE_URL, publishableKey: env.SUPABASE_PUBLISHABLE_KEY, secretKey: env.SUPABASE_SECRET_KEY, fetchImpl };
  const admin = Db.admin(cfg);
  const conversations = Number(await admin.rpc<number>("purge_expired_conversations", {}));
  const orphans = await admin.rpc<{ storage_path: string }[]>("purge_orphan_attachments", {});
  await new Storage(cfg).remove(ATTACHMENTS_BUCKET, orphans.map((o) => o.storage_path));
  console.log(JSON.stringify({ level: "info", event: "housekeeping", conversations, attachments: orphans.length }));
  return { conversations, attachments: orphans.length };
}

export interface HandleOptions { fetchImpl?: typeof fetch; providers?: RouterOptions["providers"] }

export async function handle(req: Request, env: Env, ctx: ExecutionContextLike, opts: HandleOptions = {}): Promise<Response> {
  const requestId = newRequestId();
  const started = Date.now();
  const url = new URL(req.url);
  let res: Response;
  try {
    res = await route(req, url, env, ctx, requestId, opts);
  } catch (e) {
    res = errorResponse(e, requestId);
  }
  // Access log: method, path template, status, latency. Never bodies, tokens or user text.
  console.log(JSON.stringify({ level: "info", request_id: requestId, method: req.method, path: templatePath(url.pathname), status: res.status, ms: Date.now() - started }));
  return res;
}

async function route(req: Request, url: URL, env: Env, ctx: ExecutionContextLike, requestId: string, opts: HandleOptions): Promise<Response> {
  const path = url.pathname.replace(/\/+$/, "") || "/";
  const method = req.method.toUpperCase();

  if (path === "/v1/health" && method === "GET") {
    return json({ status: "ok", ai_disabled: flag(env.AI_DISABLED), environment: env.ENVIRONMENT ?? "development" }, requestId);
  }
  if (!path.startsWith("/v1/")) throw new HttpError("not_found", "Not found.");

  requireConfig(env);
  const dbCfg = { url: env.SUPABASE_URL, publishableKey: env.SUPABASE_PUBLISHABLE_KEY, secretKey: env.SUPABASE_SECRET_KEY, fetchImpl: opts.fetchImpl };
  const user = await authenticate(req, { supabaseUrl: env.SUPABASE_URL, jwtSecret: env.SUPABASE_JWT_SECRET, fetchImpl: opts.fetchImpl });
  const db = Db.forUser(dbCfg, user.token);
  const admin = Db.admin(dbCfg);
  const storage = new Storage(dbCfg);

  const seg = path.split("/").slice(2); // after "/v1"
  const [a, b, c] = seg;

  if (a === "me" && seg.length === 1 && method === "GET") return json(await me(admin, user), requestId);
  if (a === "usage" && seg.length === 1 && method === "GET") return json(await usage(admin, user), requestId);

  if (a === "chat" && b === "stream" && seg.length === 2 && method === "POST") {
    return handleChatStream({ env, user, admin, db, storage, requestId, ctx, providers: opts.providers ?? providersFor(env) }, await readJson(req), req.signal);
  }
  if (a === "chat" && b && c === "cancel" && seg.length === 3 && method === "POST") {
    return json({ request_id: b, cancelled: cancelChat(b, user.id) }, requestId);
  }

  if (a === "conversations") {
    if (seg.length === 1 && method === "GET") return json(await listConversations(db, url), requestId);
    if (seg.length === 1 && method === "POST") return json(await createConversation(db, user, await readJson(req)), requestId, 201);
    if (seg.length === 2 && b) {
      if (method === "GET") return json(await getConversation(db, b), requestId);
      if (method === "PATCH") return json(await updateConversation(db, b, await readJson(req)), requestId);
      if (method === "DELETE") { await deleteConversation(db, b); return noContent(requestId); }
    }
  }
  if (a === "preferences" && seg.length === 1) {
    if (method === "GET") return json(await getPreferences(db, user), requestId);
    if (method === "PATCH") return json(await updatePreferences(db, user, await readJson(req)), requestId);
  }
  if (a === "attachments") {
    if (seg.length === 1 && method === "POST") return json(await createAttachment(admin, storage, user, await readJson(req)), requestId, 201);
    if (seg.length === 3 && b && c === "complete" && method === "POST") return json(await completeAttachment(admin, storage, user, b), requestId);
    if (seg.length === 2 && b && method === "DELETE") { await deleteAttachment(admin, storage, user, b); return noContent(requestId); }
  }
  if (a === "equipment") {
    if (seg.length === 2 && b === "scan-results" && method === "POST") return json(await reviewScan(db, await readJson(req)), requestId);
    if (seg.length === 1 && method === "GET") return json(await listEquipment(db), requestId);
    if (seg.length === 1 && method === "POST") return json(await createEquipment(db, user, await readJson(req)), requestId, 201);
    if (seg.length === 2 && b) {
      if (method === "GET") return json(await getEquipment(db, b), requestId);
      if (method === "PATCH") return json(await updateEquipment(db, b, await readJson(req)), requestId);
      if (method === "DELETE") { await deleteEquipment(db, b); return noContent(requestId); }
    }
  }
  if (a === "diagnostics") {
    const d = seg[3];
    if (seg.length === 1 && method === "GET") return json(await listSessions(db), requestId);
    if (seg.length === 1 && method === "POST") return json(await createSession(db, user, await readJson(req)), requestId, 201);
    if (seg.length === 2 && b && method === "GET") return json(await getSession(db, b), requestId);
    if (seg.length === 2 && b && method === "PATCH") return json(await updateSession(db, b, await readJson(req)), requestId);
    if (seg.length === 3 && b && c === "steps" && method === "POST") return json(await addStep(db, user, b, await readJson(req)), requestId, 201);
    if (seg.length === 4 && b && c === "steps" && d && method === "PATCH") return json(await updateStep(db, b, d, await readJson(req)), requestId);
    if (seg.length === 3 && b && c === "measurements" && method === "POST") return json(await addMeasurement(db, user, b, await readJson(req)), requestId, 201);
    if (seg.length === 3 && b && c === "resolve" && method === "POST") return json(await resolveSession(db, user, b, await readJson(req)), requestId);
  }
  if (a === "review" && b === "repair-cases") {
    const id = seg[2];
    if (seg.length === 2 && method === "GET") return json(await listRepairCases(db, user, url), requestId);
    if (seg.length === 3 && id && method === "POST") return json(await reviewRepairCase(db, user, id, await readJson(req)), requestId);
  }
  if (a === "messages" && b && c === "feedback" && seg.length === 3 && method === "POST") {
    await setFeedback(db, user, b, await readJson(req));
    return noContent(requestId);
  }
  throw new HttpError("not_found", "Not found.");
}

export function providersFor(env: Env): RouterOptions["providers"] {
  const p: RouterOptions["providers"] = {};
  if (env.ANTHROPIC_API_KEY) p.anthropic = new AnthropicProvider({ apiKey: env.ANTHROPIC_API_KEY });
  if (flag(env.ALLOW_MOCK_PROVIDER)) p.mock = new MockProvider({ chunkDelayMs: 25 });
  return p;
}

async function me(admin: Db, user: AuthUser): Promise<Me> {
  const profile = (await admin.select<{ display_name: string | null; app_role: Me["app_role"] }>("profiles", `select=display_name,app_role&id=eq.${pg(user.id)}`))[0];
  if (!profile) throw new HttpError("unauthenticated", "Account not found.");
  const sub = await currentSubscription(admin, user.id);
  const limits = await loadPlanLimits(admin, sub?.plan ?? "free");
  return {
    user_id: user.id,
    display_name: profile.display_name,
    app_role: profile.app_role,
    entitlements: {
      plan: limits.plan,
      status: (sub?.status as Me["entitlements"]["status"] | undefined) ?? "none",
      expires_at: sub?.expires_at ?? null,
      limits: { daily_chat_requests: limits.daily_chat_requests, daily_image_analyses: limits.daily_image_analyses, max_output_tokens: limits.max_output_tokens },
    },
  };
}

async function usage(admin: Db, user: AuthUser): Promise<UsageSummary> {
  const sub = await currentSubscription(admin, user.id);
  const u = await usageSnapshot(admin, user.id);
  const tomorrow = new Date();
  tomorrow.setUTCHours(24, 0, 0, 0);
  return {
    plan: sub?.plan ?? "free",
    today: { chat_requests: u.daily_chat_requests, image_analyses: u.daily_image_analyses, document_searches: 0 },
    month: { output_tokens: u.monthly_output_tokens },
    resets_at: tomorrow.toISOString(),
  };
}

function requireConfig(env: Env): void {
  if (!env.SUPABASE_URL || !env.SUPABASE_PUBLISHABLE_KEY || !env.SUPABASE_SECRET_KEY) {
    console.error(JSON.stringify({ level: "error", error: "worker_misconfigured" }));
    throw new HttpError("internal", "Server is not configured.");
  }
}

const UUIDISH = /^[0-9a-f-]{36}$|^req_[0-9a-f]+$/i;
const templatePath = (p: string) => p.split("/").map((s) => (UUIDISH.test(s) ? ":id" : s)).join("/");
