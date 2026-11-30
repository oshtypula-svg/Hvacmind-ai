import SwiftUI

/// Shown for sidebar destinations that are planned but not built yet.
/// States plainly what is coming instead of showing fake functionality.
struct PlannedFeatureView: View {
    let route: SidebarRoute
    let phase: String
    let detail: String

    var body: some View {
        ContentUnavailableView {
            Label(route.title, systemImage: route.symbol)
        } description: {
            VStack(spacing: 8) {
                Text(detail)
                Text("Planned for \(phase).").font(.footnote.weight(.semibold))
            }
        }
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
