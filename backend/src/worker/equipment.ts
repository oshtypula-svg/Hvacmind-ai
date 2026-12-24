import type { NameplateScanResult, NameplateScanReview, UserEquipment } from "../contracts/api.ts";
import { reviewNameplate, sanitizeNameplate, type ManufacturerRow, type ModelRow } from "../equipment/nameplate.ts";
import { normalizeModelNumber } from "../knowledge/models.ts";
import type { AuthUser } from "./auth.ts";
import { invalid } from "./conversations.ts";
import { HttpError, isUuid } from "./http.ts";
import { pg, type Db } from "./supabase.ts";

const COLS = "select=id,nickname,manufacturer_name,model_number,serial_number,equipment_type,location_label,nameplate,confirmed_at,created_at,updated_at";
export const EQUIPMENT_TYPES = [
  "gas_furnace", "electric_furnace", "boiler", "air_conditioner", "heat_pump", "air_handler", "evaporator_coil", "packaged_unit",
  "rooftop_unit", "mini_split", "vrf", "chiller", "cooling_tower", "water_heater", "thermostat", "control", "refrigeration",
  "erv_hrv", "iaq", "other",
] as const;

const text = (v: unknown, field: string, max: number): string | null | undefined => {
  if (v === undefined) return undefined;
  if (v === null) return null;
  if (typeof v !== "string") throw invalid(field, "must be text");
  const t = v.replace(/\s+/g, " ").trim();
  if (t.length > max) throw invalid(field, `at most ${max} characters`);
  return t || null;
};

function fields(body: Record<string, unknown>): Record<string, unknown> {
  const out: Record<string, unknown> = {};
  const set = (k: string, v: unknown) => { if (v !== undefined) out[k] = v; };
  set("nickname", text(body.nickname, "nickname", 120));
  set("manufacturer_name", text(body.manufacturer_name, "manufacturer_name", 120));
  set("model_number", text(body.model_number, "model_number", 64));
  set("serial_number", text(body.serial_number, "serial_number", 64));
  set("location_label", text(body.location_label, "location_label", 200));
  set("notes", text(body.notes, "notes", 2000));
  if (body.equipment_type !== undefined) {
    if (body.equipment_type !== null && !(EQUIPMENT_TYPES as readonly unknown[]).includes(body.equipment_type)) throw invalid("equipment_type", "unknown type");
    out.equipment_type = body.equipment_type;
  }
  if (body.nameplate !== undefined) out.nameplate = sanitizeNameplate(body.nameplate);
  if (body.source !== undefined) out.source = body.source === "scan" ? "scan" : "manual";
  if (body.confirmed === true) out.confirmed_at = new Date().toISOString();
  return out;
}

export async function listEquipment(db: Db): Promise<{ items: UserEquipment[] }> {
  return { items: await db.select<UserEquipment>("user_equipment", `${COLS}&order=updated_at.desc&limit=500`) };
}

export async function createEquipment(db: Db, user: AuthUser, body: Record<string, unknown>): Promise<UserEquipment> {
  const row: Record<string, unknown> = { ...fields(body), user_id: user.id };
  if (body.id !== undefined) { if (!isUuid(body.id)) throw invalid("id", "must be a UUID"); row.id = body.id; }
  const out = await db.insert<UserEquipment>("user_equipment", row, { query: COLS });
  return out[0]!;
}

export async function getEquipment(db: Db, id: string): Promise<UserEquipment> {
  if (!isUuid(id)) throw new HttpError("not_found", "Equipment not found.");
  const row = (await db.select<UserEquipment>("user_equipment", `${COLS}&id=eq.${pg(id)}`))[0];
  if (!row) throw new HttpError("not_found", "Equipment not found.");
  return row;
}

export async function updateEquipment(db: Db, id: string, body: Record<string, unknown>): Promise<UserEquipment> {
  await getEquipment(db, id);
  const patch = fields(body);
  if (!Object.keys(patch).length) throw invalid("body", "nothing to change");
  return (await db.update<UserEquipment>("user_equipment", `id=eq.${pg(id)}&${COLS}`, patch))[0]!;
}

export async function deleteEquipment(db: Db, id: string): Promise<void> {
  if (!isUuid(id) || (await db.delete("user_equipment", `id=eq.${pg(id)}`)) === 0) throw new HttpError("not_found", "Equipment not found.");
}

/** POST /v1/equipment/scan-results — normalization only; OCR ran on the device. Nothing is saved. */
export async function reviewScan(db: Db, body: Record<string, unknown>): Promise<NameplateScanReview> {
  const lines = Array.isArray(body.raw_text_lines) ? body.raw_text_lines : [];
  if (lines.length > 200) throw invalid("raw_text_lines", "at most 200 lines");
  const scan: NameplateScanResult = { raw_text_lines: lines.filter((l): l is string => typeof l === "string").map((l) => l.slice(0, 200)), fields: sanitizeNameplate(body.fields) };
  const manufacturers = await db.select<ManufacturerRow>("manufacturers", "select=id,name,aliases&limit=1000");
  const norm = normalizeModelNumber(scan.fields.model_number?.value);
  const models = norm ? await db.select<ModelRow>("equipment_models", `select=id,manufacturer_id,normalized_model_number&normalized_model_number=eq.${pg(norm)}&verified=eq.true&limit=10`) : [];
  return reviewNameplate(scan, manufacturers, models);
}
