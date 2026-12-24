import SwiftUI
import SwiftData
import HVACMindCore

/// Hosts the chat and the slide-over sidebar (phone layout). iPad will move to NavigationSplitView.
struct RootView: View {
    @Environment(AppDependencies.self) private var deps
    @Environment(\.modelContext) private var context
    @AppStorage(PreferenceKey.unitSystem) private var unitSystemRaw = UnitSystem.imperial.rawValue
    @AppStorage(PreferenceKey.defaultMode) private var defaultModeRaw = AIMode.ask.rawValue

    @State private var chat: ChatViewModel?
    @State private var chatKey = UUID()
    @State private var isSidebarOpen = false
    @State private var route: SidebarRoute?
    @State private var pendingEquipment: EquipmentItem?

    private var store: ConversationStore { ConversationStore(context: context, attachments: deps.attachmentStore, sync: deps.sync) }

    var body: some View {
        GeometryReader { geo in
            let drawerWidth = min(330, geo.size.width * 0.85)
            ZStack(alignment: .leading) {
                NavigationStack {
                    Group {
                        if let chat {
                            ChatScreen(model: chat, onOpenSidebar: openSidebar, onNewChat: newChat)
                                .id(chatKey)
                        } else {
                            Color.clear
                        }
                    }
                    .navigationDestination(item: $route) { destination in
                        RouteView(route: destination, pendingEquipment: $pendingEquipment,
                                  onDiscuss: discuss, onStartDiagnostic: startDiagnostic)
                    }
                }
                .offset(x: isSidebarOpen ? drawerWidth : 0)
                .allowsHitTesting(!isSidebarOpen)

                // Edge swipe to open.
                Color.clear
                    .frame(width: 16)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 20).onEnded { v in
                        if v.translation.width > 60 { openSidebar() }
                    })
                    .allowsHitTesting(!isSidebarOpen && route == nil)

                if isSidebarOpen {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .offset(x: drawerWidth)
                        .onTapGesture { closeSidebar() }
                        .accessibilityLabel("Close sidebar")
                        .accessibilityAddTraits(.isButton)
                }

                SidebarView(
                    currentConversationID: chat?.conversation?.id,
                    onSelect: open,
                    onNewChat: { newChat(); closeSidebar() },
                    onRoute: { r in closeSidebar(); route = r },
                    onDelete: delete
                )
                .frame(width: drawerWidth)
                .offset(x: isSidebarOpen ? 0 : -drawerWidth - 20)
                .gesture(DragGesture(minimumDistance: 20).onEnded { v in
                    if v.translation.width < -60 { closeSidebar() }
                })
                .accessibilityHidden(!isSidebarOpen)
            }
        }
        .onAppear { if chat == nil { newChat() } }
        .task(id: deps.account.userID) {
            // Download conversations from other devices after sign-in and on launch.
            if deps.account.isSignedIn, let sync = deps.sync { await sync.pullMissing(into: context) }
        }
    }

    private func makeModel(for convo: ConversationRecord?) -> ChatViewModel {
        let model = ChatViewModel(conversation: convo, store: store, provider: deps.chatProvider,
                                  defaultMode: AIMode(rawValue: defaultModeRaw) ?? .ask)
        model.unitSystem = UnitSystem(rawValue: unitSystemRaw) ?? .imperial
        return model
    }

    private func newChat() {
        chat?.stop()
        chat = makeModel(for: nil)
        chatKey = UUID()
    }

    /// Starts a new chat linked to a diagnostic session; the backend adds the session as context.
    private func discuss(_ session: DiagnosticSession) {
        newChat()
        chat?.linkedSessionID = session.id
        chat?.linkedEquipmentID = session.userEquipmentId
        chat?.linkedTitle = session.title
        chat?.selectMode(.diagnostic)
        route = nil
    }

    private func startDiagnostic(_ equipment: EquipmentItem) {
        pendingEquipment = equipment
        route = .diagnostics
    }

    private func open(_ convo: ConversationRecord) {
        chat?.stop()
        chat = makeModel(for: convo)
        chatKey = UUID()
        closeSidebar()
    }

    private func delete(_ convo: ConversationRecord) {
        let isCurrent = chat?.conversation?.id == convo.id
        if isCurrent { chat?.stop() }
        store.delete(convo)
        if isCurrent { newChat() }
    }

    private func openSidebar() {
        withAnimation(.snappy(duration: 0.28)) { isSidebarOpen = true }
    }

    private func closeSidebar() {
        withAnimation(.snappy(duration: 0.28)) { isSidebarOpen = false }
    }
}

private struct RouteView: View {
    let route: SidebarRoute
    @Binding var pendingEquipment: EquipmentItem?
    var onDiscuss: (DiagnosticSession) -> Void
    var onStartDiagnostic: (EquipmentItem) -> Void

    var body: some View {
        switch route {
        case .settings:
            SettingsView()
        case .diagnostics:
            DiagnosticsListView(onDiscuss: onDiscuss, pendingEquipment: $pendingEquipment)
        case .equipment:
            EquipmentListView(onStartDiagnostic: onStartDiagnostic)
        case .documents:
            PlannedFeatureView(route: route, phase: "a later release",
                               detail: "Browse and search the authorized manual library directly. Today, answers in chat already cite library pages when a matching manual is available.")
        case .tools:
            PlannedFeatureView(route: route, phase: "Phase 5",
                               detail: "Deterministic, unit-tested HVAC calculators: superheat, subcooling, Ohm's law, airflow, duct sizing and more.")
        case .account:
            AccountView()
        case .subscription:
            PlannedFeatureView(route: route, phase: "Phase 6",
                               detail: "Free and Pro plans through the App Store. Pricing and limits are not final.")
        }
    }
}
