import {
  ProviderError,
  type AIProvider,
  type GenerateRequest,
  type ModelPurpose,
  type ProviderId,
  type ProviderModelConfig,
  type ProviderStreamEvent,
} from "./types.ts";

export interface RouterOptions {
  providers: Partial<Record<ProviderId, AIProvider>>;
  configs: ProviderModelConfig[];
  /** Emergency shutdown: when true, no provider is called at all. */
  aiDisabled: boolean;
  /** Worker env, used to check that a config's secret exists (value never read here). */
  hasSecret: (name: string) => boolean;
}

export class AIDisabledError extends Error {
  constructor() { super("AI is disabled by the emergency switch"); this.name = "AIDisabledError"; }
}
export class NoProviderAvailableError extends Error {
  readonly attempts: { provider: ProviderId; model: string; error: string }[];
  constructor(attempts: { provider: ProviderId; model: string; error: string }[]) {
    super("No AI provider available");
    this.attempts = attempts;
    this.name = "NoProviderAvailableError";
  }
}

/** Ordered list of usable configs for a purpose. */
export function candidatesFor(purpose: ModelPurpose, opts: RouterOptions): ProviderModelConfig[] {
  return opts.configs
    .filter((c) => c.purpose === purpose && c.enabled)
    .filter((c) => opts.providers[c.provider] !== undefined)
    .filter((c) => c.provider === "mock" || (c.secretName !== null && opts.hasSecret(c.secretName)))
    .sort((a, b) => a.priority - b.priority);
}

/**
 * Streams from the first healthy provider. Falls back to the next candidate ONLY if
 * the failure happens before any text was emitted (we never splice two models'
 * output into one answer).
 */
export async function* routeStream(
  purpose: ModelPurpose,
  req: GenerateRequest,
  opts: RouterOptions,
): AsyncGenerator<ProviderStreamEvent & { _config?: ProviderModelConfig }> {
  if (opts.aiDisabled) throw new AIDisabledError();
  const attempts: { provider: ProviderId; model: string; error: string }[] = [];
  for (const cfg of candidatesFor(purpose, opts)) {
    const provider = opts.providers[cfg.provider]!;
    const timeout = AbortSignal.timeout(cfg.timeoutMs);
    const signal = AbortSignal.any([req.signal, timeout]);
    let emitted = false;
    try {
      for await (const ev of provider.stream(cfg.model, {
        ...req,
        signal,
        maxOutputTokens: Math.min(req.maxOutputTokens, cfg.maxOutputTokens),
      })) {
        if (!emitted) {
          emitted = true;
          yield { ...ev, _config: cfg };
        } else {
          yield ev;
        }
      }
      return;
    } catch (e) {
      if (req.signal.aborted) throw e;
      const retryable = e instanceof ProviderError ? e.retryable : true;
      attempts.push({ provider: cfg.provider, model: cfg.model, error: e instanceof Error ? e.message : String(e) });
      if (emitted || !retryable) throw e;
    }
  }
  throw new NoProviderAvailableError(attempts);
}
