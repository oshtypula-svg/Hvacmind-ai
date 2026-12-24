import Foundation

/// Streams replies from the HVACMind backend (`POST /v1/chat/stream`, Server-Sent Events).
/// The device never talks to an AI vendor and never holds a vendor key.
public struct RemoteChatProvider: ChatStreamingProvider {
    public let displayName = "HVACMind AI"
    public let isMock = false

    private let baseURL: URL
    private let http: any HTTPClient
    private let accessToken: @Sendable () async throws -> String

    public init(baseURL: URL, http: any HTTPClient, accessToken: @escaping @Sendable () async throws -> String) {
        self.baseURL = baseURL
        self.http = http
        self.accessToken = accessToken
    }

    /// Wire body of `ChatStreamRequest` (docs/API_CONTRACTS.md).
    public struct Body: Encodable, Equatable, Sendable {
        public var conversationId: UUID
        public var clientMessageId: UUID
        public var content: String
        public var mode: String?
        public var research: Bool
        public var unitSystem: String
        public var regenerate: Bool?
        public var replacesMessageId: UUID?
        public var attachmentIds: [UUID]?
        public var diagnosticSessionId: UUID?
        public var userEquipmentId: UUID?

        enum CodingKeys: String, CodingKey {
            case conversationId = "conversation_id", clientMessageId = "client_message_id", content, mode, research
            case unitSystem = "unit_system", regenerate, replacesMessageId = "replaces_message_id"
            case attachmentIds = "attachment_ids", diagnosticSessionId = "diagnostic_session_id", userEquipmentId = "user_equipment_id"
        }
    }

    public static func body(for request: ChatRequest) throws -> Body {
        guard let lastUser = request.turns.last(where: { $0.role == .user }) else {
            throw ChatProviderError(code: "validation_failed", message: "There is no message to answer.", retryable: false)
        }
        var body = Body(conversationId: request.conversationID, clientMessageId: request.userMessageID ?? UUID(),
                        content: lastUser.text, mode: request.mode.rawValue, research: request.research,
                        unitSystem: request.unitSystem.rawValue, regenerate: nil, replacesMessageId: nil,
                        attachmentIds: nil, diagnosticSessionId: request.diagnosticSessionID, userEquipmentId: request.equipmentID)
        switch request.intent {
        case .send: break
        case .regenerate: body.regenerate = true
        case .edit(let replaced): body.replacesMessageId = replaced
        }
        return body
    }

    public func stream(_ request: ChatRequest) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        let baseURL = self.baseURL
        let http = self.http
        let accessToken = self.accessToken
        let url = baseURL.appendingPathComponent("v1/chat/stream")
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var body = try Self.body(for: request)
                    // Photos and PDFs on a new message are uploaded first (regenerate reuses the server's copies).
                    if request.intent != .regenerate, let lastUser = request.turns.last(where: { $0.role == .user }), !lastUser.attachments.isEmpty {
                        let api = HVACMindAPI(baseURL: baseURL, http: http, accessToken: accessToken)
                        var ids: [UUID] = []
                        for a in lastUser.attachments { ids.append(try await api.uploadAttachment(a)) }
                        body.attachmentIds = ids
                    }
                    let token = try await accessToken()
                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
                    req.timeoutInterval = 180
                    req.httpBody = try JSONEncoder().encode(body)

                    let (response, lines) = try await http.lines(for: req)
                    guard response.statusCode == 200 else {
                        var raw = ""
                        for try await line in lines where raw.utf8.count < 65_536 { raw += line }
                        throw apiError(from: Data(raw.utf8), status: response.statusCode)
                    }
                    var parser = SSEParser()
                    var sawDone = false
                    for try await line in lines {
                        for frame in parser.push(line) {
                            guard let event = try SSEParser.decode(frame) else { continue }
                            if case .done = event { sawDone = true }
                            continuation.yield(event)
                        }
                    }
                    if !sawDone && !Task.isCancelled {
                        throw ChatProviderError(code: "connection_lost", message: "The connection was interrupted. Tap regenerate to try again.", retryable: true)
                    }
                    continuation.finish()
                } catch {
                    if Task.isCancelled { continuation.finish(throwing: CancellationError()) }
                    else { continuation.finish(throwing: error) }
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

// MARK: - Conversation API (sync)

public struct RemoteConversation: Decodable, Sendable, Equatable {
    public var id: UUID
    public var title: String
    public var mode: String
    public var isSaved: Bool
    public var lastMessageAt: Date
    public var createdAt: Date
}

public struct RemoteMessage: Decodable, Sendable, Equatable {
    public var id: UUID
    public var role: String
    public var content: String
    public var status: String
    public var mode: String?
    public var createdAt: Date
    /// Present on assistant messages that cited retrieved documents (Phase 3). Optional so older servers decode.
    public var citations: [RemoteCitation]?
}

/// Citation as returned by the REST API. Decoded with `JSONDecoder.hvacMindAPI` (snake_case → camelCase),
/// so its property names differ from `Citation`'s explicit coding keys; `citation` converts it.
public struct RemoteCitation: Decodable, Sendable, Equatable {
    public var ordinal: Int
    public var manufacturer: String?
    public var documentTitle: String
    public var documentRevision: String?
    public var pageNumber: Int?
    public var sectionTitle: String?
    public var sourceUrl: String?

    public var citation: Citation {
        Citation(ordinal: ordinal, manufacturer: manufacturer, documentTitle: documentTitle, documentRevision: documentRevision,
                 pageNumber: pageNumber, sectionTitle: sectionTitle, sourceURL: sourceUrl.flatMap(URL.init(string:)))
    }
}

public struct RemoteConversationDetail: Decodable, Sendable {
    public var id: UUID
    public var title: String
    public var mode: String
    public var isSaved: Bool
    public var lastMessageAt: Date
    public var createdAt: Date
    public var messages: [RemoteMessage]
}

/// REST calls for conversation sync. All requests carry the user's access token.
public struct HVACMindAPI: Sendable {
    let baseURL: URL
    let http: any HTTPClient
    let accessToken: @Sendable () async throws -> String

    public init(baseURL: URL, http: any HTTPClient, accessToken: @escaping @Sendable () async throws -> String) {
        self.baseURL = baseURL
        self.http = http
        self.accessToken = accessToken
    }

    public func listConversations(limit: Int = 100) async throws -> [RemoteConversation] {
        struct Page: Decodable { var items: [RemoteConversation] }
        let data = try await send("GET", "v1/conversations", query: [URLQueryItem(name: "limit", value: String(limit))])
        return try JSONDecoder.hvacMindAPI.decode(Page.self, from: data).items
    }

    public func conversation(id: UUID) async throws -> RemoteConversationDetail {
        let data = try await send("GET", "v1/conversations/\(id.uuidString.lowercased())")
        return try JSONDecoder.hvacMindAPI.decode(RemoteConversationDetail.self, from: data)
    }

    public func updateConversation(id: UUID, title: String? = nil, isSaved: Bool? = nil) async throws {
        var body: [String: Any] = [:]
        if let title { body["title"] = title }
        if let isSaved { body["is_saved"] = isSaved }
        _ = try await send("PATCH", "v1/conversations/\(id.uuidString.lowercased())", body: body, allowNotFound: true)
    }

    public func deleteConversation(id: UUID) async throws {
        _ = try await send("DELETE", "v1/conversations/\(id.uuidString.lowercased())", allowNotFound: true)
    }

    func send(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil, allowNotFound: Bool = false) async throws -> Data {
        try await send(method, path, query: query, json: try body.map { try JSONSerialization.data(withJSONObject: $0) }, allowNotFound: allowNotFound)
    }

    func send(_ method: String, _ path: String, query: [URLQueryItem] = [], json: Data?, allowNotFound: Bool = false) async throws -> Data {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        let token = try await accessToken()
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = json
        }
        let (data, response) = try await http.data(for: req)
        if allowNotFound && response.statusCode == 404 { return Data() }
        guard (200..<300).contains(response.statusCode) else { throw apiError(from: data, status: response.statusCode) }
        return data
    }
}
