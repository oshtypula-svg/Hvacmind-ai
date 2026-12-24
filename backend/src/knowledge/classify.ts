/** Suggestions shown to the administrator at ingestion time. The admin confirms or overrides them. */
export const DOCUMENT_TYPES = [
  "installation_manual", "service_manual", "troubleshooting_guide", "specifications", "fault_codes",
  "wiring_diagram", "product_bulletin", "parts", "sequence_of_operation", "other",
] as const;
export type DocumentType = (typeof DOCUMENT_TYPES)[number];

const RULES: [DocumentType, RegExp][] = [
  ["fault_codes", /\b(fault|error|diagnostic|alarm)\s+codes?\b/i],
  ["troubleshooting_guide", /\btroubleshoot(ing)?\b/i],
  ["wiring_diagram", /\bwiring\s+diagrams?\b/i],
  ["sequence_of_operation", /\bsequence\s+of\s+operations?\b/i],
  ["installation_manual", /\binstall(ation)?\s+(manual|instructions|guide)\b/i],
  ["service_manual", /\bservice\s+(manual|guide|facts)\b/i],
  ["parts", /\b(parts?\s+(list|manual|catalog)|replacement\s+parts)\b/i],
  ["product_bulletin", /\b(product|service|technical)\s+bulletin\b/i],
  ["specifications", /\b(product\s+)?specifications?\b|\bproduct\s+data\b/i],
];

export function guessDocumentType(title: string, firstPagesText: string): DocumentType {
  for (const [type, re] of RULES) if (re.test(title)) return type;
  for (const [type, re] of RULES) if (re.test(firstPagesText.slice(0, 4000))) return type;
  return "other";
}

export interface ManufacturerRef { id: string; name: string; aliases: string[] }

/** Picks the manufacturer whose name or alias appears most often in the text (word-bounded). */
export function guessManufacturer(text: string, manufacturers: ManufacturerRef[]): ManufacturerRef | null {
  let best: { m: ManufacturerRef; n: number } | null = null;
  for (const m of manufacturers) {
    let n = 0;
    for (const name of [m.name, ...m.aliases]) {
      const re = new RegExp(`\\b${name.replace(/[.*+?^${}()|[\]\\]/g, "\\$&")}\\b`, "gi");
      n += (text.match(re) ?? []).length;
    }
    if (n > 0 && (!best || n > best.n)) best = { m, n };
  }
  return best?.m ?? null;
}
