import Foundation
import SwiftData
import HVACMindCore

/// Keeps local conversations and the backend in step while signed in.
/// - Messages reach the server through the chat stream itself (same UUIDs on both sides).
/// - Rename, save and delete are pushed as they happen (best effort; failures are retried on next change).
/// - Conversations that exist on the server but not on this device are downloaded on sign-in and launch.
@MainActor
final class ConversationSync {
    private let api: HVACMindAPI
    private let account: AccountModel
    private(set) var lastError: String?

    init(api: HVACMindAPI, account: AccountModel) {
        self.api = api
        self.account = account
    }

    func pushTitle(_ id: UUID, title: String) {
        push { try await $0.updateConversation(id: id, title: title) }
    }

    func pushSaved(_ id: UUID, isSaved: Bool) {
        push { try await $0.updateConversation(id: id, isSaved: isSaved) }
    }

    func pushDelete(_ id: UUID) {
        push { try await $0.deleteConversation(id: id) }
    }

    private func push(_ op: @escaping @Sendable (HVACMindAPI) async throws -> Void) {
        guard account.isSignedIn else { return }
        let api = self.api
        Task { [weak self] in
            do { try await op(api) } catch { self?.lastError = error.localizedDescription }
        }
    }

    /// Downloads server conversations missing on this device. Returns how many were added.
    @discardableResult
    func pullMissing(into context: ModelContext) async -> Int {
        guard account.isSignedIn else { return 0 }
        do {
            let remote = try await api.listConversations(limit: 100)
            let localIDs = Set(try context.fetch(FetchDescriptor<ConversationRecord>()).map(\.id))
            var added = 0
            for summary in remote where !localIDs.contains(summary.id) {
                let detail = try await api.conversation(id: summary.id)
                let convo = ConversationRecord(id: detail.id, title: detail.title, mode: AIMode(rawValue: detail.mode) ?? .ask,
                                               isSaved: detail.isSaved, now: detail.createdAt)
                convo.updatedAt = detail.lastMessageAt
                context.insert(convo)
                for (index, m) in detail.messages.enumerated() {
                    let status = MessageStatus(rawValue: m.status) ?? .complete
                    let record = MessageRecord(id: m.id, role: MessageRole(rawValue: m.role) ?? .user, content: m.content,
                                               status: status == .streaming ? .stopped : status, sequence: index + 1,
                                               isMock: false, mode: m.mode.flatMap(AIMode.init(rawValue:)), now: m.createdAt)
                    record.citations = (m.citations ?? []).map(\.citation)
                    context.insert(record)
                    record.conversation = convo
                }
                added += 1
            }
            if added > 0 { try context.save() }
            lastError = nil
            return added
        } catch {
            lastError = error.localizedDescription
            return 0
        }
    }
}
