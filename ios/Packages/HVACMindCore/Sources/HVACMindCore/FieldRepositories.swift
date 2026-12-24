import Foundation

/// Equipment library storage. `Remote` uses the backend (signed in); `Local` keeps a JSON file
/// on the device for the offline prototype. Both behave the same for the UI.
public protocol EquipmentRepository: Sendable {
    var isLocal: Bool { get }
    func list() async throws -> [EquipmentItem]
    func save(_ item: EquipmentItem, isNew: Bool, confirmed: Bool, source: FieldSource) async throws -> EquipmentItem
    func delete(id: UUID) async throws
    func review(lines: [String], fields: Nameplate) async throws -> NameplateScanReview
}

public protocol DiagnosticsRepository: Sendable {
    var isLocal: Bool { get }
    func list() async throws -> [DiagnosticSession]
    func get(id: UUID) async throws -> DiagnosticSession
    func create(_ draft: DiagnosticSession) async throws -> DiagnosticSession
    func addStep(sessionID: UUID, kind: StepKind, description: String, purpose: String?, findingStatus: FindingStatus?) async throws
    func updateStep(sessionID: UUID, stepID: UUID, result: String?, findingStatus: FindingStatus?) async throws
    func addMeasurement(sessionID: UUID, _ m: Measurement) async throws
    func setStatus(sessionID: UUID, _ status: SessionStatus) async throws
    func resolve(sessionID: UUID, finalRepair: String, outcome: RepairOutcome, share: Bool) async throws
}

public struct RemoteEquipmentRepository: EquipmentRepository {
    let api: HVACMindAPI
    public init(api: HVACMindAPI) { self.api = api }
    public var isLocal: Bool { false }
    public func list() async throws -> [EquipmentItem] { try await api.listEquipment() }
    public func save(_ item: EquipmentItem, isNew: Bool, confirmed: Bool, source: FieldSource) async throws -> EquipmentItem {
        try await api.saveEquipment(item, isNew: isNew, confirmed: confirmed, source: source)
    }
    public func delete(id: UUID) async throws { try await api.deleteEquipment(id: id) }
    public func review(lines: [String], fields: Nameplate) async throws -> NameplateScanReview { try await api.reviewScan(lines: lines, fields: fields) }
}

public struct RemoteDiagnosticsRepository: DiagnosticsRepository {
    let api: HVACMindAPI
    public init(api: HVACMindAPI) { self.api = api }
    public var isLocal: Bool { false }
    public func list() async throws -> [DiagnosticSession] { try await api.listSessions() }
    public func get(id: UUID) async throws -> DiagnosticSession { try await api.session(id: id) }
    public func create(_ draft: DiagnosticSession) async throws -> DiagnosticSession { try await api.createSession(draft) }
    public func addStep(sessionID: UUID, kind: StepKind, description: String, purpose: String?, findingStatus: FindingStatus?) async throws {
        try await api.addStep(sessionID: sessionID, kind: kind, description: description, purpose: purpose, findingStatus: findingStatus)
    }
    public func updateStep(sessionID: UUID, stepID: UUID, result: String?, findingStatus: FindingStatus?) async throws {
        try await api.updateStep(sessionID: sessionID, stepID: stepID, result: result, findingStatus: findingStatus)
    }
    public func addMeasurement(sessionID: UUID, _ m: Measurement) async throws { try await api.addMeasurement(sessionID: sessionID, m) }
    public func setStatus(sessionID: UUID, _ status: SessionStatus) async throws { try await api.setSessionStatus(sessionID: sessionID, status) }
    public func resolve(sessionID: UUID, finalRepair: String, outcome: RepairOutcome, share: Bool) async throws {
        if share { try await api.setShareRepairsConsent(true) }
        try await api.resolveSession(sessionID: sessionID, finalRepair: finalRepair, outcome: outcome, share: share)
    }
}

public struct FieldStoreError: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// JSON-file store for the offline prototype. One file per kind, written atomically with
/// complete file protection on iOS.
public actor LocalFieldStore {
    struct Snapshot: Codable, Sendable { var equipment: [EquipmentItem] = []; var sessions: [DiagnosticSession] = [] }
    private let fileURL: URL
    private var cache: Snapshot?

    public init(fileURL: URL) { self.fileURL = fileURL }

    public static func defaultURL() -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("field-data.json")
    }

    func load() -> Snapshot {
        if let cache { return cache }
        let s = (try? Data(contentsOf: fileURL)).flatMap { try? JSONDecoder.hvacMindExplicit.decode(Snapshot.self, from: $0) } ?? Snapshot()
        cache = s
        return s
    }

    func write(_ s: Snapshot) throws {
        cache = s
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var options: Data.WritingOptions = [.atomic]
        #if os(iOS)
        options.insert(.completeFileProtection)
        #endif
        try JSONEncoder.hvacMindExplicit.encode(s).write(to: fileURL, options: options)
    }

    func mutate<T: Sendable>(_ body: @Sendable (inout Snapshot) throws -> T) throws -> T {
        var s = load()
        let out = try body(&s)
        try write(s)
        return out
    }
}

public struct LocalEquipmentRepository: EquipmentRepository {
    let store: LocalFieldStore
    public init(store: LocalFieldStore) { self.store = store }
    public var isLocal: Bool { true }

    public func list() async throws -> [EquipmentItem] {
        await store.load().equipment.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func save(_ item: EquipmentItem, isNew: Bool, confirmed: Bool, source: FieldSource) async throws -> EquipmentItem {
        try await store.mutate { s in
            var saved = item
            saved.updatedAt = .now
            if confirmed { saved.confirmedAt = .now }
            if let i = s.equipment.firstIndex(where: { $0.id == item.id }) { s.equipment[i] = saved } else { s.equipment.append(saved) }
            return saved
        }
    }

    public func delete(id: UUID) async throws {
        try await store.mutate { s in s.equipment.removeAll { $0.id == id } }
    }

    /// Offline review: the same checks the server makes, minus the catalogue lookup.
    public func review(lines: [String], fields: Nameplate) async throws -> NameplateScanReview {
        var warnings: [String] = []
        if fields[.modelNumber] == nil { warnings.append("No model number was read. Enter it from the nameplate.") }
        else { warnings.append("Offline: the model number was not checked against the HVACMind catalogue.") }
        if fields[.serialNumber] != nil { warnings.append("Serial number date decoding is not available yet. Check the manufacture date on the plate or with the manufacturer.") }
        let unsure = NameplateFieldKey.allCases.filter { fields[$0]?.needsCheck == true }
        if !unsure.isEmpty { warnings.append("Check these against the plate, the scan was unsure: \(unsure.map { $0.label.lowercased() }.joined(separator: ", ")).") }
        return NameplateScanReview(fields: fields, warnings: warnings)
    }
}

public struct LocalDiagnosticsRepository: DiagnosticsRepository {
    let store: LocalFieldStore
    public init(store: LocalFieldStore) { self.store = store }
    public var isLocal: Bool { true }

    public func list() async throws -> [DiagnosticSession] {
        await store.load().sessions.sorted { $0.updatedAt > $1.updatedAt }
    }

    public func get(id: UUID) async throws -> DiagnosticSession {
        guard let s = await store.load().sessions.first(where: { $0.id == id }) else { throw FieldStoreError("Diagnostic session not found.") }
        return s
    }

    public func create(_ draft: DiagnosticSession) async throws -> DiagnosticSession {
        try await store.mutate { s in
            var d = draft
            d.status = .open
            d.steps = d.steps ?? []
            d.measurements = d.measurements ?? []
            s.sessions.append(d)
            return d
        }
    }

    private func change(_ id: UUID, requireOpen: Bool = true, _ body: @escaping @Sendable (inout DiagnosticSession) throws -> Void) async throws {
        try await store.mutate { s in
            guard let i = s.sessions.firstIndex(where: { $0.id == id }) else { throw FieldStoreError("Diagnostic session not found.") }
            if requireOpen && s.sessions[i].status != .open { throw FieldStoreError("This session is not open.") }
            try body(&s.sessions[i])
            s.sessions[i].updatedAt = .now
        }
    }

    public func addStep(sessionID: UUID, kind: StepKind, description: String, purpose: String?, findingStatus: FindingStatus?) async throws {
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw FieldStoreError("Describe the step.") }
        try await change(sessionID) { d in
            let next = (d.steps ?? []).map(\.stepIndex).max().map { $0 + 1 } ?? 0
            d.steps = (d.steps ?? []) + [DiagnosticStep(stepIndex: next, kind: kind, description: text, purpose: purpose, findingStatus: findingStatus)]
        }
    }

    public func updateStep(sessionID: UUID, stepID: UUID, result: String?, findingStatus: FindingStatus?) async throws {
        try await change(sessionID) { d in
            guard let i = d.steps?.firstIndex(where: { $0.id == stepID }) else { throw FieldStoreError("Step not found.") }
            d.steps?[i].result = result
            d.steps?[i].findingStatus = findingStatus
        }
    }

    public func addMeasurement(sessionID: UUID, _ m: Measurement) async throws {
        if let problem = m.measurementType.validate(value: m.value, unit: m.unit) { throw FieldStoreError(problem) }
        try await change(sessionID) { d in d.measurements = (d.measurements ?? []) + [m] }
    }

    public func setStatus(sessionID: UUID, _ status: SessionStatus) async throws {
        try await change(sessionID, requireOpen: false) { d in
            let allowed = (d.status == .open && status == .abandoned) || (d.status == .abandoned && status == .open)
            guard allowed else { throw FieldStoreError("A \(d.status.rawValue) session can't become \(status.rawValue).") }
            d.status = status
        }
    }

    /// Offline sessions are never shared: sharing needs an account and the server's reviewer queue.
    public func resolve(sessionID: UUID, finalRepair: String, outcome: RepairOutcome, share: Bool) async throws {
        let text = finalRepair.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw FieldStoreError("Describe what fixed it (or what was done).") }
        if share { throw FieldStoreError("Sign in to share repair outcomes.") }
        try await change(sessionID) { d in
            d.status = .resolved
            d.finalRepair = text
            d.repairOutcome = outcome
            d.resolvedAt = .now
        }
    }
}
