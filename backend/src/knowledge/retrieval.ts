import type { AIMode, Citation } from "../contracts/api.ts";
import type { RetrievedExcerpt } from "../prompt/systemPrompt.ts";
import { findModelNumbers } from "./models.ts";

/** One row of `retrieve_document_chunks` (see migration 20261224000001). */
export interface RetrievedChunk {
  chunk_id: string;
  document_id: string;
  document_version_id: string;
  manufacturer: string | null;
  document_title: string;
  document_revision: string | null;
  page_start: number;
  page_end: number;
  section_title: string | null;
  content: string;
  source_url: string | null;
  may_quote: boolean;
  score: number;
}

export const MAX_EXCERPTS = 8;
/** Excerpt budget sent to the model (≈ 3K tokens), so retrieval can't blow up cost. */
export const MAX_EXCERPT_CHARS = 12_000;
export const MAX_CHARS_PER_EXCERPT = 2_400;

const DOC_TERMS = /\b(manual|spec(ification)?s?|wiring|diagram|install(ation)?|clearance|fault|error|code|flash(es|ing)?|blink(s|ing)?|led|alarm|lockout|sequence of operation|part number|replacement part|charge|charging|refrigerant amount|model|serial|rev(ision)?|bulletin|torque|setting|dip ?switch|jumper)\b/i;

/**
 * Retrieval runs only when it can help: Research and Diagnostic modes, an explicit
 * research request, a model number in the question, or documentation-style terms.
 * Plain "how does a heat pump work" questions skip it and cost nothing extra.
 */
export function shouldRetrieve(p: { mode: AIMode; research: boolean; text: string }): boolean {
  if (p.research || p.mode === "research" || p.mode === "diagnostic") return true;
  if (findModelNumbers(p.text, 1).length > 0) return true;
  return DOC_TERMS.test(p.text);
}

const STOP = new Set(("a an and are as at be but by can do does for from has have how i if in into is it its me my no not of on or our so " +
  "that the their them then there these they this to was we were what when where which who why will with would you your " +
  "unit system please help need know tell about get got just like does doing").split(" "));

/**
 * Full-text query for `websearch_to_tsquery`: meaningful words joined with OR, so a
 * chunk matching most of them ranks first instead of requiring every word.
 */
export function buildSearchQuery(text: string, maxTerms = 16): string {
  const words = text.toLowerCase().match(/[a-z0-9][a-z0-9-]*[a-z0-9]|[a-z0-9]/g) ?? [];
  const terms: string[] = [];
  for (const w of words) {
    if (w.length < 2 || STOP.has(w) || terms.includes(w)) continue;
    terms.push(w);
    if (terms.length >= maxTerms) break;
  }
  return terms.join(" or ");
}

/** Numbered excerpts for the system prompt, within the character budget. */
export function toExcerpts(chunks: RetrievedChunk[]): { excerpts: RetrievedExcerpt[]; used: RetrievedChunk[] } {
  const excerpts: RetrievedExcerpt[] = [];
  const used: RetrievedChunk[] = [];
  let budget = MAX_EXCERPT_CHARS;
  for (const c of chunks.slice(0, MAX_EXCERPTS)) {
    const text = c.content.length > MAX_CHARS_PER_EXCERPT ? `${c.content.slice(0, MAX_CHARS_PER_EXCERPT)}…` : c.content;
    if (text.length > budget && excerpts.length > 0) break;
    budget -= text.length;
    used.push(c);
    excerpts.push({
      ordinal: excerpts.length + 1, manufacturer: c.manufacturer, documentTitle: c.document_title,
      revision: c.document_revision, page: c.page_start, section: c.section_title, text, mayQuote: c.may_quote,
    });
  }
  return { excerpts, used };
}

/**
 * Ordinals the answer actually cites, in order of first use. Accepts [1], [1, 2],
 * [1][2] and [1-3]; anything outside 1..max is ignored (and counted as invalid),
 * so a citation can only ever point at an excerpt that was really retrieved.
 */
export function citedOrdinals(text: string, max: number): { valid: number[]; invalid: number } {
  const valid: number[] = [];
  let invalid = 0;
  const withoutCode = text.replace(/```[\s\S]*?```/g, "").replace(/`[^`]*`/g, "");
  for (const m of withoutCode.matchAll(/\[(\d{1,2}(?:\s*[-–,]\s*\d{1,2})*)\]/g)) {
    const nums: number[] = [];
    for (const part of m[1]!.split(",")) {
      const range = part.split(/[-–]/).map((x) => Number(x.trim()));
      if (range.length === 2 && range[0]! <= range[1]! && range[1]! - range[0]! < 10) {
        for (let n = range[0]!; n <= range[1]!; n++) nums.push(n);
      } else nums.push(...range);
    }
    for (const n of nums) {
      if (!Number.isInteger(n) || n < 1 || n > max) { invalid++; continue; }
      if (!valid.includes(n)) valid.push(n);
    }
  }
  return { valid, invalid };
}

export function citationFor(ordinal: number, c: RetrievedChunk): Citation {
  return {
    ordinal, manufacturer: c.manufacturer, document_title: c.document_title, document_revision: c.document_revision,
    page_number: c.page_start, section_title: c.section_title, source_url: c.source_url, document_chunk_id: c.chunk_id,
  };
}

/** Citations for the ordinals the answer used, mapped back to the chunks that were passed to the model. */
export function citationsFor(text: string, used: RetrievedChunk[]): { citations: Citation[]; invalid: number } {
  const { valid, invalid } = citedOrdinals(text, used.length);
  return { citations: valid.sort((a, b) => a - b).map((n) => citationFor(n, used[n - 1]!)), invalid };
}

/**
 * Removes citation markers that don't map to a passed excerpt (keeps valid numbers in a
 * mixed list). Used on the saved reply; code spans are left untouched.
 */
export function stripInvalidCitations(text: string, max: number): string {
  return text.split(/(```[\s\S]*?```|`[^`]*`)/g).map((part, i) => {
    if (i % 2 === 1) return part;
    return part.replace(/ ?\[(\d{1,2}(?:\s*[-–,]\s*\d{1,2})*)\]/g, (whole, inner: string) => {
      const keep = inner.split(",").map((x) => x.trim()).filter((x) => {
        const r = x.split(/[-–]/).map((n) => Number(n.trim()));
        return r.every((n) => Number.isInteger(n) && n >= 1 && n <= max);
      });
      if (keep.length === inner.split(",").length) return whole;
      return keep.length ? `${whole.startsWith(" ") ? " " : ""}[${keep.join(", ")}]` : "";
    });
  }).join("");
}

export const UNCITED_RESEARCH_NOTICE =
  "\n\n> Note: this answer is not backed by a cited manufacturer document. Verify model-specific details against the equipment's documentation.";
