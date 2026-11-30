import SwiftUI
import HVACMindCore

/// Composition root. Everything the UI needs from the outside world is injected here so
/// previews, tests and the Phase 2 remote provider can swap implementations.
@MainActor
@Observable
final class AppDependencies {
    let chatProvider: any ChatStreamingProvider
    let attachmentStore: AttachmentStore

    init(chatProvider: any ChatStreamingProvider, attachmentStore: AttachmentStore) {
        self.chatProvider = chatProvider
        self.attachmentStore = attachmentStore
    }

    /// Phase 1: mock provider only. No network, no API keys.
    static func live() -> AppDependencies {
        AppDependencies(chatProvider: MockChatProvider(), attachmentStore: AttachmentStore())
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
