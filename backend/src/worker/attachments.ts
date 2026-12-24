import type { Attachment, AttachmentKind } from "../contracts/api.ts";
import type { ContentPart } from "../providers/types.ts";
import type { AuthUser } from "./auth.ts";
import { loadPlanLimits, currentSubscription } from "./config.ts";
import { invalid } from "./conversations.ts";
import { HttpError, isUuid } from "./http.ts";
import type { Storage } from "./storage.ts";
import { pg, type Db } from "./supabase.ts";

export const BUCKET = "attachments";
export const MAX_ATTACHMENTS_PER_MESSAGE = 6;
/** Types the AI provider can read. HEIC is converted to JPEG on the device before upload. */
const MIME: Record<string, { kind: AttachmentKind; ext: string }> = {
  "image/jpeg": { kind: "image", ext: "jpg" }, "image/png": { kind: "image", ext: "png" }, "application/pdf": { kind: "pdf", ext: "pdf" },
};

interface AttachmentRow {
  id: string; user_id: string; message_id: string | null; kind: AttachmentKind; storage_path: string; mime_type: string;
  byte_size: number; sha256: string | null; status: "pending" | "ready"; width: number | null; height: number | null; page_count: number | null;
}
const COLS = "select=id,user_id,message_id,kind,storage_path,mime_type,byte_size,sha256,status,width,height,page_count";

export function toAttachment(r: AttachmentRow): Attachment {
  return { id: r.id, kind: r.kind, mime_type: r.mime_type, byte_size: r.byte_size, width: r.width, height: r.height, page_count: r.page_count, download_url: null };
}

/** Step 1: validate the declared file, record it as pending, return a signed upload URL. */
export async function createAttachment(admin: Db, storage: Storage, user: AuthUser, body: Record<string, unknown>) {
  const mime = typeof body.mime_type === "string" ? MIME[body.mime_type] : undefined;
  if (!mime) throw invalid("mime_type", "JPEG, PNG or PDF");
  if (body.kind !== mime.kind) throw invalid("kind", `must be ${mime.kind} for ${String(body.mime_type)}`);
  const size = body.byte_size;
  if (typeof size !== "number" || !Number.isInteger(size) || size <= 0) throw invalid("byte_size", "positive integer");
  const sub = await currentSubscription(admin, user.id);
  const limits = await loadPlanLimits(admin, sub?.plan ?? "free");
  if (size > limits.max_attachment_bytes) throw new HttpError("payload_too_large", `Files can be up to ${Math.floor(limits.max_attachment_bytes / 1048576)} MB on your plan.`);
  if (typeof body.sha256 !== "string" || !/^[0-9a-f]{64}$/.test(body.sha256)) throw invalid("sha256", "64 lowercase hex characters");

  const id = crypto.randomUUID();
  const path = `${user.id}/${id}.${mime.ext}`;
  await admin.insert("message_attachments", {
    id, user_id: user.id, kind: mime.kind, storage_path: path, mime_type: body.mime_type, byte_size: size, sha256: body.sha256, status: "pending",
  }, { query: "select=id" });
  const uploadUrl = await storage.signUpload(BUCKET, path);
  return { attachment_id: id, upload_url: uploadUrl, expires_at: new Date(Date.now() + 2 * 3600_000).toISOString() };
}

/** Step 2: after the upload, check the stored bytes really are what was declared. */
export async function completeAttachment(admin: Db, storage: Storage, user: AuthUser, id: string): Promise<Attachment> {
  const row = await ownRow(admin, user, id);
  if (row.status === "ready") return toAttachment(row);
  const bytes = await storage.download(BUCKET, row.storage_path, row.byte_size);
  const reject = async (why: string) => {
    await storage.remove(BUCKET, [row.storage_path]).catch(() => undefined);
    await admin.delete("message_attachments", `id=eq.${pg(id)}&user_id=eq.${pg(user.id)}`);
    throw invalid("file", why);
  };
  if (!bytes) return reject("the upload is missing or larger than declared");
  if (bytes.byteLength !== row.byte_size) return reject("size does not match");
  if (!matchesMagic(bytes, row.mime_type)) return reject("file contents do not match its type");
  if ((await sha256Hex(bytes)) !== row.sha256) return reject("checksum does not match");
  const updated = await admin.update<AttachmentRow>("message_attachments", `id=eq.${pg(id)}&user_id=eq.${pg(user.id)}&${COLS}`, { status: "ready" });
  return toAttachment(updated[0] ?? { ...row, status: "ready" });
}

export async function deleteAttachment(admin: Db, storage: Storage, user: AuthUser, id: string): Promise<void> {
  const row = await ownRow(admin, user, id);
  await admin.delete("message_attachments", `id=eq.${pg(id)}&user_id=eq.${pg(user.id)}`);
  await storage.remove(BUCKET, [row.storage_path]).catch(() => undefined);
}

async function ownRow(admin: Db, user: AuthUser, id: string): Promise<AttachmentRow> {
  if (!isUuid(id)) throw new HttpError("not_found", "Attachment not found.");
  const row = (await admin.select<AttachmentRow>("message_attachments", `${COLS}&id=eq.${pg(id)}&user_id=eq.${pg(user.id)}`))[0];
  if (!row) throw new HttpError("not_found", "Attachment not found.");
  return row;
}

/**
 * Loads verified attachments for a chat message as provider content blocks. Each must
 * belong to the user, be verified, and not already belong to a different message.
 */
export async function loadForChat(admin: Db, storage: Storage, user: AuthUser, ids: string[], messageId: string): Promise<{ blocks: ContentPart[]; rows: AttachmentRow[] }> {
  if (!ids.length) return { blocks: [], rows: [] };
  const rows = await admin.select<AttachmentRow>("message_attachments", `${COLS}&user_id=eq.${pg(user.id)}&id=in.(${ids.map(pg).join(",")})`);
  const usable = rows.filter((r) => r.status === "ready" && (r.message_id === null || r.message_id === messageId));
  if (usable.length !== new Set(ids).size) throw invalid("attachment_ids", "one or more attachments are missing, not uploaded yet, or already used");
  const blocks: ContentPart[] = [];
  for (const id of ids) {
    const r = usable.find((x) => x.id === id)!;
    const data = await storage.download(BUCKET, r.storage_path, r.byte_size);
    if (!data) throw invalid("attachment_ids", "an attachment could not be read");
    blocks.push(r.kind === "pdf" ? { type: "document", mimeType: "application/pdf", data } : { type: "image", mimeType: r.mime_type, data });
  }
  return { blocks, rows: usable };
}

export function matchesMagic(b: Uint8Array, mime: string): boolean {
  if (mime === "image/jpeg") return b[0] === 0xff && b[1] === 0xd8 && b[2] === 0xff;
  if (mime === "image/png") return b[0] === 0x89 && b[1] === 0x50 && b[2] === 0x4e && b[3] === 0x47;
  if (mime === "application/pdf") return new TextDecoder("latin1").decode(b.subarray(0, 1024)).includes("%PDF-");
  return false;
}

async function sha256Hex(bytes: Uint8Array): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", new Uint8Array(bytes));
  return [...new Uint8Array(d)].map((x) => x.toString(16).padStart(2, "0")).join("");
}
