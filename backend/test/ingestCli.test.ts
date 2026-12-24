// Admin ingestion tool tests. Synthetic TEST documents and a recording fetch stub; no network.
import { test } from "node:test";
import assert from "node:assert/strict";
import { runCli, type CliDeps } from "../src/admin/ingest.ts";
import { makePdf } from "./support/makePdf.ts";

const URL_ = "https://testref.supabase.co";
const KEY = "sb_secret_TEST";
const DOC = "d0000000-0000-4000-8000-0000000000d1";

function headersObject(h: Headers): Record<string, string> {
  const o: Record<string, string> = {};
  h.forEach((v, k) => { o[k] = v; });
  return o;
}

function harness(responses: Record<string, (body: unknown) => Response> = {}) {
  const calls: { method: string; path: string; headers: Record<string, string>; body: unknown }[] = [];
  const out: string[] = [];
  const pdf = makePdf([["1 GENERAL", "TEST synthetic unit TST-HP024A.", "TEST text about the outdoor unit clearances."], ["2 DEFROST", "TEST defrost board text."]], { title: "TEST Manual" });
  const deps: CliDeps = {
    env: { SUPABASE_URL: URL_, SUPABASE_SECRET_KEY: KEY },
    readFile: async () => pdf,
    log: (l) => out.push(l),
    fetchImpl: (async (input: RequestInfo | URL, init: RequestInit = {}) => {
      const u = new URL(String(input));
      const method = init.method ?? "GET";
      let body: unknown = init.body;
      if (typeof init.body === "string") body = JSON.parse(init.body);
      calls.push({ method, path: u.pathname + u.search, headers: headersObject(new Headers(init.headers)), body });
      const key = `${method} ${u.pathname}`;
      if (responses[key]) return responses[key]!(body);
      return Response.json([], { status: 200 });
    }) as typeof fetch,
  };
  return { deps, calls, out };
}

test("inspect works offline and shows what would be stored", async () => {
  const h = harness();
  h.deps.env = {};
  assert.equal(await runCli(["inspect", "manual.pdf"], h.deps), 0);
  assert.equal(h.calls.length, 0);
  const text = h.out.join("\n");
  assert.match(text, /Pages:\s+2/);
  assert.match(text, /TSTHP024A/);
  assert.match(text, /SHA-256:\s+[0-9a-f]{64}/);
});

test("add uploads to the private bucket, then indexes in one transaction; key only in the apikey header", async () => {
  const h = harness({
    "POST /rest/v1/rpc/ingest_document_version": () => Response.json([{ document_id: DOC, document_version_id: "v1", chunk_count: 2, superseded_version_id: null }]),
  });
  assert.equal(await runCli(["add", "manual.pdf", "--title", "TEST Manual", "--type", "service_manual", "--models", "tst-hp024a"], h.deps), 0);
  const [upload, rpc] = h.calls;
  assert.match(upload!.path, /^\/storage\/v1\/object\/documents\/[0-9a-f]{2}\/[0-9a-f]{64}\.pdf$/);
  assert.equal(upload!.headers.apikey, KEY);
  assert.equal(upload!.headers.authorization, undefined);
  assert.equal(rpc!.path, "/rest/v1/rpc/ingest_document_version");
  const p = (rpc!.body as { p: { document: { title: string; applicable_models: string[] }; chunks: { page_start: number }[]; version: { page_count: number } } }).p;
  assert.equal(p.document.title, "TEST Manual");
  assert.deepEqual(p.document.applicable_models, ["tst-hp024a"]);
  assert.equal(p.version.page_count, 2);
  assert.ok(p.chunks.length >= 1 && p.chunks.every((c) => c.page_start >= 1));
  assert.match(h.out.join("\n"), /Not yet retrievable/);
  assert.ok(!h.out.join("\n").includes(KEY), "secret never printed");
});

test("add removes the uploaded file when indexing fails (e.g. duplicate)", async () => {
  const h = harness({ "POST /rest/v1/rpc/ingest_document_version": () => Response.json({ code: "23505" }, { status: 409 }) });
  assert.equal(await runCli(["add", "manual.pdf", "--title", "TEST Manual", "--type", "service_manual"], h.deps), 1);
  assert.equal(h.calls.at(-1)!.method, "DELETE");
  assert.match(h.out.join("\n"), /already in the library/);
});

test("grant requires a real basis and makes the document retrievable", async () => {
  const h = harness({ "GET /rest/v1/technical_documents": () => Response.json([{ id: DOC, title: "TEST Manual" }]) });
  assert.equal(await runCli(["grant", DOC, "--permission", "internal_retrieval", "--basis", "ok"], h.deps), 2);
  assert.equal(h.calls.length, 0);
  assert.equal(await runCli(["grant", DOC, "--permission", "internal_retrieval", "--basis", "TEST written permission ref TEST-001"], h.deps), 0);
  const insert = h.calls.find((c) => c.path.startsWith("/rest/v1/document_permissions"))!;
  assert.equal((insert.body as { granted: boolean }).granted, true);
  assert.equal(insert.headers.prefer, "return=representation,resolution=merge-duplicates");
  const patch = h.calls.find((c) => c.method === "PATCH")!;
  assert.deepEqual((patch.body as { license_status: string }).license_status, "permitted");
});

test("remove deletes chunks via the database, then the stored files", async () => {
  const h = harness({ "POST /rest/v1/rpc/remove_document": () => Response.json([{ storage_path: "ab/x.pdf" }, { storage_path: "cd/y.pdf" }]) });
  assert.equal(await runCli(["remove", DOC], h.deps), 2, "reason required");
  assert.equal(await runCli(["remove", DOC, "--reason", "TEST permission withdrawn"], h.deps), 0);
  const del = h.calls.at(-1)!;
  assert.equal(del.method, "DELETE");
  assert.deepEqual(del.body, { prefixes: ["ab/x.pdf", "cd/y.pdf"] });
});

test("refuses to run without credentials in the environment, and rejects unknown commands", async () => {
  const h = harness();
  h.deps.env = {};
  assert.equal(await runCli(["list"], h.deps), 2);
  assert.match(h.out.join("\n"), /SUPABASE_SECRET_KEY in the environment/);
  assert.equal(await runCli(["frobnicate"], h.deps), 2);
});
