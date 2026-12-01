/**
 * Worker bindings. Values marked SECRET are set with `wrangler secret put` and never
 * committed; the rest are plain vars in wrangler.jsonc.
 */
export interface Env {
  /** e.g. https://abcd.supabase.co */
  SUPABASE_URL: string;
  /** Publishable (anon) key — public by design; used with the caller's JWT so RLS applies. */
  SUPABASE_PUBLISHABLE_KEY: string;
  /** SECRET. Secret / service-role key — used only for backend-only writes (assistant messages, usage). */
  SUPABASE_SECRET_KEY: string;
  /** SECRET (optional). Legacy HS256 JWT secret, only if the project still signs with it. */
  SUPABASE_JWT_SECRET?: string;
  /** SECRET (optional). Present => Anthropic models can be used. */
  ANTHROPIC_API_KEY?: string;

  /** "true" => emergency shutdown: no AI provider is called. */
  AI_DISABLED?: string;
  /** "true" => the labelled mock provider may answer (development/staging only). */
  ALLOW_MOCK_PROVIDER?: string;
  /** Global daily AI spend cap in USD across all users (default 5). */
  GLOBAL_DAILY_SPEND_CAP_USD?: string;
  /** "production" | "staging" | "development" */
  ENVIRONMENT?: string;

  /** Optional Cloudflare rate-limit binding (per-user burst limit). */
  CHAT_RATE_LIMITER?: { limit(opts: { key: string }): Promise<{ success: boolean }> };
}

export interface ExecutionContextLike {
  waitUntil(p: Promise<unknown>): void;
}

export const flag = (v: string | undefined): boolean => v?.trim().toLowerCase() === "true";
