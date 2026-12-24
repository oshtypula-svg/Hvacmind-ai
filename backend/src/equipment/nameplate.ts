import type { NameplateField, NameplateFieldKey, NameplateScanResult, NameplateScanReview } from "../contracts/api.ts";
import { normalizeModelNumber } from "../knowledge/models.ts";

export const NAMEPLATE_KEYS: readonly NameplateFieldKey[] = [
  "manufacturer", "model_number", "serial_number", "voltage", "phase", "frequency_hz", "refrigerant_type",
  "refrigerant_charge", "heating_capacity", "cooling_capacity", "rla", "lra", "fla", "mca", "mocp", "manufacture_date",
];

/** Below this, the app highlights the field and asks the technician to check it against the plate. */
export const LOW_CONFIDENCE = 0.6;
const MAX_VALUE = 120;

export interface ManufacturerRow { id: string; name: string; aliases: string[] }
export interface ModelRow { id: string; manufacturer_id: string; normalized_model_number: string }

/** Validates and trims nameplate fields from the app (scan or manual). Unknown keys are dropped. */
export function sanitizeNameplate(input: unknown): Partial<Record<NameplateFieldKey, NameplateField>> {
  const out: Partial<Record<NameplateFieldKey, NameplateField>> = {};
  if (!input || typeof input !== "object") return out;
  for (const key of NAMEPLATE_KEYS) {
    const f = (input as Record<string, unknown>)[key];
    if (!f || typeof f !== "object") continue;
    const r = f as Record<string, unknown>;
    const value = typeof r.value === "string" ? r.value.replace(/\s+/g, " ").trim().slice(0, MAX_VALUE) : "";
    if (!value) continue;
    const conf = typeof r.confidence === "number" && Number.isFinite(r.confidence) ? Math.min(1, Math.max(0, r.confidence)) : 1;
    const field: NameplateField = { value, confidence: conf, source: r.source === "scan" ? "scan" : "manual" };
    if (typeof r.unit === "string" && r.unit.trim()) field.unit = r.unit.trim().slice(0, 16);
    out[key] = field;
  }
  return out;
}

/**
 * Server-side review of an on-device scan: normalizes values, matches the manufacturer
 * and model against the catalogue, and lists what the technician must check. It never
 * fills in values the plate didn't show, and never decodes serial numbers.
 */
export function reviewNameplate(scan: NameplateScanResult, manufacturers: ManufacturerRow[], models: ModelRow[]): NameplateScanReview {
  const fields = sanitizeNameplate(scan.fields);
  const warnings: string[] = [];

  if (fields.model_number) fields.model_number.value = fields.model_number.value.toUpperCase();
  if (fields.serial_number) fields.serial_number.value = fields.serial_number.value.toUpperCase();

  let matchedManufacturer: ManufacturerRow | null = null;
  const name = fields.manufacturer?.value.toLowerCase();
  if (name) {
    matchedManufacturer = manufacturers.find((m) => [m.name, ...m.aliases].some((n) => n.toLowerCase() === name)) ?? null;
    if (matchedManufacturer && fields.manufacturer) fields.manufacturer.value = matchedManufacturer.name;
  }

  let matchedModel: ModelRow | null = null;
  const norm = normalizeModelNumber(fields.model_number?.value);
  if (norm) {
    const candidates = models.filter((m) => m.normalized_model_number === norm && (!matchedManufacturer || m.manufacturer_id === matchedManufacturer.id));
    matchedModel = candidates.length === 1 ? candidates[0]! : null;
  }

  if (!fields.model_number) warnings.push("No model number was read. Enter it from the nameplate.");
  else if (!matchedModel) warnings.push("This model number is not in the HVACMind catalogue yet, so specifications can't be looked up automatically.");
  if (fields.serial_number) warnings.push("Serial number date decoding is not available yet. Check the manufacture date on the plate or with the manufacturer.");
  const low = NAMEPLATE_KEYS.filter((k) => fields[k] && fields[k]!.source === "scan" && fields[k]!.confidence < LOW_CONFIDENCE);
  if (low.length) warnings.push(`Check these against the plate, the scan was unsure: ${low.map(label).join(", ")}.`);

  return { fields, matched_manufacturer_id: matchedManufacturer?.id ?? null, matched_equipment_model_id: matchedModel?.id ?? null, warnings };
}

export function label(k: NameplateFieldKey): string {
  const map: Record<NameplateFieldKey, string> = {
    manufacturer: "manufacturer", model_number: "model number", serial_number: "serial number", voltage: "voltage",
    phase: "phase", frequency_hz: "frequency", refrigerant_type: "refrigerant type", refrigerant_charge: "refrigerant charge",
    heating_capacity: "heating capacity", cooling_capacity: "cooling capacity", rla: "RLA", lra: "LRA", fla: "FLA",
    mca: "MCA", mocp: "MOCP / max fuse", manufacture_date: "manufacture date",
  };
  return map[k];
}
