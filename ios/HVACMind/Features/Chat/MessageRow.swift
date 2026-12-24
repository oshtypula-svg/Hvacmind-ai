import SwiftUI
import UIKit
import HVACMindCore

struct MessageRow: View {
    let message: MessageRecord
    let isLastAssistant: Bool
    let model: ChatViewModel
    @Environment(AppDependencies.self) private var deps

    var body: some View {
        switch message.role {
        case .user: userBubble
        case .assistant: assistantBody
        }
    }

    // MARK: User

    private var userBubble: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if !message.attachments.isEmpty {
                AttachmentStrip(attachments: message.attachments.sorted { $0.createdAt < $1.createdAt }, store: deps.attachmentStore)
            }
            if !message.content.isEmpty {
                Text(message.content)
                    .textSelection(.enabled)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: Theme.cornerRadius).fill(Theme.accent.opacity(0.14)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.leading, 48)
        .contextMenu {
            Button { UIPasteboard.general.string = message.content } label: { Label("Copy", systemImage: "doc.on.doc") }
            Button { model.beginEditing(message) } label: { Label("Edit message", systemImage: "pencil") }
                .disabled(model.isStreaming)
        }
    }

    // MARK: Assistant

    private var assistantBody: some View {
        VStack(alignment: .leading, spacing: 10) {
            if message.isMock {
                Label("Mock provider", systemImage: "hammer")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
                    .accessibilityLabel("This reply came from the development mock provider")
            }
            if message.content.isEmpty && message.status == .streaming {
                TypingIndicator()
            } else {
                MarkdownView(text: message.content)
            }
            let citations = message.citations
            if !citations.isEmpty {
                SourcesView(citations: citations)
            }
            switch message.status {
            case .stopped:
                Text("Stopped").font(.footnote).foregroundStyle(.secondary)
            case .error:
                Label(message.errorMessage ?? "Something went wrong.", systemImage: "exclamationmark.triangle")
                    .font(.footnote).foregroundStyle(.red)
            default:
                EmptyView()
            }
            if message.status != .streaming {
                actionBar
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var actionBar: some View {
        HStack(spacing: 0) {
            SmallAction(systemName: "doc.on.doc", label: "Copy") { UIPasteboard.general.string = message.content }
            ShareLink(item: message.content) {
                Image(systemName: "square.and.arrow.up").frame(width: 40, height: 40)
            }
            .accessibilityLabel("Share")
            if isLastAssistant {
                SmallAction(systemName: "arrow.clockwise", label: "Regenerate") { model.regenerate(message) }
                    .disabled(model.isStreaming)
            }
            SmallAction(systemName: message.feedback == 1 ? "hand.thumbsup.fill" : "hand.thumbsup", label: "Good response") {
                model.setFeedback(1, for: message)
            }
            SmallAction(systemName: message.feedback == -1 ? "hand.thumbsdown.fill" : "hand.thumbsdown", label: "Bad response") {
                model.setFeedback(-1, for: message)
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }
}

private struct SmallAction: View {
    let systemName: String
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName).frame(width: 40, height: 40).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct TypingIndicator: View {
    @State private var phase = 0.0

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3) { i in
                Circle()
                    .fill(Color.secondary)
                    .frame(width: 7, height: 7)
                    .opacity(0.35 + 0.65 * abs(sin(phase + Double(i) * 0.6)))
            }
        }
        .frame(height: 24)
        .onAppear {
            withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) { phase = .pi }
        }
        .accessibilityLabel("Generating response")
    }
}

/// Thumbnails for sent attachments.
struct AttachmentStrip: View {
    let attachments: [AttachmentRecord]
    let store: AttachmentStore

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(attachments) { a in
                    AttachmentThumb(kind: a.kind, title: a.displayName, detail: a.pageCount.map { "\($0) pages" },
                                    image: a.kind == .image ? store.image(fileName: a.fileName) : nil)
                }
            }
        }
    }
}

struct AttachmentThumb: View {
    let kind: AttachmentKind
    let title: String
    let detail: String?
    let image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
                    .frame(width: 72, height: 72)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.smallCornerRadius))
            } else {
                HStack(spacing: 8) {
                    Image(systemName: kind == .pdf ? "doc.richtext" : "photo").font(.title3).foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.footnote.weight(.medium)).lineLimit(1)
                        if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
                    }
                }
                .padding(10)
                .frame(maxWidth: 200, minHeight: 72)
                .background(RoundedRectangle(cornerRadius: Theme.smallCornerRadius).fill(Color.secondary.opacity(0.10)))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(kind == .pdf ? "PDF \(title)" : "Photo")
    }
}

/// Expandable list of the documents a reply cited. Every entry comes from a document the
/// backend retrieved for this answer; numbers match the [n] markers in the text.
struct SourcesView: View {
    let citations: [Citation]
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(citations, id: \.ordinal) { c in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("[\(c.ordinal)]").font(.footnote.monospacedDigit().weight(.semibold))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(c.referenceLine).font(.footnote)
                            if let url = c.sourceURL {
                                Link("Open source", destination: url).font(.footnote)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.top, 6)
        } label: {
            Label(citations.count == 1 ? "1 source" : "\(citations.count) sources", systemImage: "book.closed")
                .font(.footnote.weight(.semibold))
        }
        .tint(.secondary)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: Theme.cornerRadius).fill(Color.secondary.opacity(0.08)))
    }
}
