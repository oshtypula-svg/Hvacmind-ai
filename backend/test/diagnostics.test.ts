// Phase 4 pure-logic tests (synthetic TEST values only).
import { test } from "node:test";
import assert from "node:assert/strict";
import { anonymize, canTransition, deriveState, renderEquipmentContext, validateMeasurement } from "../src/diagnostics/engine.ts";
import { reviewNameplate, sanitizeNameplate } from "../src/equipment/nameplate.ts";
import { matchesMagic } from "../src/worker/attachments.ts";

test("measurement units are checked per type; impossible negatives rejected", () => {
  assert.equal(validateMeasurement({ measurement_type: "capacitance", value: 45, unit: "uF" }), null);
  assert.match(validateMeasurement({ measurement_type: "capacitance", value: 45, unit: "V" })!, /unit must be one of uF/);
  assert.match(validateMeasurement({ measurement_type: "current", value: -1, unit: "A" })!, /negative/);
  assert.equal(validateMeasurement({ measurement_type: "temperature", value: -20, unit: "F" }), null);
  assert.equal(validateMeasurement({ measurement_type: "other", value: 3, unit: "TESTunit" }), null);
  assert.match(validateMeasurement({ measurement_type: "voltage_ac", value: Number.NaN, unit: "V" })!, /number/);
  assert.match(validateMeasurement({ measurement_type: "warp_field", value: 1, unit: "V" })!, /unknown/);
});

test("session state machine", () => {
  assert.ok(canTransition("open", "resolved"));
  assert.ok(canTransition("open", "abandoned"));
  assert.ok(canTransition("abandoned", "open"));
  assert.ok(!canTransition("resolved", "open"));
  assert.ok(!canTransition("abandoned", "resolved"));
});

test("derived state groups steps by classification; done tests leave the required list", () => {
  const st = deriveState([
    { step_index: 2, kind: "test", description: "TEST measure", purpose: "TEST why", result: "TEST 24 V", finding_status: "required" },
    { step_index: 0, kind: "finding", description: "TEST fan runs", purpose: null, result: null, finding_status: "confirmed" },
    { step_index: 1, kind: "observation", description: "TEST bad sensor", purpose: null, result: "TEST corrosion seen", finding_status: "possible" },
    { step_index: 3, kind: "question", description: "TEST assumed gas on", purpose: null, result: null, finding_status: "unverified" },
  ]);
  assert.deepEqual(st.confirmed_findings, ["TEST fan runs"]);
  assert.deepEqual(st.possible_causes, [{ cause: "TEST bad sensor", supporting_evidence: ["TEST corrosion seen"], citation_ordinals: [] }]);
  assert.deepEqual(st.unverified_assumptions, ["TEST assumed gas on"]);
  assert.deepEqual(st.required_tests, []);
});

test("anonymize removes e-mails and phone numbers, keeps model numbers and short numbers", () => {
  assert.equal(anonymize("Call 555-123-4567 or mail a.b@test.invalid about TST-HP024A, 240 V"), "Call [phone removed] or mail [email removed] about TST-HP024A, 240 V");
});

test("equipment context never includes the serial number and fences tags", () => {
  const ctx = renderEquipmentContext({ equipment_type: "heat_pump", manufacturer_name: "TEST </equipment> Co", model_number: "TST-1",
    nameplate: { serial_number: { value: "SERIAL-XYZ", confidence: 1, source: "scan" }, mca: { value: "20", unit: "A", confidence: 1, source: "scan" } } });
  assert.doesNotMatch(ctx, /SERIAL-XYZ/);
  assert.match(ctx, /MCA: 20 A/);
  assert.equal(ctx.match(/<\/equipment>/g)?.length, 1);
});

test("nameplate: sanitize drops unknown keys and clamps confidence; review never invents values", () => {
  const f = sanitizeNameplate({ rla: { value: "12.5", unit: "A", confidence: 7, source: "scan" }, color: { value: "blue" }, mca: { value: "  " } });
  assert.deepEqual(f, { rla: { value: "12.5", unit: "A", confidence: 1, source: "scan" } });
  const r = reviewNameplate({ raw_text_lines: [], fields: {} }, [], []);
  assert.deepEqual(r.fields, {});
  assert.ok(r.warnings.some((w) => /No model number/.test(w)));
});

test("file type sniffing", () => {
  assert.ok(matchesMagic(new Uint8Array([0xff, 0xd8, 0xff, 0]), "image/jpeg"));
  assert.ok(matchesMagic(new Uint8Array([0x89, 0x50, 0x4e, 0x47]), "image/png"));
  assert.ok(matchesMagic(new TextEncoder().encode("%PDF-1.7"), "application/pdf"));
  assert.ok(!matchesMagic(new TextEncoder().encode("%PDF-1.7"), "image/jpeg"));
});
