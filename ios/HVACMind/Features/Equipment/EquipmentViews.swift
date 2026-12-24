import SwiftUI
import PhotosUI
import HVACMindCore

/// Equipment library: list, add by nameplate scan or by hand, edit, delete.
struct EquipmentListView: View {
    var onStartDiagnostic: (EquipmentItem) -> Void
    @Environment(AppDependencies.self) private var deps
    @State private var items: [EquipmentItem] = []
    @State private var loading = true
    @State private var error: String?
    @State private var editing: EquipmentDraft?
    @State private var showScanner = false

    var body: some View {
        Group {
            if deps.fieldDataNeedsSignIn {
                SignInRequiredView(feature: "the equipment library")
            } else if loading {
                ProgressView()
            } else if items.isEmpty {
                ContentUnavailableView {
                    Label("No equipment yet", systemImage: "shippingbox")
                } description: {
                    Text("Scan a nameplate or enter details by hand. You confirm every field before it is saved.")
                } actions: {
                    Button("Scan nameplate") { showScanner = true }.buttonStyle(.borderedProminent)
                    Button("Enter manually") { editing = EquipmentDraft(item: EquipmentItem(), isNew: true, source: .manual) }
                }
            } else {
                List {
                    if deps.equipment.isLocal {
                        Section { Text("Saved on this device only (offline prototype).").font(.footnote).foregroundStyle(.secondary) }
                    }
                    ForEach(items) { item in
                        NavigationLink {
                            EquipmentDetailView(item: item, onChanged: reload, onStartDiagnostic: onStartDiagnostic)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.displayName).font(.body.weight(.medium))
                                Text([item.equipmentType?.label, item.modelNumber, item.locationLabel].compactMap { $0 }.joined(separator: " · "))
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { items[$0].id }
                        Task { for id in ids { try? await deps.equipment.delete(id: id) }; await reload() }
                    }
                }
            }
        }
        .navigationTitle("Equipment library")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !deps.fieldDataNeedsSignIn {
                Menu {
                    Button { showScanner = true } label: { Label("Scan nameplate", systemImage: "text.viewfinder") }
                    Button { editing = EquipmentDraft(item: EquipmentItem(), isNew: true, source: .manual) } label: { Label("Enter manually", systemImage: "square.and.pencil") }
                } label: { Image(systemName: "plus") }
                .accessibilityLabel("Add equipment")
            }
        }
        .sheet(item: $editing) { draft in
            NavigationStack { EquipmentEditorView(draft: draft, onSaved: { Task { await reload() } }) }
        }
        .sheet(isPresented: $showScanner) {
            NavigationStack {
                NameplateScanView { draft in
                    showScanner = false
                    editing = draft
                }
            }
        }
        .alert("Couldn't load equipment", isPresented: .constant(error != nil)) {
            Button("OK") { error = nil }
        } message: { Text(error ?? "") }
        .task { await reload() }
    }

    private func reload() async {
        guard !deps.fieldDataNeedsSignIn else { loading = false; return }
        do { items = try await deps.equipment.list() } catch { self.error = error.localizedDescription }
        loading = false
    }
}

struct EquipmentDraft: Identifiable {
    var id: UUID { item.id }
    var item: EquipmentItem
    var isNew: Bool
    var source: FieldSource
    var warnings: [String] = []
}

/// Confirmation form. Scanned fields the reader was unsure about are flagged; nothing is saved
/// until the technician taps Save, which records the values as confirmed.
struct EquipmentEditorView: View {
    @State var draft: EquipmentDraft
    var onSaved: () -> Void
    @Environment(AppDependencies.self) private var deps
    @Environment(\.dismiss) private var dismiss
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        Form {
            if !draft.warnings.isEmpty {
                Section {
                    ForEach(draft.warnings, id: \.self) { w in
                        Label(w, systemImage: "exclamationmark.triangle").font(.footnote)
                    }
                }
            }
            Section("Identity") {
                TextField("Nickname (e.g. Rooftop 2)", text: binding(\.nickname))
                Picker("Type", selection: Binding(get: { draft.item.equipmentType }, set: { draft.item.equipmentType = $0 })) {
                    Text("Not set").tag(EquipmentType?.none)
                    ForEach(EquipmentType.allCases) { t in Text(t.label).tag(EquipmentType?.some(t)) }
                }
                fieldRow("Manufacturer", key: .manufacturer, text: binding(\.manufacturerName))
                fieldRow("Model number", key: .modelNumber, text: binding(\.modelNumber))
                    .textInputAutocapitalization(.characters)
                fieldRow("Serial number", key: .serialNumber, text: binding(\.serialNumber))
                    .textInputAutocapitalization(.characters)
                TextField("Location label (no street address)", text: binding(\.locationLabel))
            }
            Section {
                ForEach(NameplateFieldKey.allCases.filter { ![.manufacturer, .modelNumber, .serialNumber].contains($0) }) { key in
                    fieldRow(key.label, key: key, text: nameplateBinding(key))
                }
            } header: {
                Text("Nameplate")
            } footer: {
                Text("Values are stored as you confirm them here. HVACMind does not fill in values the plate doesn't show.")
            }
        }
        .navigationTitle(draft.isNew ? "Confirm equipment" : "Edit equipment")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }.disabled(saving)
            }
        }
        .alert("Couldn't save", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }

    @ViewBuilder
    private func fieldRow(_ title: String, key: NameplateFieldKey, text: Binding<String>) -> some View {
        let needsCheck = draft.item.nameplate.fields[key]?.needsCheck == true
        HStack {
            TextField(title, text: text)
            if needsCheck {
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
                    .accessibilityLabel("Check this value against the nameplate")
            }
        }
    }

    private func binding(_ path: WritableKeyPath<EquipmentItem, String?>) -> Binding<String> {
        Binding(get: { draft.item[keyPath: path] ?? "" }, set: { draft.item[keyPath: path] = $0.isEmpty ? nil : $0 })
    }

    private func nameplateBinding(_ key: NameplateFieldKey) -> Binding<String> {
        Binding(get: { draft.item.nameplate.fields[key]?.value ?? "" }, set: { newValue in
            let trimmed = newValue.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { draft.item.nameplate.fields[key] = nil; return }
            var f = draft.item.nameplate.fields[key] ?? NameplateField(value: trimmed)
            if f.value != trimmed { f.value = trimmed; f.source = .manual; f.confidence = 1 }
            draft.item.nameplate.fields[key] = f
        })
    }

    private func save() async {
        saving = true
        defer { saving = false }
        // Keep identity fields mirrored in the nameplate as confirmed values.
        for (key, value) in [(NameplateFieldKey.manufacturer, draft.item.manufacturerName), (.modelNumber, draft.item.modelNumber), (.serialNumber, draft.item.serialNumber)] {
            if let v = value, !v.isEmpty {
                var f = draft.item.nameplate.fields[key] ?? NameplateField(value: v)
                if f.value != v { f = NameplateField(value: v) }
                draft.item.nameplate.fields[key] = f
            } else { draft.item.nameplate.fields[key] = nil }
        }
        do {
            _ = try await deps.equipment.save(draft.item, isNew: draft.isNew, confirmed: true, source: draft.source)
            onSaved()
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

/// Take or choose a nameplate photo, read it on the device, then review the fields.
struct NameplateScanView: View {
    var onReviewed: (EquipmentDraft) -> Void
    @Environment(AppDependencies.self) private var deps
    @Environment(\.dismiss) private var dismiss
    @State private var showCamera = false
    @State private var photoItem: PhotosPickerItem?
    @State private var working = false
    @State private var error: String?

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "text.viewfinder").font(.system(size: 56)).foregroundStyle(.secondary)
            Text("Photograph the whole nameplate, straight on and in focus. Text is read on your phone; you check every field before saving.")
                .multilineTextAlignment(.center).padding(.horizontal)
            if working {
                ProgressView("Reading nameplate…")
            } else {
                if UIImagePickerController.isSourceTypeAvailable(.camera) {
                    Button { showCamera = true } label: { Label("Take photo", systemImage: "camera") }.buttonStyle(.borderedProminent)
                }
                PhotosPicker(selection: $photoItem, matching: .images) { Label("Choose from library", systemImage: "photo") }
            }
        }
        .padding()
        .navigationTitle("Scan nameplate")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        .fullScreenCover(isPresented: $showCamera) { CameraPicker { image in Task { await process(image) } }.ignoresSafeArea() }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) { await process(image) }
                else { error = "That photo couldn't be opened." }
            }
        }
        .alert("Couldn't read the nameplate", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }

    private func process(_ image: UIImage) async {
        working = true
        defer { working = false }
        do {
            let lines = try await TextRecognizer.recognize(image)
            guard !lines.isEmpty else { error = "No text was found. Try again closer and with more light."; return }
            let fields = NameplateParser.parse(lines)
            let review = try await deps.equipment.review(lines: lines.map(\.text), fields: fields)
            let f = review.fields.fields
            let item = EquipmentItem(manufacturerName: f[.manufacturer]?.value, modelNumber: f[.modelNumber]?.value,
                                     serialNumber: f[.serialNumber]?.value, nameplate: f)
            onReviewed(EquipmentDraft(item: item, isNew: true, source: .scan, warnings: review.warnings))
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct EquipmentDetailView: View {
    @State var item: EquipmentItem
    var onChanged: () async -> Void
    var onStartDiagnostic: (EquipmentItem) -> Void
    @Environment(AppDependencies.self) private var deps
    @Environment(\.dismiss) private var dismiss
    @State private var editing: EquipmentDraft?
    @State private var confirmDelete = false

    var body: some View {
        List {
            Section {
                row("Type", item.equipmentType?.label)
                row("Manufacturer", item.manufacturerName)
                row("Model", item.modelNumber)
                row("Serial", item.serialNumber)
                row("Location", item.locationLabel)
            }
            let plateKeys = NameplateFieldKey.allCases.filter { ![.manufacturer, .modelNumber, .serialNumber].contains($0) && item.nameplate.fields[$0] != nil }
            if !plateKeys.isEmpty {
                Section("Nameplate") {
                    ForEach(plateKeys) { key in
                        let field = item.nameplate.fields[key]
                        row(key.label, [field?.value, field?.unit].compactMap { $0 }.joined(separator: " "))
                    }
                }
            }
            Section {
                Button { onStartDiagnostic(item) } label: { Label("Start diagnostic session", systemImage: "stethoscope") }
                Button("Delete equipment", role: .destructive) { confirmDelete = true }
            }
        }
        .navigationTitle(item.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Edit") { editing = EquipmentDraft(item: item, isNew: false, source: .manual) } }
        .sheet(item: $editing) { d in
            NavigationStack { EquipmentEditorView(draft: d, onSaved: { Task { await refresh() } }) }
        }
        .confirmationDialog("Delete this equipment?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                Task { try? await deps.equipment.delete(id: item.id); await onChanged(); dismiss() }
            }
        }
    }

    private func refresh() async {
        if let fresh = try? await deps.equipment.list().first(where: { $0.id == item.id }) { item = fresh }
        await onChanged()
    }

    @ViewBuilder
    private func row(_ title: String, _ value: String?) -> some View {
        if let value, !value.isEmpty {
            LabeledContent(title, value: value).textSelection(.enabled)
        }
    }
}

struct SignInRequiredView: View {
    let feature: String
    var body: some View {
        ContentUnavailableView {
            Label("Sign in required", systemImage: "person.crop.circle.badge.exclamationmark")
        } description: {
            Text("Sign in with Apple in Account to use \(feature). Your data is stored in your account so it is available on all your devices.")
        }
    }
}
