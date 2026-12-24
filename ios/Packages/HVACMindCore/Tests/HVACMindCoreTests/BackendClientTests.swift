import XCTest
@testable import HVACMindCore

/// Scripted HTTP client: returns canned responses and records requests. TEST DATA ONLY.
final class FakeHTTP: HTTPClient, @unchecked Sendable {
    struct Reply { var status: Int; var body: String }
    private let lock = NSLock()
    private var replies: [Reply]
    private(set) var requests: [URLRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    private func next(_ request: URLRequest) -> Reply {
        lock.lock(); defer { lock.unlock() }
        requests.append(request)
        return replies.isEmpty ? Reply(status: 500, body: "") : replies.removeFirst()
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let r = next(request)
        return (Data(r.body.utf8), HTTPURLResponse(url: request.url!, statusCode: r.status, httpVersion: nil, headerFields: nil)!)
    }

    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        let r = next(request)
        let lines = r.body.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) + "\n" }
        let stream = AsyncThrowingStream<String, Error> { c in
            for l in lines { c.yield(l) }
            c.finish()
        }
        return (HTTPURLResponse(url: request.url!, statusCode: r.status, httpVersion: nil, headerFields: nil)!, stream)
    }
}

final class BackendClientTests: XCTestCase {
    let config = BackendConfig(apiHost: "api.test.invalid", supabaseRef: "testref", publishableKey: "sb_publishable_TEST")!

    func testBackendConfigRequiresAllValuesAndRejectsSecretKeys() {
        XCTAssertNil(BackendConfig(apiHost: "", supabaseRef: "r", publishableKey: "k"))
        XCTAssertNil(BackendConfig(apiHost: "h", supabaseRef: nil, publishableKey: "k"))
        XCTAssertNil(BackendConfig(apiHost: "h", supabaseRef: "r", publishableKey: "sb_secret_abc"))
        XCTAssertEqual(config.supabaseURL.absoluteString, "https://testref.supabase.co")
        XCTAssertEqual(config.apiBaseURL.absoluteString, "https://api.test.invalid")
    }

    func testRequestBodyForSendRegenerateAndEdit() throws {
        let conv = UUID(), msg = UUID(), old = UUID()
        let turns = [ChatTurn(role: .user, text: "No heat"), ChatTurn(role: .assistant, text: "Check"), ChatTurn(role: .user, text: "Still no heat")]
        var req = ChatRequest(conversationID: conv, turns: turns, mode: .diagnostic, research: false, unitSystem: .metric, userMessageID: msg)
        var body = try RemoteChatProvider.body(for: req)
        XCTAssertEqual(body.content, "Still no heat")
        XCTAssertEqual(body.clientMessageId, msg)
        XCTAssertEqual(body.unitSystem, "metric")
        XCTAssertNil(body.regenerate)

        req.intent = .regenerate
        XCTAssertEqual(try RemoteChatProvider.body(for: req).regenerate, true)
        req.intent = .edit(replacing: old)
        body = try RemoteChatProvider.body(for: req)
        XCTAssertEqual(body.replacesMessageId, old)

        let json = String(decoding: try JSONEncoder().encode(body), as: UTF8.self)
        XCTAssertTrue(json.contains("\"conversation_id\""))
        XCTAssertTrue(json.contains("\"replaces_message_id\""))
    }

    func testBodyCarriesLinkedSessionAndEquipment() throws {
        let session = UUID(), equipment = UUID()
        let req = ChatRequest(conversationID: UUID(), turns: [ChatTurn(role: .user, text: "next step?")], mode: .diagnostic, research: false,
                              unitSystem: .imperial, userMessageID: UUID(), diagnosticSessionID: session, equipmentID: equipment)
        let body = try RemoteChatProvider.body(for: req)
        XCTAssertEqual(body.diagnosticSessionId, session)
        XCTAssertEqual(body.userEquipmentId, equipment)
        let json = String(decoding: try JSONEncoder().encode(body), as: UTF8.self)
        XCTAssertTrue(json.contains("\"diagnostic_session_id\""))
        XCTAssertTrue(json.contains("\"user_equipment_id\""))
    }

    private func request() -> ChatRequest {
        ChatRequest(conversationID: UUID(), turns: [ChatTurn(role: .user, text: "Hi")], mode: .ask, research: false, unitSystem: .imperial, userMessageID: UUID())
    }

    func testStreamsEventsWithBearerToken() async throws {
        let sse = """
        event: meta
        data: {"type":"meta","provider":"anthropic","model":"claude-haiku-5-5","is_mock":false,"mode":"ask"}

        event: delta
        data: {"type":"delta","text":"Hello"}

        event: done
        data: {"type":"done","finish_reason":"stop"}

        """
        let http = FakeHTTP([.init(status: 200, body: sse)])
        let provider = RemoteChatProvider(baseURL: config.apiBaseURL, http: http, accessToken: { "token-123" })
        var events: [ChatStreamEvent] = []
        for try await e in provider.stream(request()) { events.append(e) }
        XCTAssertEqual(events, [.meta(provider: "anthropic", model: "claude-haiku-5-5", isMock: false, mode: .ask), .delta("Hello"), .done(.stop)])
        XCTAssertEqual(http.requests.first?.value(forHTTPHeaderField: "Authorization"), "Bearer token-123")
        XCTAssertEqual(http.requests.first?.url?.path, "/v1/chat/stream")
    }

    func testHTTPErrorBodyBecomesProviderError() async {
        let http = FakeHTTP([.init(status: 402, body: #"{"error":{"code":"quota_exceeded","message":"You've reached today's question limit for your plan.","request_id":"r","retryable":false}}"#)])
        let provider = RemoteChatProvider(baseURL: config.apiBaseURL, http: http, accessToken: { "t" })
        do {
            for try await _ in provider.stream(request()) {}
            XCTFail("expected error")
        } catch let e as ChatProviderError {
            XCTAssertEqual(e.code, "quota_exceeded")
            XCTAssertEqual(e.message, "You've reached today's question limit for your plan.")
        } catch { XCTFail("unexpected \(error)") }
    }

    func testStreamWithoutDoneIsAConnectionError() async {
        let http = FakeHTTP([.init(status: 200, body: "event: delta\ndata: {\"text\":\"partial\"}\n\n")])
        let provider = RemoteChatProvider(baseURL: config.apiBaseURL, http: http, accessToken: { "t" })
        var got: [ChatStreamEvent] = []
        do {
            for try await e in provider.stream(request()) { got.append(e) }
            XCTFail("expected error")
        } catch let e as ChatProviderError {
            XCTAssertEqual(e.code, "connection_lost")
            XCTAssertEqual(got, [.delta("partial")])
        } catch { XCTFail("unexpected \(error)") }
    }

    func testNotSignedInFailsBeforeNetwork() async {
        let http = FakeHTTP([])
        let provider = RemoteChatProvider(baseURL: config.apiBaseURL, http: http, accessToken: { throw AuthError.notSignedIn })
        do {
            for try await _ in provider.stream(request()) {}
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? AuthError, .notSignedIn)
            XCTAssertTrue(http.requests.isEmpty)
        }
    }

    func testServerDatesWithMicrosecondsAndZulu() {
        XCTAssertEqual(parseServerDate("2026-12-01T10:00:00.123456+00:00")?.timeIntervalSince1970 ?? 0, 1_796_119_200.123, accuracy: 0.001)
        XCTAssertEqual(parseServerDate("2026-12-01T10:00:00Z")?.timeIntervalSince1970, 1_796_119_200)
        XCTAssertNil(parseServerDate("yesterday"))
    }

    func testConversationListDecodes() async throws {
        let id = UUID()
        let body = #"{"items":[{"id":"\#(id.uuidString.lowercased())","title":"RTU 3","mode":"diagnostic","is_saved":true,"user_equipment_id":null,"diagnostic_session_id":null,"last_message_at":"2026-12-01T10:00:00.5+00:00","created_at":"2026-12-01T09:00:00+00:00","updated_at":"2026-12-01T10:00:00+00:00"}],"next_cursor":null}"#
        let api = HVACMindAPI(baseURL: config.apiBaseURL, http: FakeHTTP([.init(status: 200, body: body)]), accessToken: { "t" })
        let list = try await api.listConversations()
        XCTAssertEqual(list.first?.id, id)
        XCTAssertEqual(list.first?.isSaved, true)
    }

    // MARK: Auth

    private func sessionJSON(access: String, expiresIn: Int = 3600) -> String {
        #"{"access_token":"\#(access)","refresh_token":"r-\#(access)","expires_in":\#(expiresIn),"token_type":"bearer","user":{"id":"user-1","email":"test@test.invalid"}}"#
    }

    func testSignInStoresSessionAndSendsNonceToSupabase() async throws {
        let http = FakeHTTP([.init(status: 200, body: sessionJSON(access: "a1"))])
        let store = InMemorySessionStore()
        let manager = AuthSessionManager(client: SupabaseAuthClient(config: config, http: http), storage: store)
        let s = try await manager.signInWithApple(idToken: "apple-id-token", nonce: "raw-nonce")
        XCTAssertEqual(s.userID, "user-1")
        XCTAssertEqual(store.load()?.accessToken, "a1")
        let req = try XCTUnwrap(http.requests.first)
        XCTAssertEqual(req.url?.absoluteString, "https://testref.supabase.co/auth/v1/token?grant_type=id_token")
        XCTAssertEqual(req.value(forHTTPHeaderField: "apikey"), "sb_publishable_TEST")
        let sent = try JSONSerialization.jsonObject(with: req.httpBody ?? Data()) as? [String: String]
        XCTAssertEqual(sent?["nonce"], "raw-nonce")
        XCTAssertEqual(sent?["provider"], "apple")
    }

    func testAccessTokenRefreshesWhenAboutToExpire() async throws {
        let expiring = AuthSession(accessToken: "old", refreshToken: "r-old", expiresAt: Date().addingTimeInterval(30), userID: "user-1", email: nil)
        let http = FakeHTTP([.init(status: 200, body: sessionJSON(access: "new"))])
        let store = InMemorySessionStore(expiring)
        let manager = AuthSessionManager(client: SupabaseAuthClient(config: config, http: http), storage: store)
        let token = try await manager.accessToken()
        XCTAssertEqual(token, "new")
        XCTAssertEqual(store.load()?.refreshToken, "r-new")
        XCTAssertEqual(http.requests.first?.url?.query, "grant_type=refresh_token")
    }

    func testRejectedRefreshSignsOut() async {
        let expiring = AuthSession(accessToken: "old", refreshToken: "r-old", expiresAt: Date().addingTimeInterval(-10), userID: "user-1", email: nil)
        let store = InMemorySessionStore(expiring)
        let manager = AuthSessionManager(client: SupabaseAuthClient(config: config, http: FakeHTTP([.init(status: 400, body: #"{"error_description":"Invalid Refresh Token"}"#)])), storage: store)
        do {
            _ = try await manager.accessToken()
            XCTFail("expected notSignedIn")
        } catch {
            XCTAssertEqual(error as? AuthError, .notSignedIn)
            XCTAssertNil(store.load())
        }
    }

    func testFreshTokenIsReusedWithoutNetwork() async throws {
        let fresh = AuthSession(accessToken: "fresh", refreshToken: "r", expiresAt: Date().addingTimeInterval(3000), userID: "u", email: nil)
        let http = FakeHTTP([])
        let manager = AuthSessionManager(client: SupabaseAuthClient(config: config, http: http), storage: InMemorySessionStore(fresh))
        let token = try await manager.accessToken()
        XCTAssertEqual(token, "fresh")
        XCTAssertTrue(http.requests.isEmpty)
    }
}
