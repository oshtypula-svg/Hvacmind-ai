import { HttpError } from "./http.ts";

/**
 * Minimal PostgREST client for Supabase.
 * - `forUser(jwt)`: publishable key + the caller's JWT, so row-level security applies.
 * - `admin()`: secret key; bypasses RLS. Used only for backend-only writes (assistant
 *   messages, usage events) and always filtered by the authenticated user's id.
 */
export interface DbConfig { url: string; publishableKey: string; secretKey: string; fetchImpl?: typeof fetch }

export class Db {
  private readonly base: string;
  private readonly headers: Record<string, string>;
  private readonly fetchImpl: typeof fetch;

  constructor(base: string, headers: Record<string, string>, fetchImpl: typeof fetch) {
    this.base = base;
    this.headers = headers;
    this.fetchImpl = fetchImpl;
  }

  static forUser(cfg: DbConfig, jwt: string): Db {
    return new Db(restBase(cfg.url), { apikey: cfg.publishableKey, authorization: `Bearer ${jwt}` }, cfg.fetchImpl ?? fetch);
  }

  static admin(cfg: DbConfig): Db {
    const h: Record<string, string> = { apikey: cfg.secretKey };
    // Legacy service_role keys are JWTs and must also be sent as a bearer token; new sb_secret_ keys must not.
    if (cfg.secretKey.startsWith("eyJ")) h.authorization = `Bearer ${cfg.secretKey}`;
    return new Db(restBase(cfg.url), h, cfg.fetchImpl ?? fetch);
  }

  async select<T>(table: string, query: string): Promise<T[]> {
    return (await this.call("GET", `/${table}?${query}`)) as T[];
  }

  async insert<T>(table: string, rows: object | object[], opts: { query?: string; ignoreDuplicates?: boolean; upsert?: boolean } = {}): Promise<T[]> {
    const prefer = ["return=representation"];
    if (opts.ignoreDuplicates) prefer.push("resolution=ignore-duplicates");
    else if (opts.upsert) prefer.push("resolution=merge-duplicates");
    return (await this.call("POST", `/${table}${opts.query ? `?${opts.query}` : ""}`, rows, prefer.join(","))) as T[];
  }

  async update<T>(table: string, query: string, patch: object): Promise<T[]> {
    return (await this.call("PATCH", `/${table}?${query}`, patch, "return=representation")) as T[];
  }

  async delete(table: string, query: string): Promise<number> {
    const rows = (await this.call("DELETE", `/${table}?${query}`, undefined, "return=representation")) as unknown[];
    return rows.length;
  }

  async rpc<T>(fn: string, args: object): Promise<T> {
    return (await this.call("POST", `/rpc/${fn}`, args)) as T;
  }

  private async call(method: string, path: string, body?: unknown, prefer?: string): Promise<unknown> {
    const headers: Record<string, string> = { ...this.headers, accept: "application/json" };
    if (body !== undefined) headers["content-type"] = "application/json";
    if (prefer) headers.prefer = prefer;
    const init: RequestInit = { method, headers };
    if (body !== undefined) init.body = JSON.stringify(body);
    const res = await this.fetchImpl(`${this.base}${path}`, init);
    if (res.status === 204) return [];
    const text = await res.text();
    if (!res.ok) {
      let code = "";
      try { code = String((JSON.parse(text) as { code?: string }).code ?? ""); } catch { /* not JSON */ }
      // Log status + Postgres error code only (never row data).
      console.error(JSON.stringify({ level: "error", db: method, status: res.status, pg_code: code }));
      if (code === "23505") throw new HttpError("conflict", "That item already exists.");
      if (code === "23503" || code === "42501" || res.status === 401 || res.status === 403) throw new HttpError("not_found", "Not found.");
      if (code === "22P02" || code === "23514") throw new HttpError("validation_failed", "Invalid value.");
      throw new HttpError("internal", "Database request failed.");
    }
    return text.length ? JSON.parse(text) : [];
  }
}

const restBase = (url: string) => `${url.replace(/\/+$/, "")}/rest/v1`;

/** Encodes a value for a PostgREST filter, e.g. eq.<value>. */
export const pg = (v: string | number | boolean) => encodeURIComponent(String(v));
