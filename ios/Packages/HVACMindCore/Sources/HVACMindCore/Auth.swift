import Foundation

/// Where the app's backend lives. Built from Info.plist values; all three are public by design
/// (the publishable key only works together with row-level security). No secret ever ships in the app.
public struct BackendConfig: Sendable, Equatable {
    public var apiBaseURL: URL
    public var supabaseURL: URL
    public var publishableKey: String

    public init(apiBaseURL: URL, supabaseURL: URL, publishableKey: String) {
        self.apiBaseURL = apiBaseURL
        self.supabaseURL = supabaseURL
        self.publishableKey = publishableKey
    }

    /// `apiHost` like `hvacmind-api.example.workers.dev`, `supabaseRef` like `abcdefghijklmnop`.
    /// Returns nil when any value is missing (the app then runs with the labelled mock provider).
    public init?(apiHost: String?, supabaseRef: String?, publishableKey: String?) {
        let host = apiHost?.trimmingCharacters(in: .whitespaces) ?? ""
        let ref = supabaseRef?.trimmingCharacters(in: .whitespaces) ?? ""
        let key = publishableKey?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !host.isEmpty, !ref.isEmpty, !key.isEmpty,
              !key.hasPrefix("sb_secret_"),  // refuse to run with a secret key in the app
              let api = URL(string: "https://\(host)"),
              let supa = URL(string: "https://\(ref).supabase.co") else { return nil }
        self.init(apiBaseURL: api, supabaseURL: supa, publishableKey: key)
    }
}

/// A signed-in Supabase session. Stored only in the Keychain.
public struct AuthSession: Codable, Sendable, Equatable {
    public var accessToken: String
    public var refreshToken: String
    public var expiresAt: Date
    public var userID: String
    public var email: String?

    public init(accessToken: String, refreshToken: String, expiresAt: Date, userID: String, email: String?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.userID = userID
        self.email = email
    }
}

public protocol SessionStoring: Sendable {
    func load() -> AuthSession?
    func save(_ session: AuthSession)
    func clear()
}

public enum AuthError: Error, Equatable, LocalizedError, Sendable {
    case notSignedIn
    case rejected(String)

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: "Sign in with Apple in Settings to use HVACMind AI."
        case .rejected(let message): message
        }
    }
}

/// Talks to Supabase Auth (GoTrue) directly: Sign in with Apple ID token exchange, refresh, sign-out.
public struct SupabaseAuthClient: Sendable {
    let config: BackendConfig
    let http: any HTTPClient
    let now: @Sendable () -> Date

    public init(config: BackendConfig, http: any HTTPClient, now: @escaping @Sendable () -> Date = { Date() }) {
        self.config = config
        self.http = http
        self.now = now
    }

    /// `nonce` is the RAW nonce; Apple received its SHA-256 hash.
    public func signInWithApple(idToken: String, nonce: String) async throws -> AuthSession {
        try await token(grant: "id_token", body: ["provider": "apple", "id_token": idToken, "nonce": nonce])
    }

    public func refresh(_ refreshToken: String) async throws -> AuthSession {
        try await token(grant: "refresh_token", body: ["refresh_token": refreshToken])
    }

    public func signOut(accessToken: String) async {
        var req = request(path: "/auth/v1/logout")
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        _ = try? await http.data(for: req)
    }

    private func token(grant: String, body: [String: String]) async throws -> AuthSession {
        var req = request(path: "/auth/v1/token", query: [URLQueryItem(name: "grant_type", value: grant)])
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await http.data(for: req)
        guard (200..<300).contains(response.statusCode) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])
                .flatMap { ($0["error_description"] ?? $0["msg"] ?? $0["message"]) as? String }
            throw AuthError.rejected(message ?? "Sign-in failed (\(response.statusCode)).")
        }
        return try Self.decodeSession(data, now: now())
    }

    static func decodeSession(_ data: Data, now: Date) throws -> AuthSession {
        struct Wire: Decodable {
            struct User: Decodable { var id: String; var email: String? }
            var accessToken: String
            var refreshToken: String
            var expiresIn: Double?
            var expiresAt: Double?
            var user: User
        }
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        let w = try d.decode(Wire.self, from: data)
        let expires = w.expiresAt.map { Date(timeIntervalSince1970: $0) } ?? now.addingTimeInterval(w.expiresIn ?? 3600)
        return AuthSession(accessToken: w.accessToken, refreshToken: w.refreshToken, expiresAt: expires, userID: w.user.id, email: w.user.email)
    }

    private func request(path: String, query: [URLQueryItem] = []) -> URLRequest {
        var comps = URLComponents(url: config.supabaseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(config.publishableKey, forHTTPHeaderField: "apikey")
        req.timeoutInterval = 30
        return req
    }
}

/// Owns the current session: hands out fresh access tokens (refreshing a minute before expiry,
/// one refresh at a time) and persists changes through `SessionStoring` (the Keychain in the app).
public actor AuthSessionManager {
    private let client: SupabaseAuthClient
    private let storage: any SessionStoring
    private let now: @Sendable () -> Date
    private var session: AuthSession?
    private var refreshing: Task<AuthSession, Error>?

    public init(client: SupabaseAuthClient, storage: any SessionStoring, now: @escaping @Sendable () -> Date = { Date() }) {
        self.client = client
        self.storage = storage
        self.now = now
        self.session = storage.load()
    }

    public var currentSession: AuthSession? { session }

    public func signInWithApple(idToken: String, nonce: String) async throws -> AuthSession {
        let s = try await client.signInWithApple(idToken: idToken, nonce: nonce)
        set(s)
        return s
    }

    public func accessToken() async throws -> String {
        guard let s = session else { throw AuthError.notSignedIn }
        if s.expiresAt.timeIntervalSince(now()) > 60 { return s.accessToken }
        if let task = refreshing { return try await task.value.accessToken }
        let client = self.client
        let task = Task { try await client.refresh(s.refreshToken) }
        refreshing = task
        defer { refreshing = nil }
        do {
            let fresh = try await task.value
            set(fresh)
            return fresh.accessToken
        } catch let error as AuthError {
            // Refresh token revoked or expired: the user must sign in again.
            if case .rejected = error {
                clear()
                throw AuthError.notSignedIn
            }
            throw error
        }
    }

    public func signOut() async {
        if let s = session { await client.signOut(accessToken: s.accessToken) }
        clear()
    }

    private func set(_ s: AuthSession) {
        session = s
        storage.save(s)
    }

    private func clear() {
        session = nil
        storage.clear()
    }
}

/// Test/preview storage.
public final class InMemorySessionStore: SessionStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var value: AuthSession?
    public init(_ initial: AuthSession? = nil) { value = initial }
    public func load() -> AuthSession? { lock.lock(); defer { lock.unlock() }; return value }
    public func save(_ session: AuthSession) { lock.lock(); value = session; lock.unlock() }
    public func clear() { lock.lock(); value = nil; lock.unlock() }
}
