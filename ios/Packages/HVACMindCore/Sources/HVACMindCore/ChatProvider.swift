import Foundation

/// One turn of conversation history sent to a provider.
public struct ChatTurn: Sendable, Equatable {
    public var role: MessageRole
    public var text: String
    public var attachments: [AttachmentDescriptor]

    public init(role: MessageRole, text: String, attachments: [AttachmentDescriptor] = []) {
        self.role = role
        self.text = text
        self.attachments = attachments
    }
}

/// Metadata about an attachment that a provider needs. Bytes are loaded by the provider
/// implementation from `fileURL` (local) or uploaded separately (remote).
public struct AttachmentDescriptor: Sendable, Equatable {
    public var id: UUID
    public var kind: AttachmentKind
    public var mimeType: String
    public var byteSize: Int
    public var fileURL: URL?

    public init(id: UUID, kind: AttachmentKind, mimeType: String, byteSize: Int, fileURL: URL?) {
        self.id = id
        self.kind = kind
        self.mimeType = mimeType
        self.byteSize = byteSize
        self.fileURL = fileURL
    }
}

/// What the user did to trigger a reply. The backend keeps its own copy of the history, so the
/// remote provider sends only the newest user message plus this intent.
public enum ChatIntent: Sendable, Equatable {
    case send
    case regenerate
    case edit(replacing: UUID)
}

public struct ChatRequest: Sendable {
    public var conversationID: UUID
    public var turns: [ChatTurn]
    public var mode: AIMode
    public var research: Bool
    public var unitSystem: UnitSystem
    /// Id of the newest user message; the backend uses it as the idempotency key.
    public var userMessageID: UUID?
    public var intent: ChatIntent
    /// Diagnostic session and equipment linked to this conversation (Phase 4); the server adds their context.
    public var diagnosticSessionID: UUID?
    public var equipmentID: UUID?

    public init(conversationID: UUID, turns: [ChatTurn], mode: AIMode, research: Bool, unitSystem: UnitSystem,
                userMessageID: UUID? = nil, intent: ChatIntent = .send, diagnosticSessionID: UUID? = nil, equipmentID: UUID? = nil) {
        self.diagnosticSessionID = diagnosticSessionID
        self.equipmentID = equipmentID
        self.conversationID = conversationID
        self.turns = turns
        self.mode = mode
        self.research = research
        self.unitSystem = unitSystem
        self.userMessageID = userMessageID
        self.intent = intent
    }
}

/// Events streamed back to the UI. Mirrors `ChatStreamEvent` in the backend contract.
public enum ChatStreamEvent: Sendable, Equatable {
    case meta(provider: String, model: String, isMock: Bool, mode: AIMode)
    case delta(String)
    case citation(Citation)
    case modeSuggestion(AIMode, reason: String)
    case usage(inputTokens: Int, outputTokens: Int)
    case done(FinishReason)
}

public struct ChatProviderError: Error, Equatable, Sendable, LocalizedError {
    public var code: String
    public var message: String
    public var retryable: Bool

    public init(code: String, message: String, retryable: Bool) {
        self.code = code
        self.message = message
        self.retryable = retryable
    }

    public var errorDescription: String? { message }
}

/// The app talks to AI only through this protocol. Phase 1 ships `MockChatProvider`;
/// Phase 2 adds `RemoteChatProvider`, which calls the HVACMind backend (never a vendor API directly,
/// so no provider keys ever exist on the device).
public protocol ChatStreamingProvider: Sendable {
    var displayName: String { get }
    var isMock: Bool { get }
    /// Must finish promptly with `.done(.cancelled)` or by throwing `CancellationError`
    /// when the consuming task is cancelled.
    func stream(_ request: ChatRequest) -> AsyncThrowingStream<ChatStreamEvent, Error>
}
