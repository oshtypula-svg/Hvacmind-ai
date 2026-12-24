import Foundation

public enum MeasurementType: String, Codable, CaseIterable, Sendable, Identifiable {
    case voltageAC = "voltage_ac", voltageDC = "voltage_dc", resistance, current, capacitance, temperature
    case staticPressure = "static_pressure", refrigerantPressure = "refrigerant_pressure", superheat, subcooling
    case flameSignal = "flame_signal", airflow
    case gasPressure = "gas_pressure", other

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .voltageAC: "Voltage (AC)"
        case .voltageDC: "Voltage (DC)"
        case .resistance: "Resistance"
        case .current: "Current"
        case .capacitance: "Capacitance"
        case .temperature: "Temperature"
        case .staticPressure: "Static pressure"
        case .refrigerantPressure: "Refrigerant pressure"
        case .superheat: "Superheat"
        case .subcooling: "Subcooling"
        case .flameSignal: "Flame signal"
        case .airflow: "Airflow"
        case .gasPressure: "Gas pressure"
        case .other: "Other"
        }
    }

    /// Accepted unit codes, mirroring MEASUREMENT_UNITS in backend/src/diagnostics/engine.ts. Empty = any.
    public var units: [String] {
        switch self {
        case .voltageAC, .voltageDC: ["V", "mV"]
        case .resistance: ["ohm", "kohm", "Mohm"]
        case .current: ["A", "mA"]
        case .capacitance: ["uF"]
        case .temperature: ["F", "C"]
        case .staticPressure: ["in_wc", "Pa"]
        case .refrigerantPressure: ["psig", "kPa", "bar"]
        case .superheat, .subcooling: ["delta_F", "delta_K"]
        case .flameSignal: ["uA", "V"]
        case .airflow: ["cfm", "L_s", "m3_h"]
        case .gasPressure: ["in_wc", "Pa", "kPa", "mbar"]
        case .other: []
        }
    }

    public var nonNegative: Bool {
        switch self {
        case .voltageAC, .resistance, .current, .capacitance, .flameSignal, .airflow: true
        default: false
        }
    }

    /// Default unit for the user's unit system.
    public func defaultUnit(_ system: UnitSystem) -> String {
        switch (self, system) {
        case (.temperature, .metric): "C"
        case (.staticPressure, .metric), (.gasPressure, .metric): "Pa"
        case (.refrigerantPressure, .metric): "kPa"
        case (.superheat, .metric), (.subcooling, .metric): "delta_K"
        case (.airflow, .metric): "L_s"
        default: units.first ?? ""
        }
    }

    /// nil when valid, otherwise a short reason (same rules as the server).
    public func validate(value: Double, unit: String) -> String? {
        guard value.isFinite, abs(value) <= 1e7 else { return "Enter a number." }
        let u = unit.trimmingCharacters(in: .whitespaces)
        if u.isEmpty { return "Choose a unit." }
        if !units.isEmpty && !units.contains(u) { return "Unit must be one of \(units.map(unitLabel).joined(separator: ", "))." }
        if nonNegative && value < 0 { return "This measurement can't be negative." }
        return nil
    }
}

/// Display label for a unit code.
public func unitLabel(_ code: String) -> String {
    switch code {
    case "ohm": "Ω"
    case "kohm": "kΩ"
    case "Mohm": "MΩ"
    case "uF": "µF"
    case "F": "°F"
    case "C": "°C"
    case "in_wc": "in. w.c."
    case "delta_F": "°F (Δ)"
    case "delta_K": "K (Δ)"
    case "uA": "µA"
    case "L_s": "L/s"
    case "m3_h": "m³/h"
    default: code
    }
}

public enum SessionStatus: String, Codable, Sendable { case open, resolved, abandoned }
public enum StepKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case question, test, observation, finding
    public var id: String { rawValue }
    public var label: String { rawValue.capitalized }
}
public enum FindingStatus: String, Codable, CaseIterable, Sendable, Identifiable {
    case confirmed, possible, unverified, required
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .confirmed: "Confirmed finding"
        case .possible: "Possible cause"
        case .unverified: "Unverified assumption"
        case .required: "Required test"
        }
    }
}
public enum RepairOutcome: String, Codable, CaseIterable, Sendable, Identifiable {
    case fixed, partiallyFixed = "partially_fixed", notFixed = "not_fixed", unknown
    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .fixed: "Fixed"
        case .partiallyFixed: "Partially fixed"
        case .notFixed: "Not fixed"
        case .unknown: "Unknown"
        }
    }
}

public struct DiagnosticStep: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var stepIndex: Int
    public var kind: StepKind
    public var description: String
    public var purpose: String?
    public var result: String?
    public var findingStatus: FindingStatus?

    public init(id: UUID = UUID(), stepIndex: Int, kind: StepKind, description: String, purpose: String? = nil, result: String? = nil, findingStatus: FindingStatus? = nil) {
        self.id = id
        self.stepIndex = stepIndex
        self.kind = kind
        self.description = description
        self.purpose = purpose
        self.result = result
        self.findingStatus = findingStatus
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, description, purpose, result
        case stepIndex = "step_index", findingStatus = "finding_status"
    }
}

public struct Measurement: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var measurementType: MeasurementType
    public var value: Double
    public var unit: String
    public var measurementPoint: String?
    public var notes: String?
    public var measuredAt: Date

    public init(id: UUID = UUID(), measurementType: MeasurementType, value: Double, unit: String, measurementPoint: String? = nil, notes: String? = nil, measuredAt: Date = .now) {
        self.id = id
        self.measurementType = measurementType
        self.value = value
        self.unit = unit
        self.measurementPoint = measurementPoint
        self.notes = notes
        self.measuredAt = measuredAt
    }

    enum CodingKeys: String, CodingKey {
        case id, value, unit, notes
        case measurementType = "measurement_type", measurementPoint = "measurement_point", measuredAt = "measured_at"
    }

    public var display: String {
        let v = value.formatted(.number.precision(.fractionLength(0...3)))
        return "\(v) \(unitLabel(unit))"
    }
}

public struct DiagnosticState: Codable, Hashable, Sendable {
    public struct Cause: Codable, Hashable, Sendable {
        public var cause: String
        public var supportingEvidence: [String]
        enum CodingKeys: String, CodingKey { case cause, supportingEvidence = "supporting_evidence" }
    }
    public struct RequiredTest: Codable, Hashable, Sendable {
        public var test: String
        public var purpose: String
    }
    public var confirmedFindings: [String]
    public var possibleCauses: [Cause]
    public var unverifiedAssumptions: [String]
    public var requiredTests: [RequiredTest]

    enum CodingKeys: String, CodingKey {
        case confirmedFindings = "confirmed_findings", possibleCauses = "possible_causes"
        case unverifiedAssumptions = "unverified_assumptions", requiredTests = "required_tests"
    }

    public static let empty = DiagnosticState(confirmedFindings: [], possibleCauses: [], unverifiedAssumptions: [], requiredTests: [])

    public init(confirmedFindings: [String], possibleCauses: [Cause], unverifiedAssumptions: [String], requiredTests: [RequiredTest]) {
        self.confirmedFindings = confirmedFindings
        self.possibleCauses = possibleCauses
        self.unverifiedAssumptions = unverifiedAssumptions
        self.requiredTests = requiredTests
    }

    /// Same derivation as the server's `deriveState`, so the offline store behaves identically.
    public static func derive(from steps: [DiagnosticStep]) -> DiagnosticState {
        let sorted = steps.sorted { $0.stepIndex < $1.stepIndex }
        func by(_ s: FindingStatus) -> [DiagnosticStep] { sorted.filter { $0.findingStatus == s } }
        return DiagnosticState(
            confirmedFindings: by(.confirmed).map { step in
                if let r = step.result, !r.isEmpty { return "\(step.description): \(r)" }
                return step.description
            },
            possibleCauses: by(.possible).map { Cause(cause: $0.description, supportingEvidence: $0.result.map { [$0] } ?? []) },
            unverifiedAssumptions: by(.unverified).map(\.description),
            requiredTests: by(.required).filter { ($0.result ?? "").isEmpty }.map { RequiredTest(test: $0.description, purpose: $0.purpose ?? "") }
        )
    }
}

public struct DiagnosticSession: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var userEquipmentId: UUID?
    public var equipmentType: String?
    public var manufacturerName: String?
    public var modelNumber: String?
    public var reportedSymptoms: [String]
    public var faultCodes: [String]
    public var status: SessionStatus
    public var finalRepair: String?
    public var repairOutcome: RepairOutcome?
    public var resolvedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date
    /// Present on the detail endpoint only.
    public var steps: [DiagnosticStep]?
    public var measurements: [Measurement]?

    public init(id: UUID = UUID(), userEquipmentId: UUID? = nil, equipmentType: String? = nil, manufacturerName: String? = nil,
                modelNumber: String? = nil, reportedSymptoms: [String] = [], faultCodes: [String] = [], status: SessionStatus = .open,
                finalRepair: String? = nil, repairOutcome: RepairOutcome? = nil, resolvedAt: Date? = nil,
                createdAt: Date = .now, updatedAt: Date = .now, steps: [DiagnosticStep]? = [], measurements: [Measurement]? = []) {
        self.id = id
        self.userEquipmentId = userEquipmentId
        self.equipmentType = equipmentType
        self.manufacturerName = manufacturerName
        self.modelNumber = modelNumber
        self.reportedSymptoms = reportedSymptoms
        self.faultCodes = faultCodes
        self.status = status
        self.finalRepair = finalRepair
        self.repairOutcome = repairOutcome
        self.resolvedAt = resolvedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.steps = steps
        self.measurements = measurements
    }

    enum CodingKeys: String, CodingKey {
        case id, status, steps, measurements
        case userEquipmentId = "user_equipment_id", equipmentType = "equipment_type", manufacturerName = "manufacturer_name"
        case modelNumber = "model_number", reportedSymptoms = "reported_symptoms", faultCodes = "fault_codes"
        case finalRepair = "final_repair", repairOutcome = "repair_outcome", resolvedAt = "resolved_at"
        case createdAt = "created_at", updatedAt = "updated_at"
    }

    public var state: DiagnosticState { DiagnosticState.derive(from: steps ?? []) }

    public var title: String {
        let eq = [manufacturerName, modelNumber].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        let symptom = reportedSymptoms.first ?? "Diagnostic session"
        return eq.isEmpty ? symptom : "\(symptom) · \(eq)"
    }
}
