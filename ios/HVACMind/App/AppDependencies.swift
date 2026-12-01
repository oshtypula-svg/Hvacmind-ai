import SwiftUI
import HVACMindCore

/// Composition root. Everything the UI needs from the outside world is injected here so
/// previews and tests can swap implementations.
@MainActor
@Observable
final class AppDependencies {
    let chatProvider: any ChatStreamingProvider
    let attachmentStore: AttachmentStore
    let account: AccountModel
    let sync: ConversationSync?

    init(chatProvider: any ChatStreamingProvider, attachmentStore: AttachmentStore, account: AccountModel, sync: ConversationSync?) {
        self.chatProvider = chatProvider
        self.attachmentStore = attachmentStore
        self.account = account
        self.sync = sync
    }

    /// Uses the HVACMind backend when Config/Backend.xcconfig is filled in; otherwise (and in UI tests)
    /// the clearly labelled local mock. The app never holds an AI vendor key either way.
    static func live() -> AppDependencies {
        let uiTesting = ProcessInfo.processInfo.arguments.contains("-uiTesting")
        let info = Bundle.main.infoDictionary ?? [:]
        guard !uiTesting,
              let config = BackendConfig(apiHost: info["HVACMindAPIHost"] as? String,
                                         supabaseRef: info["HVACMindSupabaseRef"] as? String,
                                         publishableKey: info["HVACMindSupabasePublishableKey"] as? String) else {
            return AppDependencies(chatProvider: MockChatProvider(), attachmentStore: AttachmentStore(),
                                   account: AccountModel(manager: nil), sync: nil)
        }
        let http = URLSessionHTTPClient()
        let manager = AuthSessionManager(client: SupabaseAuthClient(config: config, http: http), storage: KeychainSessionStore())
        let token: @Sendable () async throws -> String = { try await manager.accessToken() }
        let account = AccountModel(manager: manager)
        let api = HVACMindAPI(baseURL: config.apiBaseURL, http: http, accessToken: token)
        return AppDependencies(chatProvider: RemoteChatProvider(baseURL: config.apiBaseURL, http: http, accessToken: token),
                               attachmentStore: AttachmentStore(), account: account,
                               sync: ConversationSync(api: api, account: account))
    }
}

/// User preferences stored with @AppStorage (non-sensitive values only; secrets go in the Keychain).
enum PreferenceKey {
    static let appearance = "pref.appearance"
    static let unitSystem = "pref.unitSystem"
    static let defaultMode = "pref.defaultMode"
}

enum AppearancePreference: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var displayName: String { rawValue.capitalized }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
