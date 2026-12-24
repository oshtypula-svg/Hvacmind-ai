/**
 * Model-number candidates. Matches the SQL `normalize_model_number` exactly, so a
 * value found here can be compared with `document_chunks.model_numbers` and
 * `equipment_models.normalized_model_number`.
 *
 * These are CANDIDATES for retrieval boosting. They never become verified equipment
 * data without an administrator confirming them against the source page.
 */
export function normalizeModelNumber(raw: string | null | undefined): string | null {
  const n = (raw ?? "").toUpperCase().replace(/[^A-Z0-9]/g, "");
  return n.length > 0 ? n : null;
}

const UNIT_SUFFIX = /^\d+(?:\.\d+)?(?:V|VA|VAC|VDC|HZ|PSI|PSIG|PSIA|CFM|BTU|BTUH|MBH|MM|CM|IN|FT|LB|LBS|KW|KWH|W|A|MA|MV|UA|RPM|MFD|UF|SEC|MS|MIN|HR|F|C|K|PA|KPA|TON|TONS|OZ|DB)$/;
const REFRIGERANT = /^R\d{2,4}[A-Z]?$/;
const RANGE = /^\d+(?:V|HZ)?\d*(?:V|HZ)$/; // e.g. 208230V, 5060HZ
const TOKEN = /\b[A-Za-z0-9][A-Za-z0-9-/]{3,28}[A-Za-z0-9]\b/g;

/** Returns unique normalized model-number candidates found in free text, in order of appearance. */
export function findModelNumbers(text: string, limit = 20): string[] {
  const out: string[] = [];
  const seen = new Set<string>();
  for (const m of text.matchAll(TOKEN)) {
    const raw = m[0];
    const n = normalizeModelNumber(raw);
    if (!n || n.length < 6 || n.length > 24) continue;
    const letters = (n.match(/[A-Z]/g) ?? []).length;
    const digits = (n.match(/[0-9]/g) ?? []).length;
    if (letters < 1 || digits < 2) continue;
    // Words in lower case (e.g. "covid19x") are rarely model numbers; real ones are printed upper case.
    if (/[a-z]/.test(raw) && raw !== raw.toUpperCase() && !/\d/.test(raw.slice(0, 2))) continue;
    if (UNIT_SUFFIX.test(n) || REFRIGERANT.test(n) || RANGE.test(n)) continue;
    if (/^\d+$/.test(n.replace(/[A-Z]$/, ""))) continue; // part-of-number like "123456A"
    if (seen.has(n)) continue;
    seen.add(n);
    out.push(n);
    if (out.length >= limit) break;
  }
  return out;
}
