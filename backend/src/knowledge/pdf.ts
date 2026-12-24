/**
 * PDF validation and per-page text extraction for the admin ingestion tool.
 * Runs in Node on an administrator's machine, never inside the Worker.
 */
export const MAX_PDF_BYTES = 100 * 1024 * 1024; // matches the `documents` storage bucket limit
export const MAX_PDF_PAGES = 2000;

export class IngestError extends Error {
  readonly code: string;
  constructor(code: string, message: string) { super(message); this.name = "IngestError"; this.code = code; }
}

/** Cheap checks before any parsing: size, magic bytes, encryption marker. */
export function validatePdfBytes(bytes: Uint8Array): void {
  if (bytes.byteLength === 0) throw new IngestError("empty", "The file is empty.");
  if (bytes.byteLength > MAX_PDF_BYTES) throw new IngestError("too_large", `The file is larger than ${MAX_PDF_BYTES / 1024 / 1024} MB.`);
  const head = new TextDecoder("latin1").decode(bytes.subarray(0, 1024));
  if (!head.includes("%PDF-")) throw new IngestError("not_pdf", "The file is not a PDF.");
  // Encrypted PDFs carry an /Encrypt entry in the trailer; look near the end where trailers live.
  const tailBytes = bytes.subarray(Math.max(0, bytes.byteLength - 64 * 1024));
  if (/\/Encrypt\s/.test(new TextDecoder("latin1").decode(tailBytes))) {
    throw new IngestError("encrypted", "The PDF is encrypted or password-protected. Ask the source for an unlocked copy.");
  }
}

export async function sha256Hex(bytes: Uint8Array): Promise<string> {
  const digest = await crypto.subtle.digest("SHA-256", new Uint8Array(bytes));
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export interface ExtractedPdf {
  pages: string[];
  pageCount: number;
  title: string | null;
  /** 1-based pages with little or no text: probably scanned images that need OCR. */
  lowTextPages: number[];
}

export async function extractPdf(bytes: Uint8Array): Promise<ExtractedPdf> {
  validatePdfBytes(bytes);
  const { getDocumentProxy, extractText, getMeta } = await import("unpdf");
  let doc;
  try {
    doc = await getDocumentProxy(new Uint8Array(bytes)); // pdf.js detaches the buffer it gets
  } catch (e) {
    const name = e instanceof Error ? e.name : "";
    if (name === "PasswordException") throw new IngestError("encrypted", "The PDF is password-protected.");
    throw new IngestError("unreadable", "The PDF could not be read.");
  }
  if (doc.numPages > MAX_PDF_PAGES) throw new IngestError("too_many_pages", `The PDF has more than ${MAX_PDF_PAGES} pages.`);
  const { text } = await extractText(doc, { mergePages: false });
  const meta = await getMeta(doc).catch(() => ({ info: {} as Record<string, unknown> }));
  const rawTitle = (meta.info as Record<string, unknown>)["Title"];
  const pages = text.map((t) => t ?? "");
  return {
    pages,
    pageCount: doc.numPages,
    title: typeof rawTitle === "string" && rawTitle.trim() ? rawTitle.trim() : null,
    lowTextPages: pages.flatMap((p, i) => (p.replace(/\s/g, "").length < 40 ? [i + 1] : [])),
  };
}
