import SwiftUI
import SwiftData

@main
struct HVACMindApp: App {
    @State private var dependencies = AppDependencies.live()
    @AppStorage(PreferenceKey.appearance) private var appearance: String = AppearancePreference.system.rawValue

    private let container: ModelContainer = {
        // UI tests launch with -uiTesting so they start from an empty, throwaway store.
        let inMemory = ProcessInfo.processInfo.arguments.contains("-uiTesting")
        do {
            return try PersistenceSchema.makeContainer(inMemory: inMemory)
        } catch {
            // A corrupt store must not brick the app; fall back to memory and surface it in logs.
            print("HVACMind: persistent store unavailable, using in-memory store: \(error)")
            // swiftlint:disable:next force_try
            return try! PersistenceSchema.makeContainer(inMemory: true)
        }
    }()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(dependencies)
                .preferredColorScheme(AppearancePreference(rawValue: appearance)?.colorScheme)
                .tint(Theme.accent)
        }
        .modelContainer(container)
    }
}
