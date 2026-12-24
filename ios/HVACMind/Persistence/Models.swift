import Foundation
import SwiftData
import HVACMindCore

// Local persistence (SwiftData). Phase 2 adds sync with the backend; ids are UUIDs created on
// device so they can be reused as server ids (see API_CONTRACTS: client-generated conversation ids).

@Model
final class ConversationRecord {
    @Attribute(.unique) var id: UUID
    var title: String
    var modeRaw: String
    var isSaved: Bool
    var createdAt: Date
    var updatedAt: Date
    /// Diagnostic session / equipment linked to this conversation (Phase 4). Optional, so stores migrate automatically.
    var diagnosticSessionID: UUID?
    var equipmentID: UUID?
    @Relationship(deleteRule: .cascade, inverse: \MessageRecord.conversation)
    var messages: [MessageRecord] = []

    init(id: UUID = UUID(), title: String = "New conversation", mode: AIMode = .ask, isSaved: Bool = false, now: Date = .now) {
        self.id = id
        self.title = title
        self.modeRaw = mode.rawValue
        self.isSaved = isSaved
        self.createdAt = now
        self.updatedAt = now
    }

    var mode: AIMode {
        get { AIMode(rawValue: modeRaw) ?? .ask }
        set { modeRaw = newValue.rawValue }
    }

    /// Messages in display order.
    var orderedMessages: [MessageRecord] {
        messages.sorted { ($0.createdAt, $0.sequence) < ($1.createdAt, $1.sequence) }
    }
}

@Model
final class MessageRecord {
    @Attribute(.unique) var id: UUID
    var roleRaw: String
    var content: String
    var statusRaw: String
    var createdAt: Date
    /// Tie-breaker for messages created within the same instant.
    var sequence: Int
    var isMock: Bool
    var modeRaw: String?
    /// -1 negative, 0 none, 1 positive
    var feedback: Int
    var errorMessage: String?
    var replacesMessageID: UUID?
    /// JSON-encoded `[Citation]` (Phase 3). Optional, so existing stores migrate without a schema step.
    var citationsData: Data?
    var conversation: ConversationRecord?
    @Relationship(deleteRule: .cascade, inverse: \AttachmentRecord.message)
    var attachments: [AttachmentRecord] = []

    init(id: UUID = UUID(), role: MessageRole, content: String, status: MessageStatus = .complete,
         sequence: Int, isMock: Bool = false, mode: AIMode? = nil, now: Date = .now) {
        self.id = id
        self.roleRaw = role.rawValue
        self.content = content
        self.statusRaw = status.rawValue
        self.createdAt = now
        self.sequence = sequence
        self.isMock = isMock
        self.modeRaw = mode?.rawValue
        self.feedback = 0
    }

    var role: MessageRole { MessageRole(rawValue: roleRaw) ?? .user }

    var status: MessageStatus {
        get { MessageStatus(rawValue: statusRaw) ?? .complete }
        set { statusRaw = newValue.rawValue }
    }

    /// Sources the backend attached to this reply. Only documents it actually retrieved.
    var citations: [Citation] {
        get { citationsData.flatMap { try? JSONDecoder().decode([Citation].self, from: $0) } ?? [] }
        set { citationsData = newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue) }
    }
}

@Model
final class AttachmentRecord {
    @Attribute(.unique) var id: UUID
    var kindRaw: String
    var mimeType: String
    var byteSize: Int
    /// File name inside the app's private attachments directory (never an absolute path,
    /// because the container path changes between installs).
    var fileName: String
    var displayName: String
    var pixelWidth: Int?
    var pixelHeight: Int?
    var pageCount: Int?
    var createdAt: Date
    var message: MessageRecord?

    init(id: UUID, kind: AttachmentKind, mimeType: String, byteSize: Int, fileName: String, displayName: String,
         pixelWidth: Int? = nil, pixelHeight: Int? = nil, pageCount: Int? = nil) {
        self.id = id
        self.kindRaw = kind.rawValue
        self.mimeType = mimeType
        self.byteSize = byteSize
        self.fileName = fileName
        self.displayName = displayName
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.pageCount = pageCount
        self.createdAt = .now
    }

    var kind: AttachmentKind { AttachmentKind(rawValue: kindRaw) ?? .image }
}

enum PersistenceSchema {
    static let models: [any PersistentModel.Type] = [ConversationRecord.self, MessageRecord.self, AttachmentRecord.self]

    static func makeContainer(inMemory: Bool = false) throws -> ModelContainer {
        let schema = Schema(models)
        let config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        return try ModelContainer(for: schema, configurations: [config])
    }
}
