/**
 * In-memory stand-in for the parts of Supabase the Worker uses (PostgREST filters it sends,
 * the usage_snapshot RPC and the JWKS endpoint). Row-level security is approximated:
 * requests made with a user JWT only see rows whose user_id (or id for profiles) is that user.
 * TEST DATA ONLY.
 */
type Row = Record<string, unknown>;

export const SUPABASE_URL = "https://test-project.supabase.co";
export const PUBLISHABLE = "sb_publishable_TEST";
export const SECRET = "sb_secret_TEST";

export interface Keys { privateKey: CryptoKey; jwk: JsonWebKey & { kid: string; alg: string } }

export async function makeKeys(kid = "test-key-1"): Promise<Keys> {
  const pair = (await crypto.subtle.generateKey({ name: "ECDSA", namedCurve: "P-256" }, true, ["sign", "verify"])) as CryptoKeyPair;
  const pub = await crypto.subtle.exportKey("jwk", pair.publicKey);
  return { privateKey: pair.privateKey, jwk: { ...pub, kid, alg: "ES256" } };
}

const b64url = (b: Uint8Array | string) =>
  Buffer.from(typeof b === "string" ? new TextEncoder().encode(b) : b).toString("base64url");

export async function signJwt(keys: Keys, claims: Row, header: Row = {}): Promise<string> {
  const h = b64url(JSON.stringify({ alg: "ES256", typ: "JWT", kid: keys.jwk.kid, ...header }));
  const p = b64url(JSON.stringify(claims));
  const sig = new Uint8Array(await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, keys.privateKey, new TextEncoder().encode(`${h}.${p}`)));
  return `${h}.${p}.${b64url(sig)}`;
}

export function userClaims(sub: string, overrides: Row = {}): Row {
  return {
    sub, role: "authenticated", aud: "authenticated", iss: `${SUPABASE_URL}/auth/v1`,
    exp: Math.floor(Date.now() / 1000) + 3600, email: `${sub.slice(0, 4)}@test.invalid`, ...overrides,
  };
}

export class FakeSupabase {
  tables: Record<string, Row[]> = {
    profiles: [], subscriptions: [], plan_limits: [], ai_provider_configurations: [], conversations: [],
    messages: [], usage_events: [], response_feedback: [], citations: [], message_attachments: [],
    user_preferences: [], user_equipment: [], manufacturers: [], equipment_models: [],
    diagnostic_sessions: [], diagnostic_steps: [], diagnostic_measurements: [], repair_cases: [], repair_case_reviews: [],
  };
  /** Supabase Storage objects by "<bucket>/<path>". */
  objects = new Map<string, Uint8Array>();
  /** Licensed, granted chunks visible to `retrieve_document_chunks` (synthetic TEST data only). */
  library: Row[] = [];
  retrievalCalls: Row[] = [];
  failRetrieval = false;
  calls: { method: string; path: string; admin: boolean }[] = [];
  private clock = Date.parse("2026-12-01T10:00:00Z");
  private readonly keys: Keys;
  constructor(keys: Keys) {
    this.keys = keys;
    this.tables.plan_limits = [
      { plan: "free", daily_chat_requests: 20, monthly_output_tokens: 300000, daily_image_analyses: 3, max_output_tokens: 4000 },
      { plan: "pro", daily_chat_requests: 100, monthly_output_tokens: 750000, daily_image_analyses: 30, max_output_tokens: 8000 },
    ];
    this.tables.ai_provider_configurations = [
      cfgRow("anthropic", "claude-haiku-5-5", "chat_simple", 10, "ANTHROPIC_API_KEY", 0.1, 0.5),
      cfgRow("anthropic", "claude-sonnet-5-5", "chat_complex", 10, "ANTHROPIC_API_KEY", 2, 10),
      cfgRow("anthropic", "claude-haiku-5-5", "chat_complex", 20, "ANTHROPIC_API_KEY", 0.1, 0.5),
      cfgRow("mock", "mock-1", "chat_simple", 1000, null, 0, 0),
      cfgRow("mock", "mock-1", "chat_complex", 1000, null, 0, 0),
    ];
  }

  addUser(id: string, appRole = "user"): void {
    this.tables.profiles!.push({ id, display_name: "TEST User", app_role: appRole });
    this.tables.user_preferences!.push({ user_id: id, unit_system: "imperial", default_mode: "ask", appearance: "system", conversation_retention_days: null, consent_model_training: false, consent_share_repairs: false });
  }

  now(): string { this.clock += 1000; return new Date(this.clock).toISOString(); }

  fetch = async (input: RequestInfo | URL, init: RequestInit = {}): Promise<Response> => {
    const url = new URL(typeof input === "string" ? input : input instanceof URL ? input.href : input.url);
    const method = (init.method ?? "GET").toUpperCase();
    if (url.pathname === "/auth/v1/.well-known/jwks.json") return Response.json({ keys: [this.keys.jwk] });
    // Signed upload URL: no API key, the token in the URL authorizes one PUT.
    if (url.pathname.startsWith("/storage/v1/object/upload/sign/") && method === "PUT") {
      if (url.searchParams.get("token") !== "TEST-UPLOAD-TOKEN") return Response.json({ message: "bad token" }, { status: 403 });
      this.objects.set(url.pathname.replace("/storage/v1/object/upload/sign/", ""), new Uint8Array(await new Response(init.body as BodyInit).arrayBuffer()));
      return Response.json({ Key: "ok" });
    }
    const headers = new Headers(init.headers);
    const admin = headers.get("apikey") === SECRET;
    if (!admin && headers.get("apikey") !== PUBLISHABLE) return Response.json({ message: "bad key" }, { status: 401 });
    if (admin && headers.has("authorization")) return Response.json({ message: "new secret keys are not bearer tokens" }, { status: 401 });
    const sub = admin ? null : subFromBearer(headers.get("authorization"));
    if (url.pathname.startsWith("/storage/v1/")) {
      if (!admin) return Response.json({ message: "storage is backend-only in these tests" }, { status: 403 });
      const rest = url.pathname.replace("/storage/v1/object/", "");
      if (rest.startsWith("upload/sign/") && method === "POST") return Response.json({ url: `/object/${rest}?token=TEST-UPLOAD-TOKEN` });
      if (method === "GET") {
        const o = this.objects.get(rest);
        return o ? new Response(new Uint8Array(o), { headers: { "content-length": String(o.byteLength) } }) : Response.json({ message: "not found" }, { status: 400 });
      }
      if (method === "DELETE") {
        const { prefixes } = JSON.parse(String(init.body)) as { prefixes: string[] };
        for (const p of prefixes) this.objects.delete(`${rest}/${p}`);
        return Response.json([]);
      }
      return Response.json({ message: "unsupported" }, { status: 405 });
    }
    const path = url.pathname.replace("/rest/v1/", "");
    this.calls.push({ method, path, admin });
    const body = init.body ? JSON.parse(String(init.body)) : undefined;
    const prefer = headers.get("prefer") ?? "";

    if (path === "rpc/usage_snapshot") {
      if (!admin) return Response.json({ code: "42501" }, { status: 403 });
      const uid = body.p_user_id;
      const day = "2026-12-01";
      const ev = this.tables.usage_events!;
      return Response.json([{
        daily_chat_requests: ev.filter((e) => e.user_id === uid && e.event_type === "chat" && String(e.created_at).startsWith(day)).length,
        monthly_output_tokens: ev.filter((e) => e.user_id === uid).reduce((s, e) => s + Number(e.output_tokens ?? 0), 0),
        global_spend_today_usd: ev.reduce((s, e) => s + Number(e.estimated_cost_usd ?? 0), 0),
      }]);
    }

    if (path === "rpc/purge_expired_conversations") return admin ? Response.json(0) : Response.json({ code: "42501" }, { status: 403 });
    if (path === "rpc/purge_orphan_attachments") {
      if (!admin) return Response.json({ code: "42501" }, { status: 403 });
      const cutoff = new Date(this.clock - 24 * 3600_000).toISOString();
      const stale = this.tables.message_attachments!.filter((a) => a.message_id === null && String(a.created_at) < cutoff);
      this.tables.message_attachments = this.tables.message_attachments!.filter((a) => !stale.includes(a));
      return Response.json(stale.map((a) => ({ storage_path: a.storage_path })));
    }
    if (path === "rpc/retrieve_document_chunks") {
      if (!admin) return Response.json({ code: "42501" }, { status: 403 });
      if (this.failRetrieval) return Response.json({ code: "XX000" }, { status: 500 });
      this.retrievalCalls.push(body);
      const terms = String(body.query_text ?? "").split(" or ").filter(Boolean);
      const models: string[] = body.filter_model_numbers ?? [];
      const hits = this.library
        .map((c) => ({ c, n: terms.filter((t) => String(c.content).toLowerCase().includes(t)).length + (models.some((m) => (c.model_numbers as string[] ?? []).includes(m)) ? 5 : 0) }))
        .filter((h) => h.n > 0)
        .sort((a, b) => b.n - a.n)
        .slice(0, Number(body.match_count ?? 8))
        .map(({ c, n }) => { const { model_numbers: _m, ...rest } = c; return { ...rest, score: n }; });
      return Response.json(hits);
    }

    const table = this.tables[path];
    if (!table) return Response.json({ message: "unknown table" }, { status: 404 });
    const reviewer = !admin && this.tables.profiles!.some((p) => p.id === sub && (p.app_role === "reviewer" || p.app_role === "admin"));
    const ownerCol = path === "profiles" ? "id" : path === "repair_cases" ? "submitted_by" : path === "repair_case_reviews" ? "reviewer_id" : "user_id";
    const visible = (r: Row) => admin || PUBLIC_READ.has(path)
      || (path === "repair_cases" && reviewer) || (path === "repair_case_reviews" && reviewer) || r[ownerCol] === sub;
    const filters = parseFilters(url.searchParams);
    const match = (r: Row) => visible(r) && filters.every((f) => f(r));

    if (method === "GET") {
      let rows = table.filter(match);
      const order = url.searchParams.get("order");
      if (order) {
        const [col, dir] = order.split(",")[0]!.split(".");
        const cmp = (x: unknown, y: unknown) => (typeof x === "number" && typeof y === "number" ? x - y : String(x) < String(y) ? -1 : String(x) > String(y) ? 1 : 0);
        rows = [...rows].sort((a, b) => cmp(a[col!], b[col!]) * (dir === "desc" ? -1 : 1));
      }
      const limit = url.searchParams.get("limit");
      if (limit) rows = rows.slice(0, Number(limit));
      return Response.json(rows.map((r) => ({ ...r })));
    }
    if (method === "POST") {
      const items: Row[] = Array.isArray(body) ? body : [body];
      const out: Row[] = [];
      for (const item of items) {
        if (!admin && path !== "profiles" && item[ownerCol] !== sub) return Response.json({ code: "42501" }, { status: 403 });
        const conflictCols = (url.searchParams.get("on_conflict") ?? "id").split(",");
        const existing = table.find((r) => conflictCols.every((c) => item[c] !== undefined && r[c] === item[c]));
        if (existing) {
          if (prefer.includes("ignore-duplicates")) continue;
          if (prefer.includes("merge-duplicates")) { Object.assign(existing, item); out.push(existing); continue; }
          return Response.json({ code: "23505" }, { status: 409 });
        }
        const ts = this.now();
        const row: Row = { id: crypto.randomUUID(), created_at: ts, updated_at: ts, ...defaults(path, ts), ...item };
        table.push(row);
        if (path === "messages") {
          const conv = this.tables.conversations!.find((c) => c.id === row.conversation_id);
          if (conv) conv.last_message_at = row.created_at;
        }
        out.push(row);
      }
      return Response.json(out, { status: 201 });
    }
    if (method === "PATCH") {
      const rows = table.filter(match);
      for (const r of rows) Object.assign(r, body, { updated_at: this.now() });
      return Response.json(rows);
    }
    if (method === "DELETE") {
      const rows = table.filter(match);
      this.tables[path] = table.filter((r) => !rows.includes(r));
      if (path === "conversations") this.tables.messages = this.tables.messages!.filter((m) => !rows.some((c) => c.id === m.conversation_id));
      return Response.json(rows);
    }
    return Response.json({ message: "unsupported" }, { status: 405 });
  };
}

function cfgRow(provider: string, model: string, purpose: string, priority: number, secret: string | null, inp: number, out: number): Row {
  return {
    provider, model, purpose, enabled: true, priority, secret_name: secret, max_output_tokens: purpose === "chat_complex" ? 8000 : 4000,
    timeout_ms: 30000, input_cost_per_mtok_usd: String(inp), output_cost_per_mtok_usd: String(out),
  };
}

const PUBLIC_READ = new Set(["manufacturers", "equipment_models", "plan_limits"]);

function defaults(table: string, ts: string): Row {
  if (table === "message_attachments") return { status: "pending", message_id: null, width: null, height: null, page_count: null };
  if (table === "user_equipment") return { nickname: null, manufacturer_name: null, model_number: null, serial_number: null, equipment_type: null, location_label: null, nameplate: {}, source: "manual", confirmed_at: null, notes: null };
  if (table === "diagnostic_sessions") return { user_equipment_id: null, equipment_type: null, manufacturer_name: null, model_number: null, serial_number: null, reported_symptoms: [], fault_codes: [], operating_conditions: {}, state: {}, status: "open", final_repair: null, repair_outcome: null, resolved_at: null };
  if (table === "conversations") return { title: "New conversation", mode: "ask", is_saved: false, user_equipment_id: null, diagnostic_session_id: null, last_message_at: ts };
  if (table === "messages") return { status: "complete", mode: null, replaces_message_id: null };
  if (table === "diagnostic_measurements") return { measured_at: ts, step_id: null, measurement_point: null, notes: null };
  return {};
}

function subFromBearer(h: string | null): string | null {
  const t = h?.replace(/^Bearer /, "");
  if (!t) return null;
  try { return JSON.parse(Buffer.from(t.split(".")[1]!, "base64url").toString()).sub ?? null; } catch { return null; }
}

function parseFilters(params: URLSearchParams): ((r: Row) => boolean)[] {
  const skip = new Set(["select", "order", "limit", "on_conflict", "or"]);
  const out: ((r: Row) => boolean)[] = [];
  for (const [col, expr] of params) {
    if (skip.has(col)) continue;
    const dot = expr.indexOf(".");
    const op = expr.slice(0, dot);
    const val = expr.slice(dot + 1);
    switch (op) {
      case "eq": out.push((r) => String(r[col]) === val); break;
      case "in": { const set = new Set(val.replace(/^\(|\)$/g, "").split(",")); out.push((r) => set.has(String(r[col]))); break; }
      case "gt": out.push((r) => String(r[col]) > val); break;
      case "gte": out.push((r) => String(r[col]) >= val); break;
      case "lt": out.push((r) => String(r[col]) < val); break;
      default: throw new Error(`fake supabase: unsupported filter ${op}`);
    }
  }
  return out;
}
