import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import HVACMindCore

struct ChatScreen: View {
    @Bindable var model: ChatViewModel
    var onOpenSidebar: () -> Void
    var onNewChat: () -> Void

    @Environment(AppDependencies.self) private var deps
    @FocusState private var composerFocused: Bool
    @State private var showCamera = false
    @State private var showPhotoPicker = false
    @State private var showPDFImporter = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showCalculatorNotice = false

    var body: some View {
        Group {
            if model.messages.isEmpty {
                HomeView(onAction: handle)
            } else {
                messageList
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.linkedSessionID != nil || model.linkedEquipmentID != nil {
                Label(model.linkedTitle.map { "Linked: \($0)" } ?? (model.linkedSessionID != nil ? "Linked to a diagnostic session" : "Linked to equipment"),
                      systemImage: "link")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ComposerView(model: model, focus: $composerFocused,
                         onCamera: { showCamera = true },
                         onPhotoLibrary: { showPhotoPicker = true },
                         onPDF: { showPDFImporter = true })
                .frame(maxWidth: .infinity)
        }
        .navigationTitle("HVACMind AI")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button(action: onOpenSidebar) {
                    Image(systemName: "line.3.horizontal").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Open sidebar")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(action: onNewChat) {
                    Image(systemName: "square.and.pencil").frame(width: 44, height: 44)
                }
                .accessibilityLabel("New conversation")
                .disabled(model.isStreaming)
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in add { try deps.attachmentStore.addImage(image, existingCount: model.pendingAttachments.count) } }
                .ignoresSafeArea()
        }
        .photosPicker(isPresented: $showPhotoPicker, selection: $photoItems,
                      maxSelectionCount: max(1, AttachmentPolicy.default.maxAttachmentsPerMessage - model.pendingAttachments.count),
                      matching: .images)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await loadPhotos(items) }
        }
        .fileImporter(isPresented: $showPDFImporter, allowedContentTypes: [.pdf], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    add { try deps.attachmentStore.addPDF(from: url, existingCount: model.pendingAttachments.count) }
                }
            case .failure(let error):
                model.errorMessage = error.localizedDescription
            }
        }
        .alert("Calculators are coming", isPresented: $showCalculatorNotice) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("HVAC calculations will use dedicated, tested calculation functions instead of AI arithmetic. They arrive in a later phase.")
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { model.errorMessage != nil && !model.isStreaming },
            set: { if !$0 { model.errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var messageList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    let messages = model.messages
                    let lastAssistantID = messages.last(where: { $0.role == .assistant })?.id
                    ForEach(messages) { message in
                        MessageRow(message: message, isLastAssistant: message.id == lastAssistantID, model: model)
                            .id(message.id)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .frame(maxWidth: Theme.contentMaxWidth)
                .padding(.horizontal, 16)
                .padding(.top, 12)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .defaultScrollAnchor(.bottom)
            .onChange(of: model.messages.count) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) }
            }
            .onChange(of: model.messages.last?.content.count ?? 0) { _, _ in
                if model.isStreaming { proxy.scrollTo("bottom", anchor: .bottom) }
            }
        }
    }

    @MainActor
    private func handle(_ action: SuggestedAction) {
        switch action {
        case .diagnose:
            model.selectMode(.diagnostic)
            model.draft = "Help me diagnose "
            composerFocused = true
        case .manual:
            model.selectMode(.research)
            model.researchEnabled = true
            model.draft = "Find the service manual for "
            composerFocused = true
        case .nameplate:
            model.draft = "Here is the equipment nameplate."
            if UIImagePickerController.isSourceTypeAvailable(.camera) { showCamera = true } else { showPhotoPicker = true }
        case .photo:
            showPhotoPicker = true
        case .learn:
            model.selectMode(.learning)
            model.draft = "Teach me "
            composerFocused = true
        case .calculate:
            showCalculatorNotice = true
        }
    }

    @MainActor
    private func add(_ make: () throws -> PendingAttachment) {
        do {
            model.addAttachment(try make())
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }

    @MainActor
    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            do {
                guard let data = try await item.loadTransferable(type: Data.self), let image = UIImage(data: data) else {
                    model.errorMessage = "That photo couldn't be loaded."
                    continue
                }
                add { try deps.attachmentStore.addImage(image, existingCount: model.pendingAttachments.count) }
            } catch {
                model.errorMessage = error.localizedDescription
            }
        }
    }
}
