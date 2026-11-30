import SwiftUI
import UIKit
import HVACMindCore

struct ComposerView: View {
    @Bindable var model: ChatViewModel
    var focus: FocusState<Bool>.Binding
    var onCamera: () -> Void
    var onPhotoLibrary: () -> Void
    var onPDF: () -> Void
    @Environment(AppDependencies.self) private var deps
    @State private var showDictationTip = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.editingMessageID != nil {
                HStack {
                    Label("Editing message", systemImage: "pencil").font(.footnote.weight(.medium))
                    Spacer()
                    Button("Cancel") { model.cancelEditing() }.font(.footnote)
                }
                .foregroundStyle(Theme.accent)
            }

            if let suggestion = model.suggestedMode {
                Button {
                    model.selectMode(suggestion.mode)
                } label: {
                    Label("Switch to \(suggestion.mode.displayName) mode? \(suggestion.reason)", systemImage: "sparkles")
                        .font(.footnote)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Theme.accent)
            }

            if !model.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(model.pendingAttachments) { a in
                            AttachmentThumb(kind: a.kind, title: a.displayName, detail: a.pageCount.map { "\($0) pages" },
                                            image: a.kind == .image ? deps.attachmentStore.image(fileName: a.fileName) : nil)
                                .overlay(alignment: .topTrailing) {
                                    Button { model.removePendingAttachment(a) } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(.white, .black.opacity(0.6))
                                            .font(.title3)
                                            .frame(width: 32, height: 32)
                                    }
                                    .accessibilityLabel("Remove attachment")
                                    .offset(x: 6, y: -6)
                                }
                        }
                    }
                    .padding(.top, 6)
                }
            }

            TextField("Describe the equipment or problem…", text: $model.draft, axis: .vertical)
                .lineLimit(1...6)
                .focused(focus)
                .font(.body)
                .padding(.horizontal, 4)
                .submitLabel(.return)
                .accessibilityLabel("Message")

            HStack(spacing: 4) {
                Menu {
                    Button { onCamera() } label: { Label("Camera", systemImage: "camera") }
                        .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
                    Button { onPhotoLibrary() } label: { Label("Photo library", systemImage: "photo.on.rectangle") }
                    Button { onPDF() } label: { Label("PDF document", systemImage: "doc.richtext") }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: Theme.minTouch, height: Theme.minTouch)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Add attachment")
                .disabled(model.pendingAttachments.count >= AttachmentPolicy.default.maxAttachmentsPerMessage)

                Menu {
                    ForEach(AIMode.allCases) { mode in
                        Button {
                            model.selectMode(mode)
                        } label: {
                            Label(mode.isAvailable ? mode.displayName : "\(mode.displayName) (coming soon)", systemImage: mode.symbolName)
                        }
                        .disabled(!mode.isAvailable)
                    }
                } label: {
                    Chip(title: model.mode.displayName, systemImage: model.mode.symbolName, isOn: model.modeIsManual)
                }
                .accessibilityLabel("Mode: \(model.mode.displayName)")

                Button {
                    model.researchEnabled.toggle()
                } label: {
                    Chip(title: "Research", systemImage: "globe", isOn: model.researchEnabled)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(model.researchEnabled ? .isSelected : [])

                Spacer(minLength: 0)

                IconButton(systemName: "mic", accessibilityLabel: "Dictate") {
                    focus.wrappedValue = true
                    showDictationTip = true
                }
                .popover(isPresented: $showDictationTip) {
                    Text("Tap the microphone on the keyboard to dictate. Hands-free voice mode is planned for a later phase.")
                        .font(.footnote)
                        .padding()
                        .presentationCompactAdaptation(.popover)
                }

                if model.isStreaming {
                    IconButton(systemName: "stop.fill", accessibilityLabel: "Stop generating", prominent: true) { model.stop() }
                } else {
                    IconButton(systemName: "arrow.up", accessibilityLabel: "Send", prominent: true) {
                        model.send()
                    }
                    .disabled(!model.canSend)
                    .opacity(model.canSend ? 1 : 0.4)
                }
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: Theme.cornerRadius + 4, style: .continuous)
                .fill(Theme.surface)
                .shadow(color: .black.opacity(0.08), radius: 12, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cornerRadius + 4, style: .continuous)
                .stroke(Color.secondary.opacity(0.18))
        )
        .frame(maxWidth: Theme.contentMaxWidth)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }
}
