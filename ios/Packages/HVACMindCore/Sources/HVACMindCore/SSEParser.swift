import Foundation

/// Incremental parser for the backend's `text/event-stream` chat responses
/// (format defined in docs/API_CONTRACTS.md). Used by the Phase 2 RemoteChatProvider;
/// lives here now so the wire contract is unit-tested from day one.
public struct SSEParser: Sendable {
    public struct Frame: Equatable, Sendable {
        public var event: String
        public var data: String
    }

    private var buffer = ""

    public init() {}

    /// Feed a chunk of text; returns complete frames.
    public mutating func push(_ chunk: String) -> [Frame] {
        buffer += chunk.replacingOccurrences(of: "\r\n", with: "\n")
        var frames: [Frame] = []
        while let range = buffer.range(of: "\n\n") {
            let raw = String(buffer[..<range.lowerBound])
            buffer.removeSubrange(..<range.upperBound)
            var event = "message"
            var data: [String] = []
            for line in raw.components(separatedBy: "\n") {
                if line.hasPrefix(":") { continue }
                if line.hasPrefix("event:") {
                    event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                } else if line.hasPrefix("data:") {
                    var value = String(line.dropFirst(5))
                    if value.hasPrefix(" ") { value.removeFirst() }
                    data.append(value)
                }
            }
            if !data.isEmpty { frames.append(Frame(event: event, data: data.joined(separator: "\n"))) }
        }
        return frames
    }

    /// Maps a frame to a stream event. Unknown event types are ignored (forward compatibility).
    /// Server `error` frames are thrown as `ChatProviderError`.
    public static func decode(_ frame: Frame) throws -> ChatStreamEvent? {
        let data = Data(frame.data.utf8)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        switch frame.event {
        case "meta":
            let mode = (json["mode"] as? String).flatMap(AIMode.init(rawValue:)) ?? .ask
            return .meta(provider: json["provider"] as? String ?? "unknown",
                         model: json["model"] as? String ?? "unknown",
                         isMock: json["is_mock"] as? Bool ?? false,
                         mode: mode)
        case "delta":
            return .delta(json["text"] as? String ?? "")
        case "citation":
            guard let c = json["citation"] else { return nil }
            let cData = try JSONSerialization.data(withJSONObject: c)
            return .citation(try JSONDecoder().decode(Citation.self, from: cData))
        case "mode_suggestion":
            guard let raw = json["mode"] as? String, let mode = AIMode(rawValue: raw) else { return nil }
            return .modeSuggestion(mode, reason: json["reason"] as? String ?? "")
        case "usage":
            return .usage(inputTokens: json["input_tokens"] as? Int ?? 0, outputTokens: json["output_tokens"] as? Int ?? 0)
        case "done":
            let reason = (json["finish_reason"] as? String).flatMap(FinishReason.init(rawValue:)) ?? .stop
            return .done(reason)
        case "error":
            let err = json["error"] as? [String: Any] ?? [:]
            throw ChatProviderError(code: err["code"] as? String ?? "internal",
                                    message: err["message"] as? String ?? "Something went wrong.",
                                    retryable: err["retryable"] as? Bool ?? false)
        default:
            return nil
        }
    }
}
