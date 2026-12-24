import type { DiagnosticState, MeasurementType } from "../contracts/api.ts";
import { anonymize, canTransition, deriveState, validateMeasurement, type SessionStatus, type StepRow } from "../diagnostics/engine.ts";
import type { AuthUser } from "./auth.ts";
import { invalid } from "./conversations.ts";
import { HttpError, isUuid } from "./http.ts";
import { pg, type Db } from "./supabase.ts";

export interface SessionRow {
  id: string; user_equipment_id: string | null; equipment_type: string | null; manufacturer_name: string | null; model_number: string | null;
  serial_number: string | null; reported_symptoms: string[]; fault_codes: string[]; operating_conditions: Record<string, unknown>;
  state: DiagnosticState | Record<string, never>; status: SessionStatus; final_repair: string | null; repair_outcome: string | null;
  resolved_at: string | null; created_at: string; updated_at: string;
}
const COLS = "select=id,user_equipment_id,equipment_type,manufacturer_name,model_number,serial_number,reported_symptoms,fault_codes,operating_conditions,state,status,final_repair,repair_outcome,resolved_at,created_at,updated_at";
const STEP_COLS = "select=id,step_index,kind,description,purpose,result,finding_status,created_at,updated_at";
const MEAS_COLS = "select=id,step_id,measurement_type,value,unit,measurement_point,notes,measured_at";
const OUTCOMES = ["fixed", "partially_fixed", "not_fixed", "unknown"] as const;
const KINDS = ["question", "test", "observation", "finding"] as const;
const FINDINGS = ["confirmed", "possible", "unverified", "required"] as const;

function textList(v: unknown, field: string, maxItems = 20, maxLen = 300): string[] | undefined {
  if (v === undefined) return undefined;
  if (!Array.isArray(v) || v.length > maxItems) throw invalid(field, `list of up to ${maxItems} items`);
  return v.map((x) => {
    if (typeof x !== "string" || !x.trim() || x.length > maxLen) throw invalid(field, `each item 1 to ${maxLen} characters`);
    return x.trim();
  });
}
function opt(v: unknown, field: string, max: number): string | null | undefined {
  if (v === undefined) return undefined;
  if (v === null) return null;
  if (typeof v !== "string" || v.length > max) throw invalid(field, `text up to ${max} characters`);
  return v.trim() || null;
}

export async function listSessions(db: Db): Promise<{ items: SessionRow[] }> {
  return { items: await db.select<SessionRow>("diagnostic_sessions", `${COLS}&order=updated_at.desc&limit=200`) };
}

export async function createSession(db: Db, user: AuthUser, body: Record<string, unknown>): Promise<SessionRow> {
  const row: Record<string, unknown> = { user_id: user.id, state: deriveState([]) };
  if (body.id !== undefined) { if (!isUuid(body.id)) throw invalid("id", "must be a UUID"); row.id = body.id; }
  if (body.user_equipment_id !== undefined && body.user_equipment_id !== null) {
    if (!isUuid(body.user_equipment_id)) throw invalid("user_equipment_id", "must be a UUID");
    const eq = (await db.select<{ id: string; equipment_type: string | null; manufacturer_name: string | null; model_number: string | null; serial_number: string | null }>(
      "user_equipment", `select=id,equipment_type,manufacturer_name,model_number,serial_number&id=eq.${pg(body.user_equipment_id)}`))[0];
    if (!eq) throw invalid("user_equipment_id", "equipment not found");
    Object.assign(row, { user_equipment_id: eq.id, equipment_type: eq.equipment_type, manufacturer_name: eq.manufacturer_name, model_number: eq.model_number, serial_number: eq.serial_number });
  }
  for (const k of ["equipment_type", "manufacturer_name", "model_number", "serial_number"] as const) {
    const v = opt(body[k], k, 120);
    if (v !== undefined) row[k] = v;
  }
  const symptoms = textList(body.reported_symptoms, "reported_symptoms");
  if (symptoms) row.reported_symptoms = symptoms;
  const codes = textList(body.fault_codes, "fault_codes", 20, 40);
  if (codes) row.fault_codes = codes;
  return (await db.insert<SessionRow>("diagnostic_sessions", row, { query: COLS }))[0]!;
}

async function sessionRow(db: Db, id: string): Promise<SessionRow> {
  if (!isUuid(id)) throw new HttpError("not_found", "Diagnostic session not found.");
  const s = (await db.select<SessionRow>("diagnostic_sessions", `${COLS}&id=eq.${pg(id)}`))[0];
  if (!s) throw new HttpError("not_found", "Diagnostic session not found.");
  return s;
}

export async function getSession(db: Db, id: string) {
  const s = await sessionRow(db, id);
  const [steps, measurements] = await Promise.all([
    db.select<StepRow & { id: string }>("diagnostic_steps", `${STEP_COLS}&session_id=eq.${pg(id)}&order=step_index.asc`),
    db.select<{ id: string; measurement_type: MeasurementType; value: number; unit: string }>("diagnostic_measurements", `${MEAS_COLS}&session_id=eq.${pg(id)}&order=measured_at.asc&limit=500`),
  ]);
  return { ...s, state: deriveState(steps), steps, measurements };
}

export async function updateSession(db: Db, id: string, body: Record<string, unknown>): Promise<SessionRow> {
  const s = await sessionRow(db, id);
  const patch: Record<string, unknown> = {};
  const symptoms = textList(body.reported_symptoms, "reported_symptoms");
  if (symptoms) patch.reported_symptoms = symptoms;
  const codes = textList(body.fault_codes, "fault_codes", 20, 40);
  if (codes) patch.fault_codes = codes;
  for (const k of ["equipment_type", "manufacturer_name", "model_number"] as const) {
    const v = opt(body[k], k, 120);
    if (v !== undefined) patch[k] = v;
  }
  if (body.status !== undefined) {
    if (body.status === "resolved") throw invalid("status", "use POST /v1/diagnostics/{id}/resolve");
    if (body.status !== "open" && body.status !== "abandoned") throw invalid("status", "open or abandoned");
    if (!canTransition(s.status, body.status)) throw new HttpError("conflict", `A ${s.status} session can't become ${body.status}.`);
    patch.status = body.status;
  }
  if (!Object.keys(patch).length) throw invalid("body", "nothing to change");
  if (s.status === "resolved") throw new HttpError("conflict", "This session is resolved and can't be changed.");
  return (await db.update<SessionRow>("diagnostic_sessions", `id=eq.${pg(id)}&${COLS}`, patch))[0]!;
}

async function requireOpen(db: Db, id: string): Promise<SessionRow> {
  const s = await sessionRow(db, id);
  if (s.status !== "open") throw new HttpError("conflict", "This session is not open.");
  return s;
}

async function refreshState(db: Db, id: string): Promise<void> {
  const steps = await db.select<StepRow>("diagnostic_steps", `${STEP_COLS}&session_id=eq.${pg(id)}`);
  await db.update("diagnostic_sessions", `id=eq.${pg(id)}`, { state: deriveState(steps) });
}

export async function addStep(db: Db, user: AuthUser, id: string, body: Record<string, unknown>) {
  await requireOpen(db, id);
  if (!(KINDS as readonly unknown[]).includes(body.kind)) throw invalid("kind", KINDS.join(", "));
  const description = opt(body.description, "description", 500);
  if (!description) throw invalid("description", "required");
  if (body.finding_status !== undefined && body.finding_status !== null && !(FINDINGS as readonly unknown[]).includes(body.finding_status)) throw invalid("finding_status", FINDINGS.join(", "));
  const last = await db.select<{ step_index: number }>("diagnostic_steps", `select=step_index&session_id=eq.${pg(id)}&order=step_index.desc&limit=1`);
  const row = await db.insert("diagnostic_steps", {
    session_id: id, user_id: user.id, step_index: (last[0]?.step_index ?? -1) + 1, kind: body.kind, description,
    purpose: opt(body.purpose, "purpose", 500) ?? null, result: opt(body.result, "result", 1000) ?? null, finding_status: body.finding_status ?? null,
  }, { query: STEP_COLS });
  await refreshState(db, id);
  return row[0];
}

export async function updateStep(db: Db, id: string, stepId: string, body: Record<string, unknown>) {
  await requireOpen(db, id);
  if (!isUuid(stepId)) throw new HttpError("not_found", "Step not found.");
  const patch: Record<string, unknown> = {};
  for (const [k, max] of [["description", 500], ["purpose", 500], ["result", 1000]] as const) {
    const v = opt(body[k], k, max);
    if (v !== undefined) patch[k] = v;
  }
  if (body.finding_status !== undefined) {
    if (body.finding_status !== null && !(FINDINGS as readonly unknown[]).includes(body.finding_status)) throw invalid("finding_status", FINDINGS.join(", "));
    patch.finding_status = body.finding_status;
  }
  if (!Object.keys(patch).length) throw invalid("body", "nothing to change");
  const out = await db.update("diagnostic_steps", `id=eq.${pg(stepId)}&session_id=eq.${pg(id)}&${STEP_COLS}`, patch);
  if (!out.length) throw new HttpError("not_found", "Step not found.");
  await refreshState(db, id);
  return out[0];
}

export async function addMeasurement(db: Db, user: AuthUser, id: string, body: Record<string, unknown>) {
  await requireOpen(db, id);
  const problem = validateMeasurement(body as { measurement_type: unknown; value: unknown; unit: unknown });
  if (problem) throw invalid("measurement", problem);
  if (body.step_id !== undefined && body.step_id !== null && !isUuid(body.step_id)) throw invalid("step_id", "must be a UUID");
  const row = await db.insert("diagnostic_measurements", {
    session_id: id, user_id: user.id, step_id: body.step_id ?? null, measurement_type: body.measurement_type, value: body.value, unit: body.unit,
    measurement_point: opt(body.measurement_point, "measurement_point", 200) ?? null, notes: opt(body.notes, "notes", 1000) ?? null,
  }, { query: MEAS_COLS });
  await db.update("diagnostic_sessions", `id=eq.${pg(id)}`, { updated_at: new Date().toISOString() });
  return row[0];
}

/**
 * Resolve: records the final repair and outcome. Sharing as a repair case needs the
 * user's standing consent; the shared case carries no serial number, location or
 * contact details, goes to the reviewer queue, and is never verified automatically.
 */
export async function resolveSession(db: Db, user: AuthUser, id: string, body: Record<string, unknown>) {
  const s = await requireOpen(db, id);
  const finalRepair = opt(body.final_repair, "final_repair", 2000);
  if (!finalRepair) throw invalid("final_repair", "describe what fixed it (or what was done)");
  if (!(OUTCOMES as readonly unknown[]).includes(body.repair_outcome)) throw invalid("repair_outcome", OUTCOMES.join(", "));
  const share = body.share_as_repair_case === true;
  if (share) {
    const prefs = (await db.select<{ consent_share_repairs: boolean }>("user_preferences", `select=consent_share_repairs&user_id=eq.${pg(user.id)}`))[0];
    if (!prefs?.consent_share_repairs) throw invalid("share_as_repair_case", "turn on \"Share repair outcomes\" in Settings first");
  }
  const now = new Date().toISOString();
  const updated = (await db.update<SessionRow>("diagnostic_sessions", `id=eq.${pg(id)}&${COLS}`, {
    status: "resolved", final_repair: finalRepair, repair_outcome: body.repair_outcome, resolved_at: now,
  }))[0]!;
  let repairCaseId: string | null = null;
  if (share) {
    const symptoms = anonymize([...s.reported_symptoms, ...s.fault_codes.map((c) => `code ${c}`)].join("; ") || "not recorded");
    const rc = await db.insert<{ id: string }>("repair_cases", {
      diagnostic_session_id: id, submitted_by: user.id, equipment_type: s.equipment_type, manufacturer_name: s.manufacturer_name,
      model_number: s.model_number, symptoms, final_repair: anonymize(finalRepair), outcome: body.repair_outcome, consent_given_at: now, status: "submitted",
    }, { query: "select=id" });
    repairCaseId = rc[0]?.id ?? null;
  }
  return { ...updated, repair_case_id: repairCaseId };
}

// --- Reviewer queue (reviewers and admins only) --------------------------------

async function requireReviewer(db: Db, user: AuthUser): Promise<void> {
  const p = (await db.select<{ app_role: string }>("profiles", `select=app_role&id=eq.${pg(user.id)}`))[0];
  if (p?.app_role !== "reviewer" && p?.app_role !== "admin") throw new HttpError("forbidden", "Only reviewers can do this.");
}

export async function listRepairCases(db: Db, user: AuthUser, url: URL) {
  await requireReviewer(db, user);
  const status = url.searchParams.get("status") ?? "submitted";
  if (!["submitted", "in_review", "approved", "rejected"].includes(status)) throw invalid("status", "submitted, in_review, approved or rejected");
  return { items: await db.select("repair_cases", `select=id,equipment_type,manufacturer_name,model_number,symptoms,final_repair,outcome,status,created_at&status=eq.${status}&order=created_at.asc&limit=200`) };
}

export async function reviewRepairCase(db: Db, user: AuthUser, id: string, body: Record<string, unknown>) {
  await requireReviewer(db, user);
  if (!isUuid(id)) throw new HttpError("not_found", "Repair case not found.");
  const decision = body.decision;
  if (decision !== "approve" && decision !== "reject" && decision !== "needs_info") throw invalid("decision", "approve, reject or needs_info");
  const status = decision === "approve" ? "approved" : decision === "reject" ? "rejected" : "in_review";
  const updated = await db.update<{ id: string; status: string }>("repair_cases", `id=eq.${pg(id)}&select=id,status`, { status });
  if (!updated.length) throw new HttpError("not_found", "Repair case not found.");
  await db.insert("repair_case_reviews", { repair_case_id: id, reviewer_id: user.id, decision, notes: opt(body.notes, "notes", 2000) ?? null }, { query: "select=id" });
  return updated[0];
}

// --- Preferences (consents are explicit and revocable) ---------------------------

const PREF_COLS = "select=unit_system,default_mode,appearance,conversation_retention_days,consent_model_training,consent_share_repairs";
export async function getPreferences(db: Db, user: AuthUser) {
  const p = (await db.select("user_preferences", `${PREF_COLS}&user_id=eq.${pg(user.id)}`))[0];
  if (!p) throw new HttpError("not_found", "Preferences not found.");
  return p;
}
export async function updatePreferences(db: Db, user: AuthUser, body: Record<string, unknown>) {
  const patch: Record<string, unknown> = {};
  if (body.unit_system !== undefined) { if (body.unit_system !== "imperial" && body.unit_system !== "metric") throw invalid("unit_system", "imperial or metric"); patch.unit_system = body.unit_system; }
  if (body.consent_share_repairs !== undefined) { if (typeof body.consent_share_repairs !== "boolean") throw invalid("consent_share_repairs", "true or false"); patch.consent_share_repairs = body.consent_share_repairs; }
  if (body.consent_model_training !== undefined) { if (typeof body.consent_model_training !== "boolean") throw invalid("consent_model_training", "true or false"); patch.consent_model_training = body.consent_model_training; }
  if (body.conversation_retention_days !== undefined) {
    const d = body.conversation_retention_days;
    if (d !== null && (typeof d !== "number" || !Number.isInteger(d) || d < 1 || d > 3650)) throw invalid("conversation_retention_days", "null or 1 to 3650");
    patch.conversation_retention_days = d;
  }
  if (!Object.keys(patch).length) throw invalid("body", "nothing to change");
  const out = await db.update("user_preferences", `user_id=eq.${pg(user.id)}&${PREF_COLS}`, patch);
  if (!out.length) throw new HttpError("not_found", "Preferences not found.");
  return out[0];
}
