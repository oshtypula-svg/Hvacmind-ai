import { findModelNumbers } from "./models.ts";

export interface TextChunk {
  index: number;
  pageStart: number;   // 1-based, as printed in the PDF page order
  pageEnd: number;
  sectionTitle: string | null;
  content: string;
  modelNumbers: string[];
  tokenEstimate: number;
}

export interface ChunkOptions {
  targetChars: number;  // ≈ 600 tokens
  maxChars: number;     // hard ceiling ≈ 900 tokens
  minChars: number;     // a section smaller than this merges into the next one
  overlapChars: number; // carried from the previous chunk of the same section
}

export const DEFAULT_CHUNK_OPTIONS: ChunkOptions = { targetChars: 2400, maxChars: 3600, minChars: 300, overlapChars: 200 };

/** Rough token estimate for English technical text (≈ 4 characters per token). */
export function estimateTokens(text: string): number {
  return Math.ceil(text.length / 4);
}

/**
 * Section headings as they usually appear in manuals: numbered ("3.2 Gas Valve"),
 * or short upper-case lines ("TROUBLESHOOTING"). Kept conservative: a missed heading
 * only makes chunks less tidy, a false one splits a paragraph.
 */
export function isHeading(line: string): boolean {
  const l = line.trim();
  if (l.length < 3 || l.length > 80) return false;
  if (/[.,;:]$/.test(l)) return false;
  if (/^(\d+(\.\d+){0,3}|[A-Z]\.|[IVX]+\.)\s+[A-Z][A-Za-z]/.test(l) && l.split(/\s+/).length <= 10) return true;
  const letters = l.replace(/[^A-Za-z]/g, "");
  if (letters.length < 4) return false;
  const upper = letters.replace(/[^A-Z]/g, "").length;
  return upper / letters.length > 0.9 && l.split(/\s+/).length <= 8 && !/\d{3,}/.test(l);
}

interface Para { page: number; section: string | null; text: string; heading: boolean }

/**
 * Splits per-page text into section-aware chunks. Page numbers are preserved so
 * every citation can point at a page. Chunks never span documents.
 */
export function chunkPages(pages: string[], opts: ChunkOptions = DEFAULT_CHUNK_OPTIONS): TextChunk[] {
  const paras: Para[] = [];
  let section: string | null = null;
  pages.forEach((pageText, i) => {
    const page = i + 1;
    let buf: string[] = [];
    const flush = () => {
      const text = buf.join(" ").replace(/\s+/g, " ").trim();
      if (text) paras.push({ page, section, text, heading: false });
      buf = [];
    };
    for (const raw of pageText.replace(/\r/g, "").split("\n")) {
      const line = raw.trim();
      if (!line) { flush(); continue; }
      if (isHeading(line)) {
        flush();
        section = line.replace(/\s+/g, " ");
        paras.push({ page, section, text: section, heading: true });
        continue;
      }
      buf.push(line);
      if (/[.!?:]$/.test(line) && buf.join(" ").length > opts.targetChars / 3) flush();
    }
    flush();
  });

  const chunks: TextChunk[] = [];
  interface Acc { pageStart: number; pageEnd: number; section: string | null; parts: string[]; len: number }
  const st: { cur: Acc | null } = { cur: null };
  const emit = () => {
    const cur = st.cur;
    st.cur = null;
    if (!cur) return;
    const content = cur.parts.join("\n").trim();
    if (!content) return;
    chunks.push({
      index: chunks.length, pageStart: cur.pageStart, pageEnd: cur.pageEnd, sectionTitle: cur.section,
      content, modelNumbers: findModelNumbers(content), tokenEstimate: estimateTokens(content),
    });
  };
  const append = (p: Para, text: string) => {
    const cur = st.cur ?? (st.cur = { pageStart: p.page, pageEnd: p.page, section: p.section, parts: [], len: 0 });
    cur.parts.push(text);
    cur.len += text.length + 1;
    cur.pageEnd = Math.max(cur.pageEnd, p.page);
  };

  for (const p of paras) {
    if (p.heading) {
      // New section → new chunk, unless what we have is too small to stand alone.
      if (st.cur && st.cur.len >= opts.minChars) emit();
      if (st.cur) st.cur.section = p.section;
      append(p, p.text);
      continue;
    }
    for (const piece of splitLong(p.text, opts.maxChars)) {
      const cur = st.cur;
      if (cur && cur.len + piece.length > opts.targetChars && cur.len >= opts.minChars) {
        const carry = cur.section === p.section ? tail(cur.parts.join(" "), opts.overlapChars) : undefined;
        emit();
        if (carry) append(p, carry);
      }
      append(p, piece);
    }
  }
  emit();
  return chunks;
}

/** Splits an over-long paragraph at sentence boundaries, falling back to a hard cut. */
function splitLong(text: string, max: number): string[] {
  if (text.length <= max) return [text];
  const out: string[] = [];
  let rest = text;
  while (rest.length > max) {
    const window = rest.slice(0, max);
    const cut = Math.max(window.lastIndexOf(". "), window.lastIndexOf("; "));
    const at = cut > max / 2 ? cut + 1 : max;
    out.push(rest.slice(0, at).trim());
    rest = rest.slice(at).trim();
  }
  if (rest) out.push(rest);
  return out;
}

/** Last ~n characters, starting at a sentence or word boundary. */
function tail(text: string, n: number): string | undefined {
  if (n <= 0 || text.length <= n) return undefined;
  const s = text.slice(-n);
  const sentence = s.search(/[.!?]\s+[A-Z]/);
  const t = sentence >= 0 ? s.slice(sentence + 1) : s.slice(s.indexOf(" ") + 1);
  return t.trim() ? `… ${t.trim()}` : undefined;
}
