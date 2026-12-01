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

/**
 * HVACMind API v1 — Cloudflare Worker entry point.
 * Every response carries `x-request-id`. Errors use the ApiError body from contracts/api.ts.
 */
export default {
  async fetch(req: Request, env: Env, ctx: ExecutionContextLike): Promise<Response> {
    return handle(req, env, ctx);
  },
};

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

  const seg = path.split("/").slice(2); // after "/v1"
  const [a, b, c] = seg;

  if (a === "me" && seg.length === 1 && method === "GET") return json(await me(admin, user), requestId);
  if (a === "usage" && seg.length === 1 && method === "GET") return json(await usage(admin, user), requestId);

  if (a === "chat" && b === "stream" && seg.length === 2 && method === "POST") {
    return handleChatStream({ env, user, admin, requestId, ctx, providers: opts.providers ?? providersFor(env) }, await readJson(req), req.signal);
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
    today: { chat_requests: u.daily_chat_requests, image_analyses: 0, document_searches: 0 },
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
