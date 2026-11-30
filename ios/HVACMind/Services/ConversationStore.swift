import Foundation
import SwiftData
import HVACMindCore

/// All conversation persistence goes through here so attachment files are always cleaned up
/// together with their records.
@MainActor
struct ConversationStore {
    let context: ModelContext
    let attachments: AttachmentStore

    func createConversation(mode: AIMode = .ask) -> ConversationRecord {
        let convo = ConversationRecord(mode: mode)
        context.insert(convo)
        return convo
    }

    func rename(_ convo: ConversationRecord, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        convo.title = String(trimmed.prefix(200))
        convo.updatedAt = .now
        save()
    }

    func toggleSaved(_ convo: ConversationRecord) {
        convo.isSaved.toggle()
        save()
    }

    func delete(_ convo: ConversationRecord) {
        for message in convo.messages {
            for attachment in message.attachments { attachments.delete(fileName: attachment.fileName) }
        }
        context.delete(convo)
        save()
    }

    func deleteAll() throws {
        let all = try context.fetch(FetchDescriptor<ConversationRecord>())
        for convo in all { delete(convo) }
    }

    /// Removes messages from `message` onward (used by edit-and-resend and regenerate).
    func truncate(_ convo: ConversationRecord, from message: MessageRecord) {
        let ordered = convo.orderedMessages
        guard let index = ordered.firstIndex(where: { $0.id == message.id }) else { return }
        for m in ordered[index...] {
            for a in m.attachments { attachments.delete(fileName: a.fileName) }
            context.delete(m)
        }
        save()
    }

    /// Case-insensitive search over titles and message text. Local data only, so an in-memory
    /// scan is fine; the backend uses PostgreSQL full-text search once sync exists.
    func search(_ query: String, in conversations: [ConversationRecord]) -> [ConversationRecord] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return conversations }
        return conversations.filter { convo in
            convo.title.localizedCaseInsensitiveContains(q)
                || convo.messages.contains { $0.content.localizedCaseInsensitiveContains(q) }
        }
    }

    func save() {
        do { try context.save() } catch { assertionFailure("SwiftData save failed: \(error)") }
    }
}
