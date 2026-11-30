import Foundation

/// Development-only provider. Streams clearly labelled placeholder text with realistic timing so
/// the chat UI, persistence and cancellation can be built without any paid API.
/// It never produces HVAC technical claims. Keep the disclaimer in sync with backend/src/providers/mock.ts.
public struct MockChatProvider: ChatStreamingProvider {
    public static let disclaimer =
        "**Mock response (development only).** This text is generated locally without an AI model and is not HVAC guidance."

    public let displayName = "Mock (development)"
    public let isMock = true

    /// Delay between streamed tokens. Use `.zero` in tests.
    public var tokenDelay: Duration
    /// When set, the stream throws this error after `failAfterTokens` tokens (for error-path testing).
    public var failure: ChatProviderError?
    public var failAfterTokens: Int

    public init(tokenDelay: Duration = .milliseconds(18), failure: ChatProviderError? = nil, failAfterTokens: Int = 0) {
        self.tokenDelay = tokenDelay
        self.failure = failure
        self.failAfterTokens = failAfterTokens
    }

    public func stream(_ request: ChatRequest) -> AsyncThrowingStream<ChatStreamEvent, Error> {
        let reply = Self.reply(for: request)
        let tokens = Self.tokenize(reply)
        let delay = tokenDelay
        let failure = failure
        let failAfter = failAfterTokens
        let inputEstimate = request.turns.reduce(0) { $0 + $1.text.count } / 4

        return AsyncThrowingStream { continuation in
            let task = Task {
                continuation.yield(.meta(provider: "mock", model: "mock-1", isMock: true, mode: request.mode))
                var emitted = 0
                for token in tokens {
                    if delay > .zero {
                        try? await Task.sleep(for: delay)
                    }
                    if Task.isCancelled {
                        continuation.yield(.usage(inputTokens: inputEstimate, outputTokens: emitted))
                        continuation.yield(.done(.cancelled))
                        continuation.finish()
                        return
                    }
                    if let failure, emitted >= failAfter {
                        continuation.finish(throwing: failure)
                        return
                    }
                    emitted += 1
                    continuation.yield(.delta(token))
                }
                continuation.yield(.usage(inputTokens: inputEstimate, outputTokens: emitted))
                continuation.yield(.done(.stop))
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public static func reply(for request: ChatRequest) -> String {
        let last = request.turns.last(where: { $0.role == .user })
        let text = (last?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = text.count > 140 ? String(text.prefix(140)) + "…" : text
        let attachments = last?.attachments ?? []
        var lines: [String] = [disclaimer, ""]
        lines.append("**Mode:** \(request.mode.displayName)\(request.research ? " · Research on" : "") · **Units:** \(request.unitSystem == .imperial ? "imperial" : "metric")")
        lines.append("")
        lines.append("You wrote: “\(preview)”")
        if !attachments.isEmpty {
            let images = attachments.filter { $0.kind == .image }.count
            let pdfs = attachments.filter { $0.kind == .pdf }.count
            lines.append("")
            lines.append("Attachments received: \(images) image(s), \(pdfs) PDF(s). They were not analyzed; photo and PDF analysis arrive with the backend.")
        }
        lines.append(contentsOf: [
            "",
            "When the backend is connected, the real answer streams here. Rendering check:",
            "",
            "| Check | Result |",
            "|---|---|",
            "| Streaming | OK |",
            "| Table | OK |",
            "",
            "1. Numbered item",
            "2. Another item",
            "",
            "```",
            "code block sample",
            "```",
        ])
        return lines.joined(separator: "\n")
    }

    /// Splits text into word-ish tokens that preserve whitespace and newlines exactly.
    public static func tokenize(_ text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if ch == " " || ch == "\n" {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}
