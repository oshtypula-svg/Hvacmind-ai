import SwiftUI
import HVACMindCore

/// Diagnostic sessions: a structured record of symptoms, tests, measurements and findings.
/// The derived state (confirmed findings, possible causes, assumptions, tests still needed)
/// comes only from what the technician recorded. Nothing is filled in automatically.
struct DiagnosticsListView: View {
    var onDiscuss: (DiagnosticSession) -> Void
    @Binding var pendingEquipment: EquipmentItem?
    @Environment(AppDependencies.self) private var deps
    @State private var sessions: [DiagnosticSession] = []
    @State private var loading = true
    @State private var error: String?
    @State private var showNew = false
    @State private var newFromEquipment: EquipmentItem?
    @State private var openedID: UUID?

    var body: some View {
        Group {
            if deps.fieldDataNeedsSignIn {
                SignInRequiredView(feature: "diagnostic sessions")
            } else if loading {
                ProgressView()
            } else if sessions.isEmpty {
                ContentUnavailableView {
                    Label("No diagnostic sessions", systemImage: "stethoscope")
                } description: {
                    Text("Start a session to record symptoms, tests and readings step by step, then discuss it with HVACMind.")
                } actions: {
                    Button("New session") { showNew = true }.buttonStyle(.borderedProminent)
                }
            } else {
                List {
                    if deps.diagnostics.isLocal {
                        Section { Text("Saved on this device only (offline prototype).").font(.footnote).foregroundStyle(.secondary) }
                    }
                    ForEach(sessions) { s in
                        NavigationLink {
                            DiagnosticSessionView(sessionID: s.id, onDiscuss: onDiscuss, onChanged: { await reload() })
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).font(.body.weight(.medium)).lineLimit(2)
                                Text("\(s.status.rawValue.capitalized) · \(s.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }
        .navigationDestination(item: $openedID) { id in
            DiagnosticSessionView(sessionID: id, onDiscuss: onDiscuss, onChanged: { await reload() })
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !deps.fieldDataNeedsSignIn {
                Button { showNew = true } label: { Image(systemName: "plus") }.accessibilityLabel("New diagnostic session")
            }
        }
        .sheet(isPresented: $showNew) {
            NavigationStack {
                NewSessionView(equipment: newFromEquipment) { created in
                    showNew = false
                    newFromEquipment = nil
                    Task { await reload() }
                    openedID = created.id
                }
            }
        }
        .alert("Couldn't load sessions", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
        .task { await reload() }
        .onChange(of: pendingEquipment, initial: true) { _, item in
            guard let item else { return }
            newFromEquipment = item
            pendingEquipment = nil
            showNew = true
        }
    }

    private func reload() async {
        guard !deps.fieldDataNeedsSignIn else { loading = false; return }
        do { sessions = try await deps.diagnostics.list() } catch { self.error = error.localizedDescription }
        loading = false
    }
}

struct NewSessionView: View {
    var equipment: EquipmentItem?
    var onCreated: (DiagnosticSession) -> Void
    @Environment(AppDependencies.self) private var deps
    @Environment(\.dismiss) private var dismiss
    @State private var equipmentType = ""
    @State private var manufacturer = ""
    @State private var model = ""
    @State private var symptoms = ""
    @State private var codes = ""
    @State private var saving = false
    @State private var error: String?

    var body: some View {
        Form {
            if let equipment {
                Section("Equipment") { Text(equipment.displayName) }
            } else {
                Section("Equipment (optional)") {
                    TextField("Type (e.g. heat pump)", text: $equipmentType)
                    TextField("Manufacturer", text: $manufacturer)
                    TextField("Model number", text: $model).textInputAutocapitalization(.characters)
                }
            }
            Section {
                TextField("Symptoms, one per line", text: $symptoms, axis: .vertical).lineLimit(3...8)
            } header: { Text("Reported symptoms") }
            Section {
                TextField("Fault codes as shown on the unit, one per line", text: $codes, axis: .vertical).lineLimit(1...5)
                    .textInputAutocapitalization(.characters)
            } header: { Text("Fault codes") } footer: {
                Text("Record codes exactly as displayed. Meanings depend on the manufacturer's documentation for this model.")
            }
        }
        .navigationTitle("New session")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Start") { Task { await create() } }.disabled(saving || lines(symptoms).isEmpty)
            }
        }
        .alert("Couldn't start the session", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }

    private func lines(_ s: String) -> [String] {
        s.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private func create() async {
        saving = true
        defer { saving = false }
        let draft = DiagnosticSession(userEquipmentId: equipment?.id,
                                      equipmentType: equipment?.equipmentType?.rawValue ?? nonEmpty(equipmentType),
                                      manufacturerName: equipment?.manufacturerName ?? nonEmpty(manufacturer),
                                      modelNumber: equipment?.modelNumber ?? nonEmpty(model),
                                      reportedSymptoms: lines(symptoms), faultCodes: lines(codes))
        do { onCreated(try await deps.diagnostics.create(draft)) } catch { self.error = error.localizedDescription }
    }

    private func nonEmpty(_ s: String) -> String? {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }
}

struct DiagnosticSessionView: View {
    let sessionID: UUID
    var onDiscuss: (DiagnosticSession) -> Void
    var onChanged: () async -> Void
    @Environment(AppDependencies.self) private var deps
    @AppStorage(PreferenceKey.unitSystem) private var unitSystemRaw = UnitSystem.imperial.rawValue
    @State private var session: DiagnosticSession?
    @State private var error: String?
    @State private var showStep = false
    @State private var showMeasurement = false
    @State private var showResolve = false
    @State private var resultFor: DiagnosticStep?

    var body: some View {
        Group {
            if let session {
                content(session)
            } else {
                ProgressView()
            }
        }
        .navigationTitle("Session")
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .sheet(isPresented: $showStep) {
            NavigationStack { AddStepView(sessionID: sessionID) { Task { await reload() } } }
        }
        .sheet(isPresented: $showMeasurement) {
            NavigationStack {
                AddMeasurementView(sessionID: sessionID, unitSystem: UnitSystem(rawValue: unitSystemRaw) ?? .imperial) { Task { await reload() } }
            }
        }
        .sheet(item: $resultFor) { step in
            NavigationStack { StepResultView(sessionID: sessionID, step: step) { Task { await reload() } } }
        }
        .sheet(isPresented: $showResolve) {
            NavigationStack { ResolveSessionView(sessionID: sessionID) { Task { await reload(); await onChanged() } } }
        }
        .alert("Something went wrong", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }

    @ViewBuilder
    private func content(_ s: DiagnosticSession) -> some View {
        let state = s.state
        let isOpen = s.status == .open
        List {
            Section {
                Text(s.title).font(.headline)
                if !s.reportedSymptoms.isEmpty { LabeledContent("Symptoms", value: s.reportedSymptoms.joined(separator: "; ")) }
                if !s.faultCodes.isEmpty { LabeledContent("Fault codes", value: s.faultCodes.joined(separator: ", ")) }
                LabeledContent("Status", value: s.status.rawValue.capitalized)
                if let repair = s.finalRepair { LabeledContent("Final repair", value: repair) }
                if let outcome = s.repairOutcome { LabeledContent("Outcome", value: outcome.label) }
            }
            Section {
                Button { onDiscuss(s) } label: { Label("Discuss in chat", systemImage: "bubble.left.and.text.bubble.right") }
            } footer: {
                Text("The chat sees this session's symptoms, codes, steps and readings. It does not see the serial number.")
            }
            Section("Summary of what you recorded") {
                summaryRow("Confirmed findings", state.confirmedFindings)
                summaryRow("Possible causes", state.possibleCauses.map(\.cause))
                summaryRow("Unverified assumptions", state.unverifiedAssumptions)
                summaryRow("Tests still needed", state.requiredTests.map { $0.purpose.isEmpty ? $0.test : "\($0.test) (\($0.purpose))" })
            }
            Section("Steps") {
                ForEach(s.steps ?? []) { step in
                    Button { if isOpen { resultFor = step } } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(step.stepIndex). \(step.kind.label): \(step.description)").foregroundStyle(.primary)
                            if let r = step.result { Text("Result: \(r)").font(.footnote).foregroundStyle(.secondary) }
                            if let f = step.findingStatus { Text(f.label).font(.caption.weight(.semibold)).foregroundStyle(.secondary) }
                        }
                    }
                    .disabled(!isOpen)
                }
                if isOpen { Button { showStep = true } label: { Label("Add step", systemImage: "plus") } }
            }
            Section("Measurements") {
                ForEach(s.measurements ?? []) { m in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.display)
                        Text([m.measurementPoint, m.measuredAt.formatted(date: .omitted, time: .shortened)].compactMap { $0 }.joined(separator: " · "))
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                if isOpen { Button { showMeasurement = true } label: { Label("Add reading", systemImage: "gauge.with.dots.needle.33percent") } }
            }
            Section {
                if isOpen {
                    Button("Resolve session") { showResolve = true }
                    Button("Abandon session", role: .destructive) { Task { await setStatus(.abandoned) } }
                } else if s.status == .abandoned {
                    Button("Reopen session") { Task { await setStatus(.open) } }
                }
            }
        }
    }

    @ViewBuilder
    private func summaryRow(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            if items.isEmpty {
                Text("None recorded").font(.footnote).foregroundStyle(.secondary)
            } else {
                ForEach(items, id: \.self) { Text("• \($0)").font(.footnote) }
            }
        }
    }

    private func reload() async {
        do { session = try await deps.diagnostics.get(id: sessionID) } catch { self.error = error.localizedDescription }
    }

    private func setStatus(_ status: SessionStatus) async {
        do { try await deps.diagnostics.setStatus(sessionID: sessionID, status); await reload(); await onChanged() }
        catch { self.error = error.localizedDescription }
    }
}

struct AddStepView: View {
    let sessionID: UUID
    var onSaved: () -> Void
    @Environment(AppDependencies.self) private var deps
    @Environment(\.dismiss) private var dismiss
    @State private var kind: StepKind = .test
    @State private var description = ""
    @State private var purpose = ""
    @State private var finding: FindingStatus?
    @State private var error: String?

    var body: some View {
        Form {
            Picker("Kind", selection: $kind) { ForEach(StepKind.allCases) { Text($0.label).tag($0) } }
            TextField("What was checked or observed", text: $description, axis: .vertical)
            TextField("Purpose (optional)", text: $purpose)
            Picker("Finding", selection: $finding) {
                Text("None yet").tag(FindingStatus?.none)
                ForEach(FindingStatus.allCases) { Text($0.label).tag(FindingStatus?.some($0)) }
            }
        }
        .navigationTitle("Add step")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") {
                    Task {
                        do {
                            try await deps.diagnostics.addStep(sessionID: sessionID, kind: kind, description: description.trimmingCharacters(in: .whitespaces),
                                                               purpose: purpose.isEmpty ? nil : purpose, findingStatus: finding)
                            onSaved(); dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }.disabled(description.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .alert("Couldn't add the step", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }
}

struct StepResultView: View {
    let sessionID: UUID
    let step: DiagnosticStep
    var onSaved: () -> Void
    @Environment(AppDependencies.self) private var deps
    @Environment(\.dismiss) private var dismiss
    @State private var result = ""
    @State private var finding: FindingStatus?
    @State private var error: String?

    var body: some View {
        Form {
            Section { Text(step.description) }
            TextField("Result", text: $result, axis: .vertical)
            Picker("Finding", selection: $finding) {
                Text("None").tag(FindingStatus?.none)
                ForEach(FindingStatus.allCases) { Text($0.label).tag(FindingStatus?.some($0)) }
            }
        }
        .onAppear { result = step.result ?? ""; finding = step.findingStatus }
        .navigationTitle("Step result")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    Task {
                        do {
                            try await deps.diagnostics.updateStep(sessionID: sessionID, stepID: step.id,
                                                                  result: result.isEmpty ? nil : result, findingStatus: finding)
                            onSaved(); dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }
            }
        }
        .alert("Couldn't save", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }
}

struct AddMeasurementView: View {
    let sessionID: UUID
    let unitSystem: UnitSystem
    var onSaved: () -> Void
    @Environment(AppDependencies.self) private var deps
    @Environment(\.dismiss) private var dismiss
    @State private var type: MeasurementType = .refrigerantPressure
    @State private var unit = ""
    @State private var valueText = ""
    @State private var point = ""
    @State private var error: String?

    private var value: Double? { Double(valueText.replacingOccurrences(of: ",", with: ".")) }
    private var validation: String? {
        guard let value else { return valueText.isEmpty ? nil : "Enter a number." }
        return type.validate(value: value, unit: unit)
    }

    var body: some View {
        Form {
            Picker("Reading", selection: $type) { ForEach(MeasurementType.allCases) { Text($0.label).tag($0) } }
            Picker("Unit", selection: $unit) { ForEach(type.units, id: \.self) { Text(unitLabel($0)).tag($0) } }
            TextField("Value", text: $valueText).keyboardType(.numbersAndPunctuation)
            TextField("Where measured (optional)", text: $point)
            if let validation { Text(validation).font(.footnote).foregroundStyle(.red) }
        }
        .onAppear { unit = type.defaultUnit(unitSystem) }
        .onChange(of: type) { _, t in unit = t.defaultUnit(unitSystem) }
        .navigationTitle("Add reading")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") {
                    guard let value else { return }
                    Task {
                        do {
                            try await deps.diagnostics.addMeasurement(sessionID: sessionID,
                                Measurement(measurementType: type, value: value, unit: unit, measurementPoint: point.isEmpty ? nil : point))
                            onSaved(); dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }.disabled(value == nil || validation != nil)
            }
        }
        .alert("Couldn't add the reading", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }
}

struct ResolveSessionView: View {
    let sessionID: UUID
    var onSaved: () -> Void
    @Environment(AppDependencies.self) private var deps
    @Environment(\.dismiss) private var dismiss
    @State private var repair = ""
    @State private var outcome: RepairOutcome = .fixed
    @State private var share = false
    @State private var error: String?

    var body: some View {
        Form {
            TextField("What fixed it (or what was done)", text: $repair, axis: .vertical).lineLimit(2...6)
            Picker("Outcome", selection: $outcome) { ForEach(RepairOutcome.allCases) { Text($0.label).tag($0) } }
            Section {
                Toggle("Share anonymized outcome", isOn: $share).disabled(deps.diagnostics.isLocal)
            } footer: {
                Text(deps.diagnostics.isLocal
                     ? "Sharing needs an account. This session stays on this device."
                     : "If on, the equipment model, symptoms, codes, steps and repair are sent for expert review without your name or the serial number. Reviewed cases may help other technicians. You can turn sharing off in Settings.")
            }
        }
        .navigationTitle("Resolve session")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Resolve") {
                    Task {
                        do {
                            try await deps.diagnostics.resolve(sessionID: sessionID, finalRepair: repair.trimmingCharacters(in: .whitespaces),
                                                               outcome: outcome, share: share)
                            onSaved(); dismiss()
                        } catch { self.error = error.localizedDescription }
                    }
                }.disabled(repair.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .alert("Couldn't resolve", isPresented: .constant(error != nil)) { Button("OK") { error = nil } } message: { Text(error ?? "") }
    }
}
