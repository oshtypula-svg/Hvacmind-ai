import { HttpError } from "./http.ts";

/**
 * Verifies Supabase Auth access tokens (JWT).
 * - Asymmetric signing keys (ES256 / RS256): public keys from `<SUPABASE_URL>/auth/v1/.well-known/jwks.json`, cached.
 * - Legacy HS256 shared secret: only when SUPABASE_JWT_SECRET is configured.
 * Checks signature, `exp`, `iss`, `aud = authenticated`, and `role = authenticated`.
 */

export interface AuthUser { id: string; email: string | null; token: string }

interface Jwk { kid?: string; kty: string; alg?: string; crv?: string; x?: string; y?: string; n?: string; e?: string }

export interface AuthConfig {
  supabaseUrl: string;
  jwtSecret?: string | undefined;
  fetchImpl?: typeof fetch;
  now?: () => number; // ms
}

const JWKS_TTL_MS = 10 * 60 * 1000;
const jwksCache = new Map<string, { at: number; keys: Jwk[] }>();

export function clearJwksCache(): void { jwksCache.clear(); }

export async function authenticate(req: Request, cfg: AuthConfig): Promise<AuthUser> {
  const header = req.headers.get("authorization") ?? "";
  const m = /^Bearer\s+([A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]*)$/.exec(header.trim());
  if (!m) throw new HttpError("unauthenticated", "Sign in required.");
  const token = m[1]!;
  const claims = await verifyJwt(token, cfg);
  return { id: claims.sub as string, email: typeof claims.email === "string" ? claims.email : null, token };
}

export async function verifyJwt(token: string, cfg: AuthConfig): Promise<Record<string, unknown>> {
  const parts = token.split(".");
  if (parts.length !== 3) throw new HttpError("unauthenticated", "Invalid session.");
  const [h, p, s] = parts as [string, string, string];
  let header: { alg?: string; kid?: string; typ?: string };
  let claims: Record<string, unknown>;
  try {
    header = JSON.parse(utf8(b64urlDecode(h)));
    claims = JSON.parse(utf8(b64urlDecode(p)));
  } catch {
    throw new HttpError("unauthenticated", "Invalid session.");
  }
  const data = new TextEncoder().encode(`${h}.${p}`);
  const sig = b64urlDecode(s);

  let ok = false;
  if (header.alg === "HS256") {
    if (!cfg.jwtSecret) throw new HttpError("unauthenticated", "Invalid session.");
    const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(cfg.jwtSecret), { name: "HMAC", hash: "SHA-256" }, false, ["verify"]);
    ok = await crypto.subtle.verify("HMAC", key, sig, data);
  } else if (header.alg === "ES256" || header.alg === "RS256") {
    const jwk = await findKey(cfg, header.kid, header.alg);
    if (!jwk) throw new HttpError("unauthenticated", "Invalid session.");
    if (header.alg === "ES256") {
      const key = await crypto.subtle.importKey("jwk", { kty: "EC", crv: "P-256", x: jwk.x, y: jwk.y, ext: true }, { name: "ECDSA", namedCurve: "P-256" }, false, ["verify"]);
      ok = await crypto.subtle.verify({ name: "ECDSA", hash: "SHA-256" }, key, sig, data);
    } else {
      const key = await crypto.subtle.importKey("jwk", { kty: "RSA", n: jwk.n, e: jwk.e, ext: true }, { name: "RSASSA-PKCS1-v1_5", hash: "SHA-256" }, false, ["verify"]);
      ok = await crypto.subtle.verify("RSASSA-PKCS1-v1_5", key, sig, data);
    }
  } else {
    throw new HttpError("unauthenticated", "Invalid session.");
  }
  if (!ok) throw new HttpError("unauthenticated", "Invalid session.");

  const nowSec = Math.floor((cfg.now?.() ?? Date.now()) / 1000);
  const issuer = `${cfg.supabaseUrl.replace(/\/+$/, "")}/auth/v1`;
  const aud = claims.aud;
  const audOk = aud === "authenticated" || (Array.isArray(aud) && aud.includes("authenticated"));
  if (typeof claims.exp !== "number" || claims.exp <= nowSec - 30) throw new HttpError("unauthenticated", "Session expired.");
  if (claims.iss !== issuer || !audOk || claims.role !== "authenticated" || typeof claims.sub !== "string" || claims.sub.length === 0) {
    throw new HttpError("unauthenticated", "Invalid session.");
  }
  return claims;
}

async function findKey(cfg: AuthConfig, kid: string | undefined, alg: string): Promise<Jwk | undefined> {
  const pick = (keys: Jwk[]) => keys.find((k) => (kid === undefined || k.kid === kid) && (k.alg === undefined || k.alg === alg));
  const url = `${cfg.supabaseUrl.replace(/\/+$/, "")}/auth/v1/.well-known/jwks.json`;
  const now = cfg.now?.() ?? Date.now();
  const cached = jwksCache.get(url);
  if (cached && now - cached.at < JWKS_TTL_MS) {
    const k = pick(cached.keys);
    if (k) return k;
  }
  // Unknown kid or stale cache: refetch (handles key rotation).
  const res = await (cfg.fetchImpl ?? fetch)(url, { headers: { accept: "application/json" } });
  if (!res.ok) throw new HttpError("internal", "Auth keys unavailable.");
  const body = (await res.json()) as { keys?: Jwk[] };
  const keys = Array.isArray(body.keys) ? body.keys : [];
  jwksCache.set(url, { at: now, keys });
  return pick(keys);
}

export function b64urlDecode(s: string): Uint8Array<ArrayBuffer> {
  const b64 = s.replace(/-/g, "+").replace(/_/g, "/") + "===".slice((s.length + 3) % 4);
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}
const utf8 = (b: Uint8Array) => new TextDecoder().decode(b);
