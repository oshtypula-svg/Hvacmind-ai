// Phase 3 knowledge pipeline tests. All documents here are synthetic TEST data.
import { test } from "node:test";
import assert from "node:assert/strict";
import { findModelNumbers, normalizeModelNumber } from "../src/knowledge/models.ts";
import { chunkPages, isHeading } from "../src/knowledge/chunker.ts";
import { extractPdf, IngestError, sha256Hex, validatePdfBytes } from "../src/knowledge/pdf.ts";
import { guessDocumentType, guessManufacturer } from "../src/knowledge/classify.ts";
import {
  buildSearchQuery, citationsFor, citedOrdinals, MAX_EXCERPT_CHARS, shouldRetrieve, stripInvalidCitations, toExcerpts,
  type RetrievedChunk,
} from "../src/knowledge/retrieval.ts";
import { makePdf } from "./support/makePdf.ts";

test("model numbers: normalization matches SQL, units and refrigerants are not models", () => {
  assert.equal(normalizeModelNumber(" tst-hp 024/a "), "TSTHP024A");
  assert.equal(normalizeModelNumber("--"), null);
  const found = findModelNumbers("Unit TST-HP024A and TSTX080UH 208-230V 60Hz R-410A 24VAC 1/2 HP 3600 RPM rev 2024 sequence");
  assert.deepEqual(found, ["TSTHP024A", "TSTX080UH"]);
  assert.deepEqual(findModelNumbers("Remove 4 screws from the panel."), []);
});

test("headings: numbered and upper-case lines, not sentences", () => {
  assert.ok(isHeading("3.2 Gas Valve Check"));
  assert.ok(isHeading("TROUBLESHOOTING"));
  assert.ok(!isHeading("Turn off power before servicing."));
  assert.ok(!isHeading("NOTE: DISCONNECT POWER BEFORE SERVICING THE UNIT AND ALL ACCESSORIES."));
});

test("chunker keeps sections and page ranges, respects size limits, adds overlap", () => {
  const long = Array.from({ length: 60 }, (_, i) => `TEST sentence ${i} about the synthetic inducer motor check.`).join("\n");
  const pages = [
    "1 GENERAL\nThis TEST manual is synthetic.\nIt covers unit TST-HP024A.",
    `2 TROUBLESHOOTING\n${long}`,
    "3 WIRING\nTEST wiring text for the low voltage terminal strip.",
  ];
  const chunks = chunkPages(pages, { targetChars: 1200, maxChars: 1800, minChars: 40, overlapChars: 120 });
  assert.equal(chunks[0]!.sectionTitle, "1 GENERAL");
  assert.equal(chunks[0]!.pageStart, 1);
  assert.deepEqual(chunks[0]!.modelNumbers, ["TSTHP024A"]);
  const trouble = chunks.filter((c) => c.sectionTitle === "2 TROUBLESHOOTING");
  assert.ok(trouble.length >= 2, "long section split");
  assert.ok(trouble.every((c) => c.content.length <= 1800 + 200));
  assert.ok(trouble[1]!.content.startsWith("…"), "overlap carried into the next chunk");
  const last = chunks.at(-1)!;
  assert.equal(last.sectionTitle, "3 WIRING");
  assert.equal(last.pageStart, 3);
  assert.deepEqual(chunks.map((c) => c.index), chunks.map((_, i) => i));
});

test("tiny sections merge forward instead of making one-line chunks", () => {
  const chunks = chunkPages(["A TITLE PAGE\nTEST\n1 SAFETY\nTEST safety text that is long enough to stand on its own as a chunk of content here."],
    { targetChars: 2400, maxChars: 3600, minChars: 60, overlapChars: 0 });
  assert.equal(chunks.length, 1);
  assert.equal(chunks[0]!.sectionTitle, "1 SAFETY");
});

test("pdf: extracts text per page with page numbers and title; flags pages with no text", async () => {
  const bytes = makePdf([["1 GENERAL", "TEST unit TST-HP024A is synthetic."], [], ["2 DEFROST", "TEST defrost text."]], { title: "TEST Manual" });
  const pdf = await extractPdf(bytes);
  assert.equal(pdf.pageCount, 3);
  assert.equal(pdf.title, "TEST Manual");
  assert.match(pdf.pages[0]!, /TST-HP024A/);
  assert.match(pdf.pages[2]!, /2 DEFROST/);
  assert.deepEqual(pdf.lowTextPages, [1, 2, 3].filter((p) => pdf.pages[p - 1]!.replace(/\s/g, "").length < 40));
  assert.ok(pdf.lowTextPages.includes(2));
  assert.equal((await sha256Hex(bytes)).length, 64);
  assert.equal(await sha256Hex(bytes), await sha256Hex(bytes));
});

test("pdf: rejects non-PDF, empty and encrypted files", () => {
  assert.throws(() => validatePdfBytes(new Uint8Array()), (e: unknown) => e instanceof IngestError && e.code === "empty");
  assert.throws(() => validatePdfBytes(new TextEncoder().encode("hello")), (e: unknown) => e instanceof IngestError && e.code === "not_pdf");
  const enc = new TextEncoder().encode("%PDF-1.4\n1 0 obj<<>>endobj\ntrailer\n<< /Root 1 0 R /Encrypt 5 0 R >>\n%%EOF");
  assert.throws(() => validatePdfBytes(enc), (e: unknown) => e instanceof IngestError && e.code === "encrypted");
});

test("classification suggestions", () => {
  assert.equal(guessDocumentType("TEST Heat Pump Installation Instructions", ""), "installation_manual");
  assert.equal(guessDocumentType("TEST Booklet", "Fault codes and LED flash meanings"), "fault_codes");
  assert.equal(guessDocumentType("TEST Booklet", "nothing useful"), "other");
  const ms = [{ id: "1", name: "TEST Alpha", aliases: [] }, { id: "2", name: "TEST Beta", aliases: ["TB Brand"] }];
  assert.equal(guessManufacturer("Made by TB Brand. TB Brand units. TEST Alpha once.", ms)?.id, "2");
  assert.equal(guessManufacturer("no names here", ms), null);
});

test("retrieval gate: research/diagnostic, model numbers and documentation terms only", () => {
  assert.ok(shouldRetrieve({ mode: "research", research: false, text: "anything" }));
  assert.ok(shouldRetrieve({ mode: "ask", research: true, text: "anything" }));
  assert.ok(shouldRetrieve({ mode: "ask", research: false, text: "What is TST-HP024A?" }));
  assert.ok(shouldRetrieve({ mode: "ask", research: false, text: "what does 3 flashes mean" }));
  assert.ok(!shouldRetrieve({ mode: "ask", research: false, text: "How does a heat pump move heat?" }));
  assert.ok(!shouldRetrieve({ mode: "learning", research: false, text: "Explain superheat simply" }));
});

test("search query drops stop words and ORs the rest", () => {
  assert.equal(buildSearchQuery("What does the defrost board jumper do?"), "defrost or board or jumper");
  assert.equal(buildSearchQuery("the and of"), "");
});

const chunk = (i: number, len = 100): RetrievedChunk => ({
  chunk_id: `c${i}`, document_id: "d", document_version_id: "v", manufacturer: "TEST", document_title: "TEST Doc",
  document_revision: null, page_start: i, page_end: i, section_title: null, content: "x".repeat(len), source_url: null, may_quote: i % 2 === 0, score: 1,
});

test("excerpts are numbered from 1 and kept within the budget", () => {
  const { excerpts, used } = toExcerpts([chunk(1, 5000), chunk(2, 5000), chunk(3, 5000), chunk(4, 5000), chunk(5, 5000), chunk(6, 5000)]);
  assert.deepEqual(excerpts.map((e) => e.ordinal), [1, 2, 3, 4]); // 4 × 2,401 chars fit in 12,000; a 5th would not
  assert.ok(excerpts.reduce((s, e) => s + e.text.length, 0) <= MAX_EXCERPT_CHARS + 10);
  assert.equal(used.length, excerpts.length);
  assert.equal(excerpts[1]!.mayQuote, true);
  assert.equal(excerpts[0]!.mayQuote, false);
});

test("citations: only ordinals that map to a passed excerpt; forms [1], [1, 2], [2-3]; code ignored", () => {
  assert.deepEqual(citedOrdinals("A [2]. B [1, 3]. C [2-3]. D [9]. `[4]`", 3), { valid: [2, 1, 3], invalid: 1 });
  const { citations, invalid } = citationsFor("Check it [2] then [1]. Made up [5].", [chunk(1), chunk(2)]);
  assert.deepEqual(citations.map((c) => [c.ordinal, c.document_chunk_id, c.page_number]), [[1, "c1", 1], [2, "c2", 2]]);
  assert.equal(invalid, 1);
});

test("fabrication eval: with nothing retrieved, no citation can be produced and markers are stripped", () => {
  const answer = "Per the manual [1], the code means X [2, 3].";
  assert.deepEqual(citationsFor(answer, []).citations, []);
  assert.equal(stripInvalidCitations(answer, 0), "Per the manual, the code means X.");
  assert.equal(stripInvalidCitations("Valid [1] and mixed [1, 4].", 2), "Valid [1] and mixed [1].");
  assert.equal(stripInvalidCitations("```\narr[5]\n```", 0), "```\narr[5]\n```");
});
