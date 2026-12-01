import SwiftUI
import SwiftData

enum SidebarRoute: String, Hashable, Identifiable, CaseIterable {
    case diagnostics, equipment, documents, tools, settings, account, subscription
    var id: String { rawValue }

    var title: String {
        switch self {
        case .diagnostics: "Diagnostic sessions"
        case .equipment: "Equipment library"
        case .documents: "Technical documents"
        case .tools: "HVAC tools"
        case .settings: "Settings"
        case .account: "Account"
        case .subscription: "Subscription"
        }
    }

    var symbol: String {
        switch self {
        case .diagnostics: "stethoscope"
        case .equipment: "shippingbox"
        case .documents: "doc.text"
        case .tools: "wrench.and.screwdriver"
        case .settings: "gearshape"
        case .account: "person.crop.circle"
        case .subscription: "creditcard"
        }
    }
}

struct SidebarView: View {
    let currentConversationID: UUID?
    var onSelect: (ConversationRecord) -> Void
    var onNewChat: () -> Void
    var onRoute: (SidebarRoute) -> Void
    var onDelete: (ConversationRecord) -> Void

    @Environment(\.modelContext) private var context
    @Environment(AppDependencies.self) private var deps
    @Query(sort: \ConversationRecord.updatedAt, order: .reverse) private var conversations: [ConversationRecord]
    @State private var query = ""
    @State private var renaming: ConversationRecord?
    @State private var renameText = ""
    @State private var pendingDelete: ConversationRecord?

    private var store: ConversationStore { ConversationStore(context: context, attachments: deps.attachmentStore, sync: deps.sync) }

    private var visible: [ConversationRecord] {
        store.search(query, in: conversations.filter { !$0.messages.isEmpty })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("HVACMind AI").font(.title3.weight(.bold))
                Spacer()
                Button(action: onNewChat) {
                    Image(systemName: "square.and.pencil").frame(width: 44, height: 44)
                }
                .accessibilityLabel("New chat")
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search conversations", text: $query)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .background(RoundedRectangle(cornerRadius: Theme.smallCornerRadius).fill(Color.secondary.opacity(0.10)))
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            List {
                Section {
                    Button(action: onNewChat) { Label("New chat", systemImage: "plus.bubble") }
                }

                let saved = visible.filter(\.isSaved)
                if !saved.isEmpty {
                    Section("Saved") {
                        ForEach(saved) { row($0) }
                    }
                }

                Section(query.isEmpty ? "Recent" : "Results") {
                    let recent = visible.filter { !$0.isSaved }
                    if recent.isEmpty {
                        Text(query.isEmpty ? "No conversations yet" : "No matches")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(recent) { row($0) }
                }

                Section("Workspace") {
                    ForEach([SidebarRoute.diagnostics, .equipment, .documents, .tools]) { route in
                        Button { onRoute(route) } label: { Label(route.title, systemImage: route.symbol) }
                    }
                }

                Section {
                    ForEach([SidebarRoute.settings, .account, .subscription]) { route in
                        Button { onRoute(route) } label: { Label(route.title, systemImage: route.symbol) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .foregroundStyle(.primary)
        }
        .background(Color(.systemGroupedBackground))
        .alert("Rename conversation", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $renameText)
            Button("Save") {
                if let r = renaming { store.rename(r, to: renameText) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("Delete this conversation?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let c = pendingDelete { onDelete(c) }
                pendingDelete = nil
            }
        } message: {
            Text("Messages and attachments in it are permanently removed from this device.")
        }
    }

    private func row(_ convo: ConversationRecord) -> some View {
        Button { onSelect(convo) } label: {
            HStack {
                Image(systemName: convo.mode.symbolName).foregroundStyle(Theme.accent).frame(width: 22)
                Text(convo.title).lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(minHeight: 36)
        }
        .listRowBackground(convo.id == currentConversationID ? Theme.accent.opacity(0.12) : Color(.secondarySystemGroupedBackground))
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { pendingDelete = convo } label: { Label("Delete", systemImage: "trash") }
        }
        .swipeActions(edge: .leading) {
            Button { store.toggleSaved(convo) } label: { Label(convo.isSaved ? "Unsave" : "Save", systemImage: convo.isSaved ? "bookmark.slash" : "bookmark") }
                .tint(Theme.accent)
        }
        .contextMenu {
            Button { renameText = convo.title; renaming = convo } label: { Label("Rename", systemImage: "pencil") }
            Button { store.toggleSaved(convo) } label: { Label(convo.isSaved ? "Remove from saved" : "Save", systemImage: "bookmark") }
            Button(role: .destructive) { pendingDelete = convo } label: { Label("Delete", systemImage: "trash") }
        }
    }
}
