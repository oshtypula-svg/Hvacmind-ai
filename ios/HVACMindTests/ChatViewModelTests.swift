import XCTest
import SwiftData
import UIKit
import ImageIO
import HVACMindCore
@testable import HVACMind

@MainActor
final class ChatViewModelTests: XCTestCase {
    private var container: ModelContainer!
    private var tempDir: URL!
    private var attachments: AttachmentStore!

    override func setUp() async throws {
        container = try PersistenceSchema.makeContainer(inMemory: true)
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        attachments = AttachmentStore(directory: tempDir)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func makeModel(provider: any ChatStreamingProvider = MockChatProvider(tokenDelay: .zero)) -> ChatViewModel {
        ChatViewModel(conversation: nil, store: ConversationStore(context: container.mainContext, attachments: attachments), provider: provider)
    }

    private func waitUntilIdle(_ model: ChatViewModel, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while model.isStreaming {
            if Date() > deadline { XCTFail("stream did not finish"); return }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testSendPersistsConversationAndStreamsReply() async throws {
        let model = makeModel()
        model.draft = "Goodman furnace flashing 3 times, no heat"
        model.send()
        XCTAssertTrue(model.isStreaming)
        try await waitUntilIdle(model)

        let convos = try container.mainContext.fetch(FetchDescriptor<ConversationRecord>())
        XCTAssertEqual(convos.count, 1)
        XCTAssertEqual(convos[0].title, "Goodman furnace flashing 3 times, no heat")
        XCTAssertEqual(convos[0].mode, .diagnostic, "mode auto-suggested from the message")
        let msgs = convos[0].orderedMessages
        XCTAssertEqual(msgs.map(\.role), [.user, .assistant])
        XCTAssertEqual(msgs[1].status, .complete)
        XCTAssertTrue(msgs[1].isMock)
        XCTAssertTrue(msgs[1].content.hasPrefix(MockChatProvider.disclaimer))
        XCTAssertEqual(model.draft, "")
    }

    func testManualModeIsNotOverridden() async throws {
        let model = makeModel()
        model.selectMode(.learning)
        model.draft = "Error code 33 on my furnace"
        model.send()
        try await waitUntilIdle(model)
        XCTAssertEqual(model.conversation?.mode, .learning)
    }

    func testEngineeringModeCannotBeSelectedYet() {
        let model = makeModel()
        model.selectMode(.engineering)
        XCTAssertEqual(model.mode, .ask)
    }

    func testStopMarksReplyStopped() async throws {
        let model = makeModel(provider: MockChatProvider(tokenDelay: .milliseconds(20)))
        model.draft = "What does a TXV do?"
        model.send()
        try await Task.sleep(for: .milliseconds(80))
        model.stop()
        try await waitUntilIdle(model)
        let reply = try XCTUnwrap(model.messages.last)
        XCTAssertEqual(reply.status, .stopped)
        XCTAssertLessThan(reply.content.count, MockChatProvider.reply(for: ChatRequest(
            conversationID: UUID(), turns: [ChatTurn(role: .user, text: "What does a TXV do?")], mode: .ask, research: false, unitSystem: .imperial)).count)
    }

    func testProviderErrorIsSurfaced() async throws {
        let failing = MockChatProvider(tokenDelay: .zero,
                                       failure: ChatProviderError(code: "provider_unavailable", message: "Provider down", retryable: true),
                                       failAfterTokens: 2)
        let model = makeModel(provider: failing)
        model.draft = "hello"
        model.send()
        try await waitUntilIdle(model)
        XCTAssertEqual(model.messages.last?.status, .error)
        XCTAssertEqual(model.errorMessage, "Provider down")
    }

    func testRegenerateReplacesLastReply() async throws {
        let model = makeModel()
        model.draft = "What is subcooling?"
        model.send()
        try await waitUntilIdle(model)
        let firstReplyID = try XCTUnwrap(model.messages.last?.id)
        model.regenerate(try XCTUnwrap(model.messages.last))
        try await waitUntilIdle(model)
        XCTAssertEqual(model.messages.count, 2)
        XCTAssertNotEqual(model.messages.last?.id, firstReplyID)
    }

    func testEditAndResendTruncatesLaterMessages() async throws {
        let model = makeModel()
        model.draft = "First question"
        model.send()
        try await waitUntilIdle(model)
        model.draft = "Second question"
        model.send()
        try await waitUntilIdle(model)
        XCTAssertEqual(model.messages.count, 4)

        let firstUser = model.messages[0]
        let originalID = firstUser.id
        model.beginEditing(firstUser)
        XCTAssertEqual(model.draft, "First question")
        model.draft = "First question, edited"
        model.send()
        try await waitUntilIdle(model)

        XCTAssertEqual(model.messages.count, 2)
        XCTAssertEqual(model.messages[0].content, "First question, edited")
        XCTAssertEqual(model.messages[0].replacesMessageID, originalID)
    }

    func testAttachmentsAreStoredAndDeletedWithConversation() async throws {
        let model = makeModel()
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4000, height: 3000), format: format).image { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 4000, height: 3000))
        }
        let pending = try attachments.addImage(image, existingCount: 0)
        XCTAssertEqual(pending.pixelWidth, 2048, "images are downscaled")
        XCTAssertTrue(FileManager.default.fileExists(atPath: attachments.url(for: pending.fileName).path))

        model.addAttachment(pending)
        model.draft = "Board photo"
        model.send()
        try await waitUntilIdle(model)
        XCTAssertEqual(model.messages.first?.attachments.count, 1)

        let store = ConversationStore(context: container.mainContext, attachments: attachments)
        store.delete(try XCTUnwrap(model.conversation))
        XCTAssertFalse(FileManager.default.fileExists(atPath: attachments.url(for: pending.fileName).path), "files removed with conversation")
        XCTAssertEqual(try container.mainContext.fetch(FetchDescriptor<AttachmentRecord>()).count, 0)
    }

    func testJPEGReencodeStripsLocationMetadata() throws {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 100, height: 100)).image { _ in }
        let pending = try attachments.addImage(image, existingCount: 0)
        let data = try Data(contentsOf: attachments.url(for: pending.fileName))
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        XCTAssertNil(props[kCGImagePropertyGPSDictionary])
    }

    func testSearchMatchesTitleAndContent() async throws {
        let model = makeModel()
        model.draft = "Heat pump defrost question"
        model.send()
        try await waitUntilIdle(model)
        let store = ConversationStore(context: container.mainContext, attachments: attachments)
        let all = try container.mainContext.fetch(FetchDescriptor<ConversationRecord>())
        XCTAssertEqual(store.search("DEFROST", in: all).count, 1)
        XCTAssertEqual(store.search("Mock response", in: all).count, 1, "matches assistant content too")
        XCTAssertEqual(store.search("chiller", in: all).count, 0)
    }
}
