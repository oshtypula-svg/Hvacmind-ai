import XCTest
@testable import HVACMindCore

final class MockProviderTests: XCTestCase {
    private func request(_ text: String = "Inducer runs, no ignition", mode: AIMode = .diagnostic) -> ChatRequest {
        ChatRequest(conversationID: UUID(), turns: [ChatTurn(role: .user, text: text)], mode: mode, research: false, unitSystem: .imperial)
    }

    func testStreamsLabelledTextAndCompletes() async throws {
        let provider = MockChatProvider(tokenDelay: .zero)
        var text = ""
        var events: [ChatStreamEvent] = []
        for try await event in provider.stream(request()) {
            events.append(event)
            if case .delta(let t) = event { text += t }
        }
        XCTAssertTrue(text.hasPrefix(MockChatProvider.disclaimer), "mock output must be labelled")
        XCTAssertEqual(text, MockChatProvider.reply(for: request()), "tokens must reassemble exactly")
        XCTAssertEqual(events.first, .meta(provider: "mock", model: "mock-1", isMock: true, mode: .diagnostic))
        XCTAssertEqual(events.last, .done(.stop))
    }

    func testCancellationStopsStream() async throws {
        let provider = MockChatProvider(tokenDelay: .milliseconds(5))
        let task = Task { () -> (Int, ChatStreamEvent?) in
            var deltas = 0
            var last: ChatStreamEvent?
            for try await event in provider.stream(request()) {
                if case .delta = event { deltas += 1 }
                last = event
            }
            return (deltas, last)
        }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        let (deltas, _) = try await task.value
        let total = MockChatProvider.tokenize(MockChatProvider.reply(for: request())).count
        XCTAssertLessThan(deltas, total, "cancel must stop before the full reply")
    }

    func testFailurePathThrows() async {
        let err = ChatProviderError(code: "provider_unavailable", message: "Down", retryable: true)
        let provider = MockChatProvider(tokenDelay: .zero, failure: err, failAfterTokens: 3)
        var deltas = 0
        do {
            for try await event in provider.stream(request()) { if case .delta = event { deltas += 1 } }
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? ChatProviderError, err)
            XCTAssertEqual(deltas, 3)
        }
    }

    func testAttachmentsAcknowledgedButNotAnalyzed() {
        let a = AttachmentDescriptor(id: UUID(), kind: .image, mimeType: "image/jpeg", byteSize: 10, fileURL: nil)
        let req = ChatRequest(conversationID: UUID(), turns: [ChatTurn(role: .user, text: "x", attachments: [a])], mode: .ask, research: false, unitSystem: .metric)
        let reply = MockChatProvider.reply(for: req)
        XCTAssertTrue(reply.contains("1 image(s)"))
        XCTAssertTrue(reply.contains("not analyzed"))
        XCTAssertTrue(reply.contains("metric"))
    }
}

final class ModeAndTitleTests: XCTestCase {
    func testModeSuggestionsMatchBackend() {
        XCTAssertEqual(ModeSuggester.suggest(for: "Lennox furnace flashing code, no heat").mode, .diagnostic)
        XCTAssertEqual(ModeSuggester.suggest(for: "calculate superheat at 55 psig").mode, .engineering)
        XCTAssertEqual(ModeSuggester.suggest(for: "Find the wiring diagram for this air handler").mode, .research)
        XCTAssertEqual(ModeSuggester.suggest(for: "Quiz me on EPA 608 core").mode, .learning)
        XCTAssertEqual(ModeSuggester.suggest(for: "What does a TXV do?").mode, .ask)
    }

    func testTitles() {
        XCTAssertEqual(ConversationTitler.title(from: "  \n "), "New conversation")
        XCTAssertEqual(ConversationTitler.title(from: "Short\nquestion"), "Short question")
        let long = ConversationTitler.title(from: "Carrier rooftop unit short cycling on high head pressure after a coil cleaning")
        XCTAssertLessThanOrEqual(long.count, ConversationTitler.maxLength + 1)
        XCTAssertTrue(long.hasSuffix("…"))
    }
}

final class AttachmentPolicyTests: XCTestCase {
    let policy = AttachmentPolicy.default

    func testAcceptsSupportedTypes() {
        XCTAssertEqual(try policy.validate(mimeType: "image/jpeg", byteSize: 1000, existingCount: 0).get(), .image)
        XCTAssertEqual(try policy.validate(mimeType: "application/pdf", byteSize: 1000, existingCount: 0).get(), .pdf)
    }

    func testRejections() {
        XCTAssertEqual(policy.validate(mimeType: "application/zip", byteSize: 10, existingCount: 0), .failure(.unsupportedType("application/zip")))
        XCTAssertEqual(policy.validate(mimeType: "image/png", byteSize: 0, existingCount: 0), .failure(.empty))
        XCTAssertEqual(policy.validate(mimeType: "image/png", byteSize: policy.maxImageBytes + 1, existingCount: 0),
                       .failure(.tooLarge(kind: .image, bytes: policy.maxImageBytes + 1, limit: policy.maxImageBytes)))
        XCTAssertEqual(policy.validate(mimeType: "image/png", byteSize: 10, existingCount: policy.maxAttachmentsPerMessage),
                       .failure(.tooMany(limit: policy.maxAttachmentsPerMessage)))
    }

    func testResizeKeepsAspectRatio() {
        let s = policy.targetSize(width: 4032, height: 3024)
        XCTAssertEqual(s.width, 2048)
        XCTAssertEqual(s.height, 1536)
        let small = policy.targetSize(width: 800, height: 600)
        XCTAssertEqual(small.width, 800)
    }

    func testPDFMagic() {
        XCTAssertTrue(AttachmentPolicy.looksLikePDF(Data("%PDF-1.7\n".utf8)))
        XCTAssertFalse(AttachmentPolicy.looksLikePDF(Data("<html>".utf8)))
    }
}

final class MarkdownParserTests: XCTestCase {
    func testMixedDocument() {
        let md = """
        # Title
        Some **bold** text
        continues here.

        - one
        - two

        1. first
        2. second

        | A | B |
        |---|:-:|
        | 1 | 2 |
        | 3 |

        ```swift
        let x = 1
        ```

        > quoted

        $$ Q = 1.08 \\times CFM \\times \\Delta T $$

        ---
        """
        XCTAssertEqual(MarkdownParser.parse(md), [
            .heading(level: 1, text: "Title"),
            .paragraph("Some **bold** text\ncontinues here."),
            .bulletList(["one", "two"]),
            .numberedList(start: 1, items: ["first", "second"]),
            .table(header: ["A", "B"], rows: [["1", "2"], ["3", ""]]),
            .code(language: "swift", code: "let x = 1"),
            .quote("quoted"),
            .formula("Q = 1.08 \\times CFM \\times \\Delta T"),
            .rule,
        ])
    }

    func testUnterminatedFenceWhileStreaming() {
        XCTAssertEqual(MarkdownParser.parse("Intro\n```\npartial"), [.paragraph("Intro"), .code(language: nil, code: "partial")])
    }

    func testHashWithoutSpaceIsNotHeading() {
        XCTAssertEqual(MarkdownParser.parse("#hashtag"), [.paragraph("#hashtag")])
    }
}

final class SSEParserTests: XCTestCase {
    func testFramesAcrossChunksAndDecode() throws {
        var parser = SSEParser()
        let wire = "event: meta\ndata: {\"provider\":\"mock\",\"model\":\"mock-1\",\"is_mock\":true,\"mode\":\"ask\"}\n\n: keep-alive\n\nevent: delta\ndata: {\"text\":\"Hi\\nthere\"}\n\nevent: done\ndata: {\"finish_reason\":\"stop\"}\n\n"
        let mid = wire.index(wire.startIndex, offsetBy: 40)
        let frames = parser.push(String(wire[..<mid])) + parser.push(String(wire[mid...]))
        let events = try frames.compactMap(SSEParser.decode)
        XCTAssertEqual(events, [
            .meta(provider: "mock", model: "mock-1", isMock: true, mode: .ask),
            .delta("Hi\nthere"),
            .done(.stop),
        ])
    }

    func testErrorFrameThrows() {
        let frame = SSEParser.Frame(event: "error", data: "{\"error\":{\"code\":\"rate_limited\",\"message\":\"Slow down\",\"retryable\":true}}")
        XCTAssertThrowsError(try SSEParser.decode(frame)) { error in
            XCTAssertEqual(error as? ChatProviderError, ChatProviderError(code: "rate_limited", message: "Slow down", retryable: true))
        }
    }
}
