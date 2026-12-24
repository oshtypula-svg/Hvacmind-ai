import Foundation

/// AI operating modes. Raw values match the backend contract (`AIMode` in backend/src/contracts/api.ts).
public enum AIMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case ask, diagnostic, research, learning, engineering

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ask: "Ask"
        case .diagnostic: "Diagnose"
        case .research: "Research"
        case .learning: "Learn"
        case .engineering: "Engineering"
        }
    }

    public var symbolName: String {
        switch self {
        case .ask: "bubble.left.and.text.bubble.right"
        case .diagnostic: "stethoscope"
        case .research: "doc.text.magnifyingglass"
        case .learning: "graduationcap"
        case .engineering: "function"
        }
    }

    /// Modes that are fully available in the current build. Engineering mode depends on the
    /// deterministic calculation engine (Phase 5) and must not be offered as if it worked.
    public var isAvailable: Bool { self != .engineering }
}

public enum UnitSystem: String, Codable, CaseIterable, Sendable, Identifiable {
    case imperial, metric
    public var id: String { rawValue }
    public var displayName: String { self == .imperial ? "Imperial (°F, psig, CFM)" : "Metric (°C, kPa, L/s)" }
}

public enum MessageRole: String, Codable, Sendable { case user, assistant }

public enum MessageStatus: String, Codable, Sendable { case streaming, complete, stopped, error }

public enum FinishReason: String, Codable, Sendable { case stop, length, cancelled, error, contentFilter = "content_filter" }

public enum AttachmentKind: String, Codable, Sendable { case image, pdf }

/// A source reference. Only ever created from documents the backend actually retrieved.
public struct Citation: Codable, Hashable, Sendable {
    public var ordinal: Int
    public var manufacturer: String?
    public var documentTitle: String
    public var documentRevision: String?
    public var pageNumber: Int?
    public var sectionTitle: String?
    public var sourceURL: URL?

    public init(ordinal: Int, manufacturer: String?, documentTitle: String, documentRevision: String?,
                pageNumber: Int?, sectionTitle: String?, sourceURL: URL?) {
        self.ordinal = ordinal
        self.manufacturer = manufacturer
        self.documentTitle = documentTitle
        self.documentRevision = documentRevision
        self.pageNumber = pageNumber
        self.sectionTitle = sectionTitle
        self.sourceURL = sourceURL
    }

    enum CodingKeys: String, CodingKey {
        case ordinal, manufacturer
        case documentTitle = "document_title"
        case documentRevision = "document_revision"
        case pageNumber = "page_number"
        case sectionTitle = "section_title"
        case sourceURL = "source_url"
    }

    /// One-line reference for the Sources list, e.g. `TEST Co · "Service Manual" · Rev C · p. 14 · Defrost`.
    public var referenceLine: String {
        var parts: [String] = []
        if let manufacturer, !manufacturer.isEmpty { parts.append(manufacturer) }
        parts.append("\u{201C}\(documentTitle)\u{201D}")
        if let documentRevision, !documentRevision.isEmpty { parts.append(documentRevision) }
        if let pageNumber { parts.append("p. \(pageNumber)") }
        if let sectionTitle, !sectionTitle.isEmpty { parts.append(sectionTitle) }
        return parts.joined(separator: " · ")
    }

    /// Adds or replaces by ordinal and keeps the list ordered, so a repeated event can't duplicate a source.
    public static func merging(_ citation: Citation, into list: [Citation]) -> [Citation] {
        (list.filter { $0.ordinal != citation.ordinal } + [citation]).sorted { $0.ordinal < $1.ordinal }
    }
}
