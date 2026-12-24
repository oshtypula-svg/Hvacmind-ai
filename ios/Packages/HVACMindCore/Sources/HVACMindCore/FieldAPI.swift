import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

/// Phase 4 REST calls: attachments, equipment, diagnostics, preferences.
extension HVACMindAPI {
    // MARK: Attachments (create → PUT to signed URL → complete)

    public func uploadAttachment(_ a: AttachmentDescriptor) async throws -> UUID {
        guard let url = a.fileURL, let data = try? Data(contentsOf: url) else {
            throw ChatProviderError(code: "attachment_missing", message: "An attachment could not be read from the device.", retryable: false)
        }
        let mime = a.mimeType == "image/heic" ? "image/jpeg" : a.mimeType
        struct Create: Encodable { let kind: String; let mime_type: String; let byte_size: Int; let sha256: String }
        struct Created: Decodable { let attachment_id: UUID; let upload_url: String }
        let created = try JSONDecoder().decode(Created.self, from: try await send("POST", "v1/attachments",
            json: try JSONEncoder().encode(Create(kind: a.kind.rawValue, mime_type: mime, byte_size: data.count, sha256: Self.sha256Hex(data)))))
        guard let uploadURL = URL(string: created.upload_url) else { throw ChatProviderError(code: "internal", message: "Upload failed.", retryable: true) }
        var put = URLRequest(url: uploadURL)
        put.httpMethod = "PUT"
        put.timeoutInterval = 120
        put.setValue(mime, forHTTPHeaderField: "Content-Type")
        put.httpBody = data
        let (_, response) = try await http.data(for: put)
        guard (200..<300).contains(response.statusCode) else {
            throw ChatProviderError(code: "upload_failed", message: "The attachment upload failed. Try again.", retryable: true)
        }
        _ = try await send("POST", "v1/attachments/\(created.attachment_id.uuidString.lowercased())/complete", json: nil)
        return created.attachment_id
    }

    public static func sha256Hex(_ data: Data) -> String {
        #if canImport(CryptoKit)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #else
        fatalError("SHA-256 needs CryptoKit")
        #endif
    }

    // MARK: Equipment

    public func listEquipment() async throws -> [EquipmentItem] {
        struct Page: Decodable { var items: [EquipmentItem] }
        return try JSONDecoder.hvacMindExplicit.decode(Page.self, from: try await send("GET", "v1/equipment", json: nil)).items
    }

    public func saveEquipment(_ item: EquipmentItem, isNew: Bool, confirmed: Bool, source: FieldSource) async throws -> EquipmentItem {
        struct Body: Encodable {
            let id: UUID?; let nickname: String?; let manufacturer_name: String?; let model_number: String?; let serial_number: String?
            let equipment_type: String?; let location_label: String?; let nameplate: NameplateCoding; let confirmed: Bool; let source: String
        }
        let body = Body(id: isNew ? item.id : nil, nickname: item.nickname, manufacturer_name: item.manufacturerName, model_number: item.modelNumber,
                        serial_number: item.serialNumber, equipment_type: item.equipmentType?.rawValue, location_label: item.locationLabel,
                        nameplate: item.nameplate, confirmed: confirmed, source: source.rawValue)
        let path = isNew ? "v1/equipment" : "v1/equipment/\(item.id.uuidString.lowercased())"
        let data = try await send(isNew ? "POST" : "PATCH", path, json: try JSONEncoder.hvacMindExplicit.encode(body))
        return try JSONDecoder.hvacMindExplicit.decode(EquipmentItem.self, from: data)
    }

    public func deleteEquipment(id: UUID) async throws {
        _ = try await send("DELETE", "v1/equipment/\(id.uuidString.lowercased())", json: nil, allowNotFound: true)
    }

    public func reviewScan(lines: [String], fields: Nameplate) async throws -> NameplateScanReview {
        struct Body: Encodable { let raw_text_lines: [String]; let fields: NameplateCoding }
        let data = try await send("POST", "v1/equipment/scan-results", json: try JSONEncoder.hvacMindExplicit.encode(Body(raw_text_lines: lines, fields: NameplateCoding(fields))))
        return try JSONDecoder.hvacMindExplicit.decode(NameplateScanReview.self, from: data)
    }

    // MARK: Diagnostics

    public func listSessions() async throws -> [DiagnosticSession] {
        struct Page: Decodable { var items: [DiagnosticSession] }
        return try JSONDecoder.hvacMindExplicit.decode(Page.self, from: try await send("GET", "v1/diagnostics", json: nil)).items
    }

    public func session(id: UUID) async throws -> DiagnosticSession {
        try JSONDecoder.hvacMindExplicit.decode(DiagnosticSession.self, from: try await send("GET", "v1/diagnostics/\(id.uuidString.lowercased())", json: nil))
    }

    public func createSession(_ d: DiagnosticSession) async throws -> DiagnosticSession {
        struct Body: Encodable {
            let id: UUID; let user_equipment_id: UUID?; let equipment_type: String?; let manufacturer_name: String?; let model_number: String?
            let reported_symptoms: [String]; let fault_codes: [String]
        }
        let data = try await send("POST", "v1/diagnostics", json: try JSONEncoder().encode(Body(
            id: d.id, user_equipment_id: d.userEquipmentId, equipment_type: d.equipmentType, manufacturer_name: d.manufacturerName,
            model_number: d.modelNumber, reported_symptoms: d.reportedSymptoms, fault_codes: d.faultCodes)))
        return try JSONDecoder.hvacMindExplicit.decode(DiagnosticSession.self, from: data)
    }

    public func addStep(sessionID: UUID, kind: StepKind, description: String, purpose: String?, findingStatus: FindingStatus?) async throws {
        struct Body: Encodable { let kind: String; let description: String; let purpose: String?; let finding_status: String? }
        _ = try await send("POST", "v1/diagnostics/\(sessionID.uuidString.lowercased())/steps", json: try JSONEncoder().encode(
            Body(kind: kind.rawValue, description: description, purpose: purpose, finding_status: findingStatus?.rawValue)))
    }

    public func updateStep(sessionID: UUID, stepID: UUID, result: String?, findingStatus: FindingStatus?) async throws {
        var body: [String: Any] = [:]
        body["result"] = result ?? NSNull()
        body["finding_status"] = findingStatus?.rawValue ?? NSNull()
        _ = try await send("PATCH", "v1/diagnostics/\(sessionID.uuidString.lowercased())/steps/\(stepID.uuidString.lowercased())", body: body)
    }

    public func addMeasurement(sessionID: UUID, _ m: Measurement) async throws {
        struct Body: Encodable { let measurement_type: String; let value: Double; let unit: String; let measurement_point: String?; let notes: String? }
        _ = try await send("POST", "v1/diagnostics/\(sessionID.uuidString.lowercased())/measurements", json: try JSONEncoder().encode(
            Body(measurement_type: m.measurementType.rawValue, value: m.value, unit: m.unit, measurement_point: m.measurementPoint, notes: m.notes)))
    }

    public func setSessionStatus(sessionID: UUID, _ status: SessionStatus) async throws {
        _ = try await send("PATCH", "v1/diagnostics/\(sessionID.uuidString.lowercased())", body: ["status": status.rawValue])
    }

    public func resolveSession(sessionID: UUID, finalRepair: String, outcome: RepairOutcome, share: Bool) async throws {
        _ = try await send("POST", "v1/diagnostics/\(sessionID.uuidString.lowercased())/resolve",
                           body: ["final_repair": finalRepair, "repair_outcome": outcome.rawValue, "share_as_repair_case": share])
    }

    // MARK: Preferences

    public func setShareRepairsConsent(_ on: Bool) async throws {
        _ = try await send("PATCH", "v1/preferences", body: ["consent_share_repairs": on])
    }

    public func shareRepairsConsent() async throws -> Bool {
        struct P: Decodable { let consent_share_repairs: Bool }
        return try JSONDecoder().decode(P.self, from: try await send("GET", "v1/preferences", json: nil)).consent_share_repairs
    }
}
