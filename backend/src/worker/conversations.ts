import { AI_MODES, type AIMode, type Citation, type Conversation, type Message, type Page } from "../contracts/api.ts";
import type { AuthUser } from "./auth.ts";
import { HttpError, isUuid } from "./http.ts";
import { pg, type Db } from "./supabase.ts";

/** Conversation CRUD runs with the caller's JWT, so row-level security enforces ownership. */

const CONV_COLS = "id,title,mode,is_saved,user_equipment_id,diagnostic_session_id,last_message_at,created_at,updated_at";
const MSG_COLS = "id,conversation_id,role,content,status,mode,replaces_message_id,created_at";

export async function listConversations(db: Db, url: URL): Promise<Page<Conversation>> {
  const limit = clampInt(url.searchParams.get("limit"), 1, 100, 50);
  const filters = [`select=${CONV_COLS}`, "order=last_message_at.desc,id.desc", `limit=${limit + 1}`];
  const saved = url.searchParams.get("saved");
  if (saved === "true") filters.push("is_saved=eq.true");
  const cursor = url.searchParams.get("cursor");
  if (cursor) {
    const c = decodeCursor(cursor);
    filters.push(`or=(last_message_at.lt.${pg(c.at)},and(last_message_at.eq.${pg(c.at)},id.lt.${pg(c.id)}))`);
  }
  const rows = await db.select<Conversation>("conversations", filters.join("&"));
  const items = rows.slice(0, limit);
  const last = items.at(-1);
  return { items, next_cursor: rows.length > limit && last ? encodeCursor(last.last_message_at, last.id) : null };
}

export async function createConversation(db: Db, user: AuthUser, body: Record<string, unknown>): Promise<Conversation> {
  const row: Record<string, unknown> = { user_id: user.id };
  if (body.id !== undefined) {
    if (!isUuid(body.id)) throw invalid("id", "must be a UUID");
    row.id = body.id;
  }
  if (body.title !== undefined) row.title = validTitle(body.title);
  if (body.mode !== undefined) row.mode = validMode(body.mode);
  const inserted = await db.insert<Conversation>("conversations", row, { query: `select=${CONV_COLS}`, ignoreDuplicates: true });
  if (inserted[0]) return inserted[0];
  // Same id already exists: idempotent if it is the caller's, otherwise invisible (RLS) => conflict.
  const existing = await getConversationRow(db, String(row.id));
  if (!existing) throw new HttpError("conflict", "That conversation id is already in use.");
  return existing;
}

interface CitationRow {
  message_id: string; ordinal: number; document_chunk_id: string | null; manufacturer_name: string | null; document_title: string;
  document_revision: string | null; page_number: number | null; section_title: string | null; source_url: string | null;
}

export async function getConversation(db: Db, id: string): Promise<Conversation & { messages: Message[] }> {
  if (!isUuid(id)) throw new HttpError("not_found", "Conversation not found.");
  const conv = await getConversationRow(db, id);
  if (!conv) throw new HttpError("not_found", "Conversation not found.");
  const msgs = await db.select<Omit<Message, "attachments" | "citations" | "feedback">>("messages",
    `select=${MSG_COLS}&conversation_id=eq.${pg(id)}&order=created_at.asc,id.asc&limit=1000`);
  const feedback = msgs.length
    ? await db.select<{ message_id: string; rating: -1 | 1 }>("response_feedback", `select=message_id,rating&message_id=in.(${msgs.map((m) => pg(m.id)).join(",")})`)
    : [];
  const fb = new Map(feedback.map((f) => [f.message_id, f.rating]));
  const assistantIds = msgs.filter((m) => m.role === "assistant").map((m) => pg(m.id));
  const citationRows = assistantIds.length
    ? await db.select<CitationRow>("citations",
      `select=message_id,ordinal,document_chunk_id,manufacturer_name,document_title,document_revision,page_number,section_title,source_url&message_id=in.(${assistantIds.join(",")})&order=ordinal.asc`)
    : [];
  const cites = new Map<string, Citation[]>();
  for (const c of citationRows) {
    const list = cites.get(c.message_id) ?? [];
    list.push({
      ordinal: c.ordinal, manufacturer: c.manufacturer_name, document_title: c.document_title, document_revision: c.document_revision,
      page_number: c.page_number, section_title: c.section_title, source_url: c.source_url, document_chunk_id: c.document_chunk_id,
    });
    cites.set(c.message_id, list);
  }
  return { ...conv, messages: msgs.map((m) => ({ ...m, attachments: [], citations: cites.get(m.id) ?? [], feedback: fb.get(m.id) ?? null })) };
}

export async function updateConversation(db: Db, id: string, body: Record<string, unknown>): Promise<Conversation> {
  if (!isUuid(id)) throw new HttpError("not_found", "Conversation not found.");
  const patch: Record<string, unknown> = {};
  if (body.title !== undefined) patch.title = validTitle(body.title);
  if (body.is_saved !== undefined) {
    if (typeof body.is_saved !== "boolean") throw invalid("is_saved", "must be true or false");
    patch.is_saved = body.is_saved;
  }
  if (body.mode !== undefined) patch.mode = validMode(body.mode);
  if (Object.keys(patch).length === 0) throw invalid("body", "nothing to update");
  const rows = await db.update<Conversation>("conversations", `id=eq.${pg(id)}&select=${CONV_COLS}`, patch);
  if (!rows[0]) throw new HttpError("not_found", "Conversation not found.");
  return rows[0];
}

export async function deleteConversation(db: Db, id: string): Promise<void> {
  if (!isUuid(id)) throw new HttpError("not_found", "Conversation not found.");
  const n = await db.delete("conversations", `id=eq.${pg(id)}`);
  if (n === 0) throw new HttpError("not_found", "Conversation not found.");
}

export async function setFeedback(db: Db, user: AuthUser, messageId: string, body: Record<string, unknown>): Promise<void> {
  if (!isUuid(messageId)) throw new HttpError("not_found", "Message not found.");
  if (body.rating !== 1 && body.rating !== -1) throw invalid("rating", "must be 1 or -1");
  const reasons = ["incorrect", "unsafe", "fabricated", "unhelpful", "too_long", "missing_citation", "helpful", "other"];
  if (body.reason !== undefined && (typeof body.reason !== "string" || !reasons.includes(body.reason))) throw invalid("reason", "unknown reason");
  if (body.comment !== undefined && (typeof body.comment !== "string" || body.comment.length > 2000)) throw invalid("comment", "max 2000 characters");
  const msg = await db.select<{ id: string }>("messages", `select=id&id=eq.${pg(messageId)}&role=eq.assistant`);
  if (!msg[0]) throw new HttpError("not_found", "Message not found.");
  await db.insert("response_feedback",
    { message_id: messageId, user_id: user.id, rating: body.rating, reason: body.reason ?? null, comment: body.comment ?? null },
    { query: "on_conflict=message_id,user_id&select=id", upsert: true });
}

async function getConversationRow(db: Db, id: string): Promise<Conversation | undefined> {
  const rows = await db.select<Conversation>("conversations", `select=${CONV_COLS}&id=eq.${pg(id)}`);
  return rows[0];
}

export function validTitle(v: unknown): string {
  if (typeof v !== "string") throw invalid("title", "must be text");
  const t = v.trim();
  if (t.length < 1 || t.length > 200) throw invalid("title", "1 to 200 characters");
  return t;
}

export function validMode(v: unknown): AIMode {
  if (typeof v !== "string" || !(AI_MODES as readonly string[]).includes(v)) throw invalid("mode", "unknown mode");
  return v as AIMode;
}

export const invalid = (field: string, issue: string) =>
  new HttpError("validation_failed", "Some fields are invalid.", { details: [{ field, issue }] });

function clampInt(v: string | null, min: number, max: number, dflt: number): number {
  const n = v === null ? NaN : Number.parseInt(v, 10);
  return Number.isFinite(n) ? Math.min(max, Math.max(min, n)) : dflt;
}

function encodeCursor(at: string, id: string): string {
  return btoa(`${at}|${id}`).replace(/=+$/, "");
}
function decodeCursor(c: string): { at: string; id: string } {
  try {
    const [at, id] = atob(c).split("|");
    if (!at || !isUuid(id) || Number.isNaN(Date.parse(at))) throw new Error("bad");
    return { at, id };
  } catch {
    throw invalid("cursor", "invalid cursor");
  }
}
