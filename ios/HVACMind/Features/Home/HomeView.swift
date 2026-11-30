import SwiftUI
import HVACMindCore

enum SuggestedAction: String, CaseIterable, Identifiable {
    case diagnose, manual, nameplate, photo, learn, calculate
    var id: String { rawValue }

    var title: String {
        switch self {
        case .diagnose: "Diagnose equipment"
        case .manual: "Find a service manual"
        case .nameplate: "Scan equipment nameplate"
        case .photo: "Analyze a photo"
        case .learn: "Learn HVAC"
        case .calculate: "Perform calculations"
        }
    }

    var subtitle: String {
        switch self {
        case .diagnose: "Step-by-step troubleshooting"
        case .manual: "Manufacturer documentation"
        case .nameplate: "Capture model and serial"
        case .photo: "Boards, wiring, error displays"
        case .learn: "Lessons and quizzes"
        case .calculate: "Superheat, airflow, Ohm's law"
        }
    }

    var symbol: String {
        switch self {
        case .diagnose: "stethoscope"
        case .manual: "book.closed"
        case .nameplate: "barcode.viewfinder"
        case .photo: "camera.viewfinder"
        case .learn: "graduationcap"
        case .calculate: "function"
        }
    }
}

struct HomeView: View {
    var onAction: (SuggestedAction) -> Void

    private let columns = [GridItem(.adaptive(minimum: 160), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                VStack(spacing: 10) {
                    Image(systemName: "wind")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .accessibilityHidden(true)
                    Text("What are we working on?")
                        .font(.title2.weight(.semibold))
                        .multilineTextAlignment(.center)
                    Text("Your senior technician. Always available.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.top, 40)

                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(SuggestedAction.allCases) { action in
                        Button { onAction(action) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Image(systemName: action.symbol)
                                    .font(.title3)
                                    .foregroundStyle(Theme.accent)
                                Text(action.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)
                                Text(action.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, minHeight: 104, alignment: .topLeading)
                            .padding(14)
                            .background(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).fill(Theme.surface))
                            .overlay(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous).stroke(Color.secondary.opacity(0.15)))
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(action.subtitle)
                    }
                }
                .frame(maxWidth: Theme.contentMaxWidth)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
    }
}
