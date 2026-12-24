/**
 * HVACMind document library tool (administrators only). Runs with Node on the
 * administrator's own machine:
 *
 *   SUPABASE_URL=... SUPABASE_SECRET_KEY=... node src/admin/ingest.ts <command> [options]
 *
 * The secret key is read from the environment only, never from arguments, and is
 * never printed. Nothing becomes retrievable by the AI until `grant` records the
 * permission basis for `internal_retrieval` (see docs/KNOWLEDGE_BASE.md).
 */
import { readFile } from "node:fs/promises";
import { basename } from "node:path";
import { parseArgs } from "node:util";
import { chunkPages } from "../knowledge/chunker.ts";
import { DOCUMENT_TYPES, guessDocumentType } from "../knowledge/classify.ts";
import { findModelNumbers } from "../knowledge/models.ts";
import { extractPdf, IngestError, sha256Hex } from "../knowledge/pdf.ts";
import { HttpError, isUuid } from "../worker/http.ts";
import { Db, pg } from "../worker/supabase.ts";

export const PERMISSIONS = ["internal_retrieval", "quote_excerpts", "display_full", "redistribute"] as const;
const BUCKET = "documents";

export interface CliDeps {
  env: Record<string, string | undefined>;
  fetchImpl: typeof fetch;
  readFile: (path: string) => Promise<Uint8Array>;
  log: (line: string) => void;
}

export const USAGE = `Usage: node src/admin/ingest.ts <command> [options]

  inspect <file.pdf>                     Read a PDF locally and show what would be stored (no network).
  add <file.pdf> --title T --type TYPE   Upload and index a document (not retrievable until granted).
      [--manufacturer SLUG] [--revision R] [--date YYYY-MM-DD] [--source-url URL]
      [--models M1,M2] [--document-id UUID  (adds a new revision of an existing document)]
  grant <document-id> --permission P --basis "who allowed it, and how"
      [--evidence-url URL] [--expires YYYY-MM-DD]
  revoke <document-id> --permission P
  remove <document-id> --reason "why"    Delete chunks and stored files; citations keep their snapshot.
  list                                   Documents with status, licence and grants.
  add-manufacturer --name N --slug S [--aliases A,B]

  TYPE: ${DOCUMENT_TYPES.join(", ")}
  P:    ${PERMISSIONS.join(", ")}`;

class UsageError extends Error {}

export async function runCli(argv: string[], deps: CliDeps): Promise<number> {
  try {
    await dispatch(argv, deps);
    return 0;
  } catch (e) {
    if (e instanceof UsageError) { deps.log(`Error: ${e.message}\n\n${USAGE}`); return 2; }
    if (e instanceof IngestError) { deps.log(`Error: ${e.message}`); return 1; }
    if (e instanceof HttpError) { deps.log(`Error: ${e.code === "conflict" ? "This exact file (or slug) is already in the library." : e.message}`); return 1; }
    deps.log(`Error: ${e instanceof Error ? e.message : String(e)}`);
    return 1;
  }
}

async function dispatch(argv: string[], deps: CliDeps): Promise<void> {
  const [command, ...rest] = argv;
  const { values, positionals } = parseArgs({
    args: rest, allowPositionals: true, strict: true,
    options: {
      title: { type: "string" }, type: { type: "string" }, manufacturer: { type: "string" }, revision: { type: "string" },
      date: { type: "string" }, "source-url": { type: "string" }, models: { type: "string" }, "document-id": { type: "string" },
      permission: { type: "string" }, basis: { type: "string" }, "evidence-url": { type: "string" }, expires: { type: "string" },
      reason: { type: "string" }, name: { type: "string" }, slug: { type: "string" }, aliases: { type: "string" },
    },
  });
  const one = () => {
    if (positionals.length !== 1) throw new UsageError(`${command} needs exactly one argument`);
    return positionals[0]!;
  };
  const docId = () => {
    const id = one();
    if (!isUuid(id)) throw new UsageError("document id must be a UUID (see `list`)");
    return id;
  };

  switch (command) {
    case "inspect": return inspect(one(), deps);
    case "add": return add(one(), values, deps);
    case "grant": return grant(docId(), values, deps);
    case "revoke": return revoke(docId(), values, deps);
    case "remove": return remove(docId(), values, deps);
    case "list": return list(deps);
    case "add-manufacturer": return addManufacturer(values, deps);
    default: throw new UsageError(command ? `unknown command "${command}"` : "no command");
  }
}

function connect(deps: CliDeps): { db: Db; url: string; key: string } {
  const url = deps.env.SUPABASE_URL;
  const key = deps.env.SUPABASE_SECRET_KEY;
  if (!url || !key) throw new UsageError("set SUPABASE_URL and SUPABASE_SECRET_KEY in the environment (never pass keys as arguments)");
  if (!/^https:\/\/[a-z0-9-]+\.supabase\.co\/?$/.test(url) && !url.startsWith("http://127.0.0.1")) throw new UsageError("SUPABASE_URL must look like https://<ref>.supabase.co");
  return { db: Db.admin({ url, publishableKey: "", secretKey: key, fetchImpl: deps.fetchImpl }), url: url.replace(/\/+$/, ""), key };
}

function storageHeaders(key: string): Record<string, string> {
  const h: Record<string, string> = { apikey: key };
  if (key.startsWith("eyJ")) h.authorization = `Bearer ${key}`;
  return h;
}

async function prepare(path: string, deps: CliDeps) {
  const bytes = await deps.readFile(path);
  const pdf = await extractPdf(bytes);
  const chunks = chunkPages(pdf.pages);
  return { bytes, pdf, chunks, sha256: await sha256Hex(bytes) };
}

async function inspect(path: string, deps: CliDeps): Promise<void> {
  const { bytes, pdf, chunks, sha256 } = await prepare(path, deps);
  const firstText = pdf.pages.slice(0, 3).join("\n");
  deps.log([
    `File:            ${basename(path)} (${bytes.byteLength} bytes)`,
    `SHA-256:         ${sha256}`,
    `Pages:           ${pdf.pageCount}`,
    `PDF title:       ${pdf.title ?? "(none)"}`,
    `Suggested type:  ${guessDocumentType(pdf.title ?? basename(path), firstText)}  (confirm with --type)`,
    `Model candidates: ${findModelNumbers(pdf.pages.join("\n"), 15).join(", ") || "(none)"}  (confirm with --models)`,
    `Chunks:          ${chunks.length}`,
    `Pages with little or no text: ${pdf.lowTextPages.length ? pdf.lowTextPages.join(", ") : "none"}`,
    pdf.lowTextPages.length > pdf.pageCount / 2 ? "Warning: this looks like a scanned PDF. OCR is not supported yet, so most of it would not be searchable." : "",
  ].filter(Boolean).join("\n"));
}

async function add(path: string, v: Record<string, string | boolean | undefined>, deps: CliDeps): Promise<void> {
  const existingId = v["document-id"] as string | undefined;
  if (existingId !== undefined && !isUuid(existingId)) throw new UsageError("--document-id must be a UUID");
  if (!existingId) {
    if (!v.title || typeof v.title !== "string") throw new UsageError("--title is required for a new document");
    if (!v.type || !(DOCUMENT_TYPES as readonly string[]).includes(String(v.type))) throw new UsageError("--type must be one of the listed types");
  }
  if (v.date !== undefined && !/^\d{4}-\d{2}-\d{2}$/.test(String(v.date))) throw new UsageError("--date must be YYYY-MM-DD");
  const { db, url, key } = connect(deps);
  const { bytes, pdf, chunks, sha256 } = await prepare(path, deps);
  if (chunks.length === 0) throw new IngestError("no_text", "No text could be extracted (scanned PDF?). OCR is not supported yet.");

  let manufacturerId: string | null = null;
  if (v.manufacturer) {
    const m = await db.select<{ id: string }>("manufacturers", `select=id&slug=eq.${pg(String(v.manufacturer))}`);
    if (!m[0]) throw new UsageError(`no manufacturer with slug "${v.manufacturer}" (add it with add-manufacturer)`);
    manufacturerId = m[0].id;
  }

  const storagePath = `${sha256.slice(0, 2)}/${sha256}.pdf`;
  const up = await deps.fetchImpl(`${url}/storage/v1/object/${BUCKET}/${storagePath}`, {
    method: "POST", headers: { ...storageHeaders(key), "content-type": "application/pdf", "x-upsert": "false" }, body: new Uint8Array(bytes),
  });
  if (!up.ok && up.status !== 409) throw new Error(`upload failed (HTTP ${up.status})`);
  const uploadedNow = up.ok;

  try {
    const rows = await db.rpc<{ document_id: string; document_version_id: string; chunk_count: number; superseded_version_id: string | null }[]>(
      "ingest_document_version", {
        p: {
          document_id: existingId ?? null,
          document: existingId ? null : {
            manufacturer_id: manufacturerId, title: v.title, document_type: v.type, source_url: v["source-url"] ?? null,
            applicable_models: String(v.models ?? "").split(",").map((s) => s.trim()).filter(Boolean),
          },
          version: {
            revision: v.revision ?? null, publication_date: v.date ?? null, storage_path: storagePath, sha256,
            byte_size: bytes.byteLength, page_count: pdf.pageCount,
          },
          chunks: chunks.map((c) => ({
            chunk_index: c.index, page_start: c.pageStart, page_end: c.pageEnd, section_title: c.sectionTitle,
            content: c.content, model_numbers: c.modelNumbers, token_count: c.tokenEstimate,
          })),
        },
      });
    const r = rows[0]!;
    deps.log([
      `Stored document ${r.document_id}, version ${r.document_version_id}: ${r.chunk_count} chunks from ${pdf.pageCount} pages.`,
      r.superseded_version_id ? `Previous version ${r.superseded_version_id} is now superseded.` : "",
      existingId ? "" : `Not yet retrievable. Record the permission first:\n  node src/admin/ingest.ts grant ${r.document_id} --permission internal_retrieval --basis "..."`,
    ].filter(Boolean).join("\n"));
  } catch (e) {
    // Don't leave an orphaned file behind when indexing failed.
    if (uploadedNow) {
      await deps.fetchImpl(`${url}/storage/v1/object/${BUCKET}`, {
        method: "DELETE", headers: { ...storageHeaders(key), "content-type": "application/json" }, body: JSON.stringify({ prefixes: [storagePath] }),
      }).catch(() => undefined);
    }
    throw e;
  }
}

function permissionArg(v: Record<string, unknown>): (typeof PERMISSIONS)[number] {
  const p = String(v.permission ?? "");
  if (!(PERMISSIONS as readonly string[]).includes(p)) throw new UsageError("--permission must be one of the listed permissions");
  return p as (typeof PERMISSIONS)[number];
}

async function grant(id: string, v: Record<string, string | boolean | undefined>, deps: CliDeps): Promise<void> {
  const permission = permissionArg(v);
  const basis = String(v.basis ?? "").trim();
  if (basis.length < 10) throw new UsageError("--basis must say who gave permission and how (e.g. agreement name or written permission reference)");
  if (v.expires !== undefined && !/^\d{4}-\d{2}-\d{2}$/.test(String(v.expires))) throw new UsageError("--expires must be YYYY-MM-DD");
  const { db } = connect(deps);
  const doc = (await db.select<{ id: string; title: string }>("technical_documents", `select=id,title&id=eq.${pg(id)}`))[0];
  if (!doc) throw new UsageError("document not found");
  await db.insert("document_permissions", {
    document_id: id, permission, granted: true, basis, evidence_url: v["evidence-url"] ?? null,
    expires_at: v.expires ? `${v.expires}T23:59:59Z` : null,
  }, { upsert: true, query: "on_conflict=document_id,permission&select=id" });
  if (permission === "internal_retrieval") await db.update("technical_documents", `id=eq.${pg(id)}`, { license_status: "permitted", license_notes: basis });
  deps.log(`Granted ${permission} for "${doc.title}".${permission === "internal_retrieval" ? " It is now retrievable." : ""}`);
}

async function revoke(id: string, v: Record<string, string | boolean | undefined>, deps: CliDeps): Promise<void> {
  const permission = permissionArg(v);
  const { db } = connect(deps);
  const n = await db.update<{ id: string }>("document_permissions", `document_id=eq.${pg(id)}&permission=eq.${pg(permission)}`, { granted: false });
  if (permission === "internal_retrieval") await db.update("technical_documents", `id=eq.${pg(id)}`, { license_status: "revoked" });
  deps.log(n.length ? `Revoked ${permission}.` : `No ${permission} grant existed.${permission === "internal_retrieval" ? " Licence marked revoked." : ""}`);
}

async function remove(id: string, v: Record<string, string | boolean | undefined>, deps: CliDeps): Promise<void> {
  const reason = String(v.reason ?? "").trim();
  if (!reason) throw new UsageError("--reason is required");
  const { db, url, key } = connect(deps);
  const paths = (await db.rpc<{ storage_path: string }[]>("remove_document", { p_document_id: id, p_reason: reason })).map((r) => r.storage_path);
  if (paths.length) {
    const res = await deps.fetchImpl(`${url}/storage/v1/object/${BUCKET}`, {
      method: "DELETE", headers: { ...storageHeaders(key), "content-type": "application/json" }, body: JSON.stringify({ prefixes: paths }),
    });
    if (!res.ok) { deps.log(`Removed from search, but deleting ${paths.length} stored file(s) failed (HTTP ${res.status}). Delete them in the Supabase dashboard: ${paths.join(", ")}`); return; }
  }
  deps.log(`Removed document ${id}: chunks deleted, ${paths.length} stored file(s) deleted.`);
}

async function list(deps: CliDeps): Promise<void> {
  const { db } = connect(deps);
  const docs = await db.select<{ id: string; title: string; document_type: string; status: string; license_status: string }>(
    "technical_documents", "select=id,title,document_type,status,license_status&order=created_at.desc&limit=500");
  const grants = await db.select<{ document_id: string; permission: string; granted: boolean; expires_at: string | null }>(
    "document_permissions", "select=document_id,permission,granted,expires_at&limit=5000");
  if (!docs.length) { deps.log("The library is empty."); return; }
  for (const d of docs) {
    const g = grants.filter((x) => x.document_id === d.id && x.granted).map((x) => x.permission + (x.expires_at ? ` (until ${x.expires_at.slice(0, 10)})` : ""));
    deps.log(`${d.id}  ${d.status.padEnd(10)} licence=${d.license_status.padEnd(10)} ${d.document_type.padEnd(22)} ${d.title}${g.length ? `\n    grants: ${g.join(", ")}` : ""}`);
  }
}

async function addManufacturer(v: Record<string, string | boolean | undefined>, deps: CliDeps): Promise<void> {
  const name = String(v.name ?? "").trim();
  const slug = String(v.slug ?? "").trim();
  if (!name || !/^[a-z0-9-]+$/.test(slug)) throw new UsageError("--name and a lower-case --slug (letters, digits, dashes) are required");
  const { db } = connect(deps);
  const aliases = String(v.aliases ?? "").split(",").map((s) => s.trim()).filter(Boolean);
  const rows = await db.insert<{ id: string }>("manufacturers", { name, slug, aliases }, { query: "select=id" });
  deps.log(`Added manufacturer ${name} (${rows[0]?.id}).`);
}

// Entry point when run directly with Node.
if (import.meta.url === `file://${process.argv[1]}`) {
  const code = await runCli(process.argv.slice(2), {
    env: process.env, fetchImpl: fetch, readFile: async (p) => new Uint8Array(await readFile(p)), log: (l) => console.log(l),
  });
  process.exit(code);
}
