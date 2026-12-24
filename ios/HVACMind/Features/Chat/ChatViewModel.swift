import Foundation
import SwiftData
import HVACMindCore

/// Drives one conversation: composing, sending, streaming, stopping, editing, regenerating.
@MainActor
@Observable
final class ChatViewModel {
    private(set) var conversation: ConversationRecord?
    var draft: String = ""
    var pendingAttachments: [PendingAttachment] = []
    var mode: AIMode
    var modeIsManual = false
    var researchEnabled = false
    var unitSystem: UnitSystem = .imperial
    private(set) var isStreaming = false
    private(set) var editingMessageID: UUID?
    var errorMessage: String?
    /// Set when a chat is started from a diagnostic session or a piece of equipment; saved on the conversation.
    var linkedSessionID: UUID?
    var linkedEquipmentID: UUID?
    var linkedTitle: String?

    private let store: ConversationStore
    private let provider: any ChatStreamingProvider
    private var streamTask: Task<Void, Never>?
    private var sequence = 0

    init(conversation: ConversationRecord?, store: ConversationStore, provider: any ChatStreamingProvider, defaultMode: AIMode = .ask) {
        self.conversation = conversation
        self.store = store
        self.provider = provider
        self.mode = conversation?.mode ?? defaultMode
        self.sequence = conversation?.messages.map(\.sequence).max() ?? 0
        self.linkedSessionID = conversation?.diagnosticSessionID
        self.linkedEquipmentID = conversation?.equipmentID
    }

    var messages: [MessageRecord] { conversation?.orderedMessages ?? [] }
    var providerIsMock: Bool { provider.isMock }
    var providerName: String { provider.displayName }

    var canSend: Bool {
        !isStreaming && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingAttachments.isEmpty)
    }

    /// Live suggestion while typing; never overrides a mode the user picked.
    var suggestedMode: ModeSuggester.Suggestion? {
        guard !modeIsManual, !draft.isEmpty else { return nil }
        let s = ModeSuggester.suggest(for: draft)
        guard s.mode != mode, s.mode.isAvailable else { return nil }
        return s
    }

    func selectMode(_ newMode: AIMode) {
        guard newMode.isAvailable else { return }
        mode = newMode
        modeIsManual = true
    }

    // MARK: Attachments

    func addAttachment(_ attachment: PendingAttachment) {
        pendingAttachments.append(attachment)
    }

    func removePendingAttachment(_ attachment: PendingAttachment) {
        pendingAttachments.removeAll { $0.id == attachment.id }
        store.attachments.delete(fileName: attachment.fileName)
    }

    // MARK: Sending

    func send() {
        guard canSend else { return }
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let convo = conversation ?? store.createConversation(mode: mode)
        conversation = convo
        if convo.diagnosticSessionID == nil { convo.diagnosticSessionID = linkedSessionID }
        if convo.equipmentID == nil { convo.equipmentID = linkedEquipmentID }

        var replacedID: UUID?
        if let editingID = editingMessageID, let original = convo.messages.first(where: { $0.id == editingID }) {
            replacedID = original.id
            store.truncate(convo, from: original)
            editingMessageID = nil
        }

        if convo.messages.isEmpty, convo.title == "New conversation" {
            convo.title = text.isEmpty ? "Attachment" : ConversationTitler.title(from: text)
        }
        if !modeIsManual, mode.isAvailable {
            let suggestion = ModeSuggester.suggest(for: text).mode
            if suggestion.isAvailable { mode = suggestion }
        }
        convo.mode = mode

        sequence += 1
        let userMessage = MessageRecord(role: .user, content: text, sequence: sequence, mode: mode)
        userMessage.replacesMessageID = replacedID
        store.context.insert(userMessage)
        userMessage.conversation = convo
        for pending in pendingAttachments {
            let record = AttachmentRecord(id: pending.id, kind: pending.kind, mimeType: pending.mimeType, byteSize: pending.byteSize,
                                          fileName: pending.fileName, displayName: pending.displayName,
                                          pixelWidth: pending.pixelWidth, pixelHeight: pending.pixelHeight, pageCount: pending.pageCount)
            store.context.insert(record)
            record.message = userMessage
        }
        pendingAttachments = []
        draft = ""
        convo.updatedAt = .now
        store.save()

        startAssistantReply(in: convo, userMessageID: userMessage.id,
                            intent: replacedID.map { ChatIntent.edit(replacing: $0) } ?? .send)
    }

    func stop() {
        streamTask?.cancel()
    }

    /// Re-runs the last assistant reply.
    func regenerate(_ message: MessageRecord) {
        guard !isStreaming, let convo = conversation, message.role == .assistant else { return }
        store.truncate(convo, from: message)
        let lastUser = convo.orderedMessages.last(where: { $0.role == .user })
        startAssistantReply(in: convo, userMessageID: lastUser?.id, intent: .regenerate)
    }

    func beginEditing(_ message: MessageRecord) {
        guard !isStreaming, message.role == .user else { return }
        editingMessageID = message.id
        draft = message.content
    }

    func cancelEditing() {
        editingMessageID = nil
        draft = ""
    }

    func setFeedback(_ value: Int, for message: MessageRecord) {
        message.feedback = message.feedback == value ? 0 : value
        store.save()
    }

    private func startAssistantReply(in convo: ConversationRecord, userMessageID: UUID?, intent: ChatIntent) {
        sequence += 1
        let assistant = MessageRecord(role: .assistant, content: "", status: .streaming, sequence: sequence,
                                      isMock: provider.isMock, mode: mode)
        store.context.insert(assistant)
        assistant.conversation = convo
        store.save()

        let turns: [ChatTurn] = convo.orderedMessages
            .filter { $0.id != assistant.id && ($0.status == .complete || $0.status == .stopped) }
            .map { record in
                ChatTurn(role: record.role, text: record.content, attachments: record.attachments.map { a in
                    AttachmentDescriptor(id: a.id, kind: a.kind, mimeType: a.mimeType, byteSize: a.byteSize,
                                         fileURL: store.attachments.url(for: a.fileName))
                })
            }
        let request = ChatRequest(conversationID: convo.id, turns: turns, mode: mode, research: researchEnabled, unitSystem: unitSystem,
                                  userMessageID: userMessageID, intent: intent,
                                  diagnosticSessionID: convo.diagnosticSessionID, equipmentID: convo.equipmentID)
        let provider = self.provider
        isStreaming = true
        errorMessage = nil

        streamTask = Task { [weak self] in
            var finish: FinishReason = .stop
            do {
                for try await event in provider.stream(request) {
                    switch event {
                    case .delta(let text):
                        assistant.content += text
                    case .done(let reason):
                        finish = reason
                    case .meta(_, _, let isMock, _):
                        assistant.isMock = isMock
                    case .citation(let citation):
                        assistant.citations = Citation.merging(citation, into: assistant.citations)
                    case .modeSuggestion, .usage:
                        break
                    }
                }
                if Task.isCancelled { finish = .cancelled }
                self?.finishReply(assistant, reason: finish, error: nil)
            } catch is CancellationError {
                self?.finishReply(assistant, reason: .cancelled, error: nil)
            } catch {
                self?.finishReply(assistant, reason: .error, error: error)
            }
        }
    }

    private func finishReply(_ message: MessageRecord, reason: FinishReason, error: Error?) {
        switch reason {
        case .cancelled: message.status = .stopped
        case .error:
            message.status = .error
            message.errorMessage = error?.localizedDescription ?? "Something went wrong."
            errorMessage = message.errorMessage
        default: message.status = .complete
        }
        conversation?.updatedAt = .now
        isStreaming = false
        streamTask = nil
        store.save()
    }
}
