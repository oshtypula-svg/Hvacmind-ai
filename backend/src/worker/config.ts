import type { Plan } from "../contracts/api.ts";
import type { ProviderModelConfig } from "../providers/types.ts";
import { pg, type Db } from "./supabase.ts";

const TTL_MS = 60_000;
let providerCache: { at: number; value: ProviderModelConfig[] } | null = null;
let limitsCache: { at: number; value: Map<Plan, PlanLimits> } | null = null;

export function clearConfigCache(): void { providerCache = null; limitsCache = null; }

interface ProviderRow {
  provider: ProviderModelConfig["provider"]; model: string; purpose: ProviderModelConfig["purpose"];
  enabled: boolean; priority: number; secret_name: string | null; max_output_tokens: number; timeout_ms: number;
  input_cost_per_mtok_usd: string | number; output_cost_per_mtok_usd: string | number;
}

/** Provider routing table, cached per isolate for a minute so a config change applies quickly. */
export async function loadProviderConfigs(admin: Db, now = Date.now()): Promise<ProviderModelConfig[]> {
  if (providerCache && now - providerCache.at < TTL_MS) return providerCache.value;
  const rows = await admin.select<ProviderRow>("ai_provider_configurations",
    "select=provider,model,purpose,enabled,priority,secret_name,max_output_tokens,timeout_ms,input_cost_per_mtok_usd,output_cost_per_mtok_usd");
  const value = rows.map((r): ProviderModelConfig => ({
    provider: r.provider, model: r.model, purpose: r.purpose, enabled: r.enabled, priority: r.priority,
    secretName: r.secret_name, maxOutputTokens: r.max_output_tokens, timeoutMs: r.timeout_ms,
    inputCostPerMTokUsd: Number(r.input_cost_per_mtok_usd), outputCostPerMTokUsd: Number(r.output_cost_per_mtok_usd),
  }));
  providerCache = { at: now, value };
  return value;
}

export interface PlanLimits {
  plan: Plan;
  daily_chat_requests: number | null;
  monthly_output_tokens: number | null;
  daily_image_analyses: number | null;
  max_output_tokens: number;
  max_attachment_bytes: number;
}

export async function loadPlanLimits(admin: Db, plan: Plan, now = Date.now()): Promise<PlanLimits> {
  if (!limitsCache || now - limitsCache.at >= TTL_MS) {
    const rows = await admin.select<PlanLimits & { monthly_output_tokens: number | string | null }>("plan_limits",
      "select=plan,daily_chat_requests,monthly_output_tokens,daily_image_analyses,max_output_tokens,max_attachment_bytes");
    limitsCache = {
      at: now,
      value: new Map(rows.map((r) => [r.plan, { ...r, monthly_output_tokens: r.monthly_output_tokens === null ? null : Number(r.monthly_output_tokens), max_attachment_bytes: Number(r.max_attachment_bytes ?? 10485760) }])),
    };
  }
  const limits = limitsCache.value.get(plan) ?? limitsCache.value.get("free");
  if (!limits) throw new Error("plan_limits not seeded");
  return limits;
}

export interface Subscription { plan: Plan; status: string; expires_at: string | null }

/** Current plan: newest active (or grace/billing-retry) unexpired subscription, else free. */
export async function currentSubscription(admin: Db, userId: string, now = new Date()): Promise<Subscription | null> {
  const rows = await admin.select<Subscription>("subscriptions",
    `select=plan,status,expires_at&user_id=eq.${pg(userId)}&status=in.(active,in_grace_period,in_billing_retry)&order=expires_at.desc.nullslast&limit=5`);
  return rows.find((r) => r.expires_at === null || new Date(r.expires_at) > now) ?? null;
}

export interface UsageSnapshot { daily_chat_requests: number; monthly_output_tokens: number; global_spend_today_usd: number; daily_image_analyses: number }

export async function usageSnapshot(admin: Db, userId: string): Promise<UsageSnapshot> {
  const rows = await admin.rpc<Record<string, string | number>[]>("usage_snapshot", { p_user_id: userId });
  const r = rows[0] ?? {};
  return {
    daily_chat_requests: Number(r.daily_chat_requests ?? 0),
    monthly_output_tokens: Number(r.monthly_output_tokens ?? 0),
    global_spend_today_usd: Number(r.global_spend_today_usd ?? 0),
    daily_image_analyses: Number(r.daily_image_analyses ?? 0),
  };
}
