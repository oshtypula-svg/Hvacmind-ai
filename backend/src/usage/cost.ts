import type { ProviderModelConfig } from "../providers/types.ts";

/** Estimated request cost in USD, rounded to 6 decimals (matches usage_events.estimated_cost_usd). */
export function estimateCostUsd(
  cfg: Pick<ProviderModelConfig, "inputCostPerMTokUsd" | "outputCostPerMTokUsd">,
  inputTokens: number,
  outputTokens: number,
): number {
  if (inputTokens < 0 || outputTokens < 0) throw new RangeError("token counts must be non-negative");
  const usd = (inputTokens * cfg.inputCostPerMTokUsd + outputTokens * cfg.outputCostPerMTokUsd) / 1_000_000;
  return Math.round(usd * 1e6) / 1e6;
}

export interface QuotaCheck { allowed: boolean; reason?: "daily_requests" | "monthly_tokens" | "spend_cap" }

/** Pure quota decision; the Worker supplies current counters from usage_events / KV. */
export function checkQuota(p: {
  dailyRequestsUsed: number; dailyRequestLimit: number | null;
  monthlyOutputTokensUsed: number; monthlyOutputTokenLimit: number | null;
  globalSpendTodayUsd: number; globalDailySpendCapUsd: number;
}): QuotaCheck {
  if (p.globalSpendTodayUsd >= p.globalDailySpendCapUsd) return { allowed: false, reason: "spend_cap" };
  if (p.dailyRequestLimit !== null && p.dailyRequestsUsed >= p.dailyRequestLimit) return { allowed: false, reason: "daily_requests" };
  if (p.monthlyOutputTokenLimit !== null && p.monthlyOutputTokensUsed >= p.monthlyOutputTokenLimit) return { allowed: false, reason: "monthly_tokens" };
  return { allowed: true };
}
