import Foundation

/// Nameplate field names, matching `NameplateFieldKey` in backend/src/contracts/api.ts.
public enum NameplateFieldKey: String, Codable, CaseIterable, Sendable, Identifiable {
    case manufacturer
    case modelNumber = "model_number"
    case serialNumber = "serial_number"
    case voltage, phase
    case frequencyHz = "frequency_hz"
    case refrigerantType = "refrigerant_type"
    case refrigerantCharge = "refrigerant_charge"
    case heatingCapacity = "heating_capacity"
    case coolingCapacity = "cooling_capacity"
    case rla, lra, fla, mca, mocp
    case manufactureDate = "manufacture_date"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .manufacturer: "Manufacturer"
        case .modelNumber: "Model number"
        case .serialNumber: "Serial number"
        case .voltage: "Voltage"
        case .phase: "Phase"
        case .frequencyHz: "Frequency (Hz)"
        case .refrigerantType: "Refrigerant"
        case .refrigerantCharge: "Refrigerant charge"
        case .heatingCapacity: "Heating capacity"
        case .coolingCapacity: "Cooling capacity"
        case .rla: "RLA"
        case .lra: "LRA"
        case .fla: "FLA"
        case .mca: "MCA"
        case .mocp: "MOCP / max fuse"
        case .manufactureDate: "Manufacture date"
        }
    }
}

public enum FieldSource: String, Codable, Sendable { case scan, manual }

public struct NameplateField: Codable, Hashable, Sendable {
    public var value: String
    public var unit: String?
    /// 0...1. Scanned values under `NameplateField.lowConfidence` are highlighted for checking.
    public var confidence: Double
    public var source: FieldSource

    public static let lowConfidence = 0.6

    public init(value: String, unit: String? = nil, confidence: Double = 1, source: FieldSource = .manual) {
        self.value = value
        self.unit = unit
        self.confidence = confidence
        self.source = source
    }

    public var needsCheck: Bool { source == .scan && confidence < Self.lowConfidence }
}

public typealias Nameplate = [NameplateFieldKey: NameplateField]

/// Codable wrapper so the nameplate encodes as a JSON object keyed by the wire names.
public struct NameplateCoding: Codable, Hashable, Sendable {
    public var fields: Nameplate
    public init(_ fields: Nameplate) { self.fields = fields }

    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode([String: NameplateField].self)
        var out: Nameplate = [:]
        for (k, v) in raw { if let key = NameplateFieldKey(rawValue: k) { out[key] = v } }
        fields = out
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(Dictionary(uniqueKeysWithValues: fields.map { ($0.key.rawValue, $0.value) }))
    }
}

public enum EquipmentType: String, Codable, CaseIterable, Sendable, Identifiable {
    case gasFurnace = "gas_furnace", electricFurnace = "electric_furnace", boiler
    case airConditioner = "air_conditioner", heatPump = "heat_pump", airHandler = "air_handler"
    case evaporatorCoil = "evaporator_coil", packagedUnit = "packaged_unit", rooftopUnit = "rooftop_unit"
    case miniSplit = "mini_split", vrf, chiller, coolingTower = "cooling_tower", waterHeater = "water_heater"
    case thermostat, control, refrigeration, ervHrv = "erv_hrv", iaq, other

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .gasFurnace: "Gas furnace"
        case .electricFurnace: "Electric furnace"
        case .boiler: "Boiler"
        case .airConditioner: "Air conditioner"
        case .heatPump: "Heat pump"
        case .airHandler: "Air handler"
        case .evaporatorCoil: "Evaporator coil"
        case .packagedUnit: "Packaged unit"
        case .rooftopUnit: "Rooftop unit"
        case .miniSplit: "Mini-split"
        case .vrf: "VRF / VRV"
        case .chiller: "Chiller"
        case .coolingTower: "Cooling tower"
        case .waterHeater: "Water heater"
        case .thermostat: "Thermostat"
        case .control: "Control"
        case .refrigeration: "Refrigeration"
        case .ervHrv: "ERV / HRV"
        case .iaq: "Indoor air quality"
        case .other: "Other"
        }
    }
}

/// A piece of equipment in the technician's library (`UserEquipment` on the wire).
public struct EquipmentItem: Codable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var nickname: String?
    public var manufacturerName: String?
    public var modelNumber: String?
    public var serialNumber: String?
    public var equipmentType: EquipmentType?
    public var locationLabel: String?
    public var nameplate: NameplateCoding
    public var confirmedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), nickname: String? = nil, manufacturerName: String? = nil, modelNumber: String? = nil,
                serialNumber: String? = nil, equipmentType: EquipmentType? = nil, locationLabel: String? = nil,
                nameplate: Nameplate = [:], confirmedAt: Date? = nil, createdAt: Date = .now, updatedAt: Date = .now) {
        self.id = id
        self.nickname = nickname
        self.manufacturerName = manufacturerName
        self.modelNumber = modelNumber
        self.serialNumber = serialNumber
        self.equipmentType = equipmentType
        self.locationLabel = locationLabel
        self.nameplate = NameplateCoding(nameplate)
        self.confirmedAt = confirmedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case id, nickname, nameplate
        case manufacturerName = "manufacturer_name", modelNumber = "model_number", serialNumber = "serial_number"
        case equipmentType = "equipment_type", locationLabel = "location_label", confirmedAt = "confirmed_at"
        case createdAt = "created_at", updatedAt = "updated_at"
    }

    public var displayName: String {
        if let nickname, !nickname.isEmpty { return nickname }
        let parts = [manufacturerName, modelNumber].compactMap { $0 }.filter { !$0.isEmpty }
        return parts.isEmpty ? (equipmentType?.label ?? "Equipment") : parts.joined(separator: " ")
    }
}

/// Server review of a scan (`NameplateScanReview`).
public struct NameplateScanReview: Decodable, Sendable, Equatable {
    public var fields: NameplateCoding
    public var matchedManufacturerId: UUID?
    public var matchedEquipmentModelId: UUID?
    public var warnings: [String]

    enum CodingKeys: String, CodingKey {
        case fields, warnings
        case matchedManufacturerId = "matched_manufacturer_id", matchedEquipmentModelId = "matched_equipment_model_id"
    }

    public init(fields: Nameplate, matchedManufacturerId: UUID? = nil, matchedEquipmentModelId: UUID? = nil, warnings: [String]) {
        self.fields = NameplateCoding(fields)
        self.matchedManufacturerId = matchedManufacturerId
        self.matchedEquipmentModelId = matchedEquipmentModelId
        self.warnings = warnings
    }
}

extension JSONDecoder {
    /// Decoder for payloads whose types declare explicit snake_case coding keys (equipment,
    /// diagnostics). Keys are NOT converted, so dictionary keys such as nameplate field names survive.
    public static var hvacMindExplicit: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let c = try decoder.singleValueContainer()
            let raw = try c.decode(String.self)
            guard let date = parseServerDate(raw) else {
                throw DecodingError.dataCorruptedError(in: c, debugDescription: "Bad date: \(raw)")
            }
            return date
        }
        return d
    }
}

extension JSONEncoder {
    public static var hvacMindExplicit: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.sortedKeys]
        return e
    }
}
