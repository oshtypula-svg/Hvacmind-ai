import Foundation

/// HTTP seam so networking code is unit-testable without a server.
public protocol HTTPClient: Sendable {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
    /// Streams the response body as text, one line at a time, each line ending in "\n".
    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>)
}

public struct URLSessionHTTPClient: HTTPClient {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    public func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        let stream = AsyncThrowingStream<String, Error> { continuation in
            let task = Task {
                do {
                    var line: [UInt8] = []
                    for try await byte in bytes {
                        line.append(byte)
                        if byte == 0x0A {
                            continuation.yield(String(decoding: line, as: UTF8.self))
                            line.removeAll(keepingCapacity: true)
                        }
                    }
                    if !line.isEmpty { continuation.yield(String(decoding: line, as: UTF8.self)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (http, stream)
    }
}

/// Parses the backend's standard error body: `{"error": {"code", "message", "retryable"}}`.
public func apiError(from data: Data, status: Int) -> ChatProviderError {
    struct Body: Decodable {
        struct Inner: Decodable { var code: String; var message: String; var retryable: Bool? }
        var error: Inner
    }
    if let body = try? JSONDecoder().decode(Body.self, from: data) {
        return ChatProviderError(code: body.error.code, message: body.error.message, retryable: body.error.retryable ?? false)
    }
    return ChatProviderError(code: "http_\(status)", message: "The server returned an unexpected response (\(status)).", retryable: status >= 500)
}

/// Parses Postgres/ISO-8601 timestamps such as `2026-12-01T10:00:00.123456+00:00` or `...Z`.
public func parseServerDate(_ value: String) -> Date? {
    // Normalise fractional seconds to milliseconds; ISO8601DateFormatter is strict about digit count.
    var s = value
    if let dot = s.firstIndex(of: "."), let end = s[dot...].firstIndex(where: { $0 == "Z" || $0 == "+" || $0 == "-" }) {
        let digits = s[s.index(after: dot)..<end]
        let ms = String((digits + "000").prefix(3))
        s.replaceSubrange(s.index(after: dot)..<end, with: ms)
    }
    let withFraction = ISO8601DateFormatter()
    withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = withFraction.date(from: s) { return d }
    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: s)
}

extension JSONDecoder {
    /// Decoder for HVACMind API payloads (snake_case keys, server timestamps).
    public static var hvacMindAPI: JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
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
