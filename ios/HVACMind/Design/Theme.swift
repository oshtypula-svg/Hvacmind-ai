import SwiftUI

/// Design tokens. Colors come from the asset catalog so light/dark variants live in one place.
enum Theme {
    /// Professional blue. Light: #1E5FD9, dark: #5B9BFF (see Assets.xcassets/AccentColor).
    static let accent = Color("AccentColor")
    /// Composer and card surface.
    static let surface = Color("BrandSurface")
    static let secondaryText = Color.secondary

    static let cornerRadius: CGFloat = 20
    static let smallCornerRadius: CGFloat = 12
    /// Minimum touch target for gloved/outdoor use (Apple HIG minimum is 44).
    static let minTouch: CGFloat = 48
    static let contentMaxWidth: CGFloat = 760
}

/// A round icon button with a large hit area.
struct IconButton: View {
    let systemName: String
    let accessibilityLabel: String
    var prominent = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 18, weight: .semibold))
                .frame(width: Theme.minTouch, height: Theme.minTouch)
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .background {
                    if prominent { Circle().fill(Theme.accent).frame(width: 38, height: 38) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Small capsule used for mode and research chips.
struct Chip: View {
    let title: String
    let systemImage: String
    var isOn = false

    var body: some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .foregroundStyle(isOn ? Theme.accent : Color.primary)
            .background(Capsule().fill(isOn ? Theme.accent.opacity(0.14) : Color.secondary.opacity(0.10)))
            .contentShape(Capsule())
    }
}
