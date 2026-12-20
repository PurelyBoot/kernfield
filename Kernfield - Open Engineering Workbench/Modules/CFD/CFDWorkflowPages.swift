//
//  CFDWorkflowPages.swift
//  Kernfield - Open Engineering Workbench
//
//  Shared CFD workflow pages: case kind selection, case summary/creation and
//  the back/continue footer.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Back / continue buttons between CFD workflow steps.
struct CFDStepFooter: View {
    @Environment(WorkbenchModel.self) private var model
    var canContinue = true
    var hint: String?

    /// Same look as `CaseStepFooter` in the other modules.
    var body: some View {
        CaseStepFooter(
            previousTitle: model.cfdStep.previous?.title,
            nextTitle: model.cfdStep.next?.title,
            canContinue: canContinue,
            hint: hint,
            onBack: { if let previous = model.cfdStep.previous { model.cfdStep = previous } },
            onNext: { if let next = model.cfdStep.next { model.cfdStep = next } }
        )
    }
}

struct CFDCaseTypePage: View {
    @Environment(WorkbenchModel.self) private var model

    private var isSimple: Bool { model.experienceSettings.level.usesSimpleChoices }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isSimple
                 ? L("Pick wind tunnel or your own box channel. Large buttons keep the first choice simple; other case types appear when the traffic light in the toolbar is yellow or red.")
                 : L("What do you want to simulate? The case type decides which geometry, setup inputs and pipeline the following steps show. Settings of the other case types stay saved."))
                .foregroundStyle(.secondary)
            if isSimple {
                ForEach(CFDCaseKind.allCases.filter(\.isSimplePrimaryChoice)) { kind in
                    CFDBasicChoice(
                        title: kind.simpleTitle,
                        detail: kind.simpleSummary,
                        symbol: kind.systemImage,
                        selected: model.cfdSettings.caseKind == kind,
                        accessibilityIdentifier: "cfd.caseKind.\(kind.rawValue)"
                    ) {
                        model.selectCFDCaseKind(kind)
                    }
                }
                CaseSimpleModeNote { model.experienceSettings.level = .advanced }
                if !model.cfdSettings.caseKind.isSimplePrimaryChoice {
                    Text(String(format: L("Current case type: %@. Switch to Advanced to change it, or pick Wind tunnel / Box channel above."), model.cfdSettings.caseKind.title))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(CFDCaseKind.allCases) { kind in
                    caseCard(kind)
                }
            }
            OpenFOAMTutorialPicker()
            CFDStepFooter(canContinue: model.cfdSettings.caseKind.isAvailable)
        }
    }

    private func caseCard(_ kind: CFDCaseKind) -> some View {
        let selected = model.cfdSettings.caseKind == kind
        return Button {
            model.selectCFDCaseKind(kind)
        } label: {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: kind.systemImage)
                    .font(.title2)
                    .frame(width: 34)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(kind.title).font(.headline)
                        if !kind.isAvailable {
                            Text("In preparation")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .background(Capsule().fill(Color.secondary.opacity(0.2)))
                        }
                        Text(kind.usesGeometry ? L("with geometry") : L("without geometry"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(kind.summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor)
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 100, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.35),
                                  lineWidth: selected ? 2 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!kind.isAvailable)
        .opacity(kind.isAvailable ? 1 : 0.55)
        .accessibilityLabel(Text(kind.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("cfd.caseKind.\(kind.rawValue)")
    }
}

/// A separate path for unmodified upstream tutorials: discover the installed
/// Allrun cases, copy one onto the shared mount, then run that copy.
private struct OpenFOAMTutorialPicker: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var choices: [String] = []
    @State private var selected = ""
    @State private var filter = ""
    @State private var copiedCase: URL?
    @State private var editableFiles: [String] = []
    @State private var selectedFile = ""
    @State private var fileText = ""
    @State private var geometryTarget: URL?
    @State private var importingGeometry = false
    @State private var status = ""
    @State private var busy = false

    var body: some View {
        let savedCases = OpenFOAMTutorialCases.copiedCases(in: model.computeSettings.macPath)
        GroupBox("OpenFOAM tutorials") {
            VStack(alignment: .leading, spacing: 10) {
                Text("Load tutorials installed in the active OpenFOAM environment. A copy is created on the shared mount, so its dictionaries and geometry can be edited before running.")
                    .font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Find installed tutorials", systemImage: "arrow.clockwise") {
                        Task { await discover() }
                    }
                    .disabled(busy || model.computeSettings.macPath.isEmpty)
                    if !choices.isEmpty {
                        TextField("Filter tutorials", text: $filter)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 180)
                            .onChange(of: filter) { _, value in
                                selected = choices.first { value.isEmpty || $0.localizedCaseInsensitiveContains(value) } ?? ""
                            }
                        Picker("Tutorial", selection: $selected) {
                            ForEach(Array(choices.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }.prefix(100)), id: \.self) { path in
                                Text(path).tag(path)
                            }
                        }
                        .pickerStyle(.menu)
                        .frame(maxWidth: 420)
                    }
                }
                if !selected.isEmpty {
                    Button("Copy tutorial case", systemImage: "doc.on.doc") {
                        Task { await copy() }
                    }
                    .disabled(busy)
                }
                if !savedCases.isEmpty {
                    Menu("Open copied tutorial") {
                        ForEach(savedCases, id: \.path) { folder in
                            Button(folder.lastPathComponent) { selectCopiedCase(folder) }
                        }
                    }
                }
                if let copiedCase {
                    LabeledContent("Case", value: copiedCase.path)
                    HStack {
                        Button("Edit case files in Finder", systemImage: "folder") {
                            NSWorkspace.shared.activateFileViewerSelecting([copiedCase])
                        }
                        Button("Run Allrun", systemImage: "play.fill") {
                            Task { await run() }
                        }
                        .disabled(busy)
                    }
                    let stlFiles = OpenFOAMTutorialCases.stlFiles(at: copiedCase)
                    if !stlFiles.isEmpty {
                        Menu("Replace object STL") {
                            ForEach(stlFiles, id: \.path) { file in
                                Button(file.lastPathComponent) {
                                    geometryTarget = file
                                    importingGeometry = true
                                }
                            }
                        }
                        .disabled(busy)
                        Text("The replacement keeps the STL filename used by the tutorial. Check its size and position before meshing.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !editableFiles.isEmpty {
                        Picker("Case file", selection: $selectedFile) {
                            ForEach(editableFiles, id: \.self) { path in Text(path).tag(path) }
                        }
                        .pickerStyle(.menu)
                        .onChange(of: selectedFile) { _, _ in loadSelectedFile() }
                        TextEditor(text: $fileText)
                            .font(.system(.caption, design: .monospaced))
                            .frame(minHeight: 180)
                            .border(Color.secondary.opacity(0.35))
                        Button("Save case file", systemImage: "square.and.arrow.down") { saveSelectedFile() }
                            .disabled(busy || selectedFile.isEmpty)
                    }
                }
                if busy { ProgressView() }
                if !status.isEmpty { Text(status).font(.caption).textSelection(.enabled) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
        .onAppear {
            if copiedCase == nil, let latest = savedCases.last { selectCopiedCase(latest) }
        }
        .fileImporter(isPresented: $importingGeometry, allowedContentTypes: [.data]) { result in
            replaceGeometry(result)
        }
    }

    private func readyBackend() async throws -> any ComputeBackend {
        let backend = model.computeBackend
        if !backend.status.isReady { try await backend.start() }
        return backend
    }

    private func discover() async {
        busy = true
        defer { busy = false }
        do {
            let backend = try await readyBackend()
            choices = try await OpenFOAMTutorialCases.discover(compute: backend, settings: model.computeSettings)
            selected = choices.first ?? ""
            status = "\(choices.count) installed tutorials with Allrun found."
        } catch { status = error.localizedDescription }
    }

    private func copy() async {
        busy = true
        defer { busy = false }
        do {
            let backend = try await readyBackend()
            let folder = try await OpenFOAMTutorialCases.copy(selected, compute: backend, settings: model.computeSettings)
            selectCopiedCase(folder)
            status = "Tutorial copied. Edit its files, then run Allrun."
        } catch { status = error.localizedDescription }
    }

    private func run() async {
        guard let copiedCase else { return }
        busy = true
        status = "Allrun running…"
        defer { busy = false }
        do {
            let backend = try await readyBackend()
            try await OpenFOAMTutorialCases.run(at: copiedCase, compute: backend, settings: model.computeSettings)
            status = "Allrun finished. Results and log.kernfield.Allrun are in the case folder."
        } catch { status = error.localizedDescription }
    }

    private func loadSelectedFile() {
        guard let copiedCase, !selectedFile.isEmpty else { fileText = ""; return }
        do {
            fileText = try String(contentsOf: copiedCase.appendingPathComponent(selectedFile), encoding: .utf8)
        } catch { status = error.localizedDescription }
    }

    private func selectCopiedCase(_ folder: URL) {
        copiedCase = folder
        editableFiles = OpenFOAMTutorialCases.editableFiles(at: folder)
        selectedFile = editableFiles.first ?? ""
        loadSelectedFile()
    }

    private func saveSelectedFile() {
        guard let copiedCase, !selectedFile.isEmpty else { return }
        do {
            try fileText.write(to: copiedCase.appendingPathComponent(selectedFile), atomically: true, encoding: .utf8)
            status = "Saved \(selectedFile)."
        } catch { status = error.localizedDescription }
    }

    private func replaceGeometry(_ result: Result<URL, Error>) {
        guard let geometryTarget else { return }
        do {
            let source = try result.get()
            guard source.pathExtension.lowercased() == "stl" else {
                throw ComputeBackendError.notReady(L("Choose an STL file for the object geometry."))
            }
            let access = source.startAccessingSecurityScopedResource()
            defer { if access { source.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: source)
            try data.write(to: geometryTarget, options: .atomic)
            status = "Replaced \(geometryTarget.lastPathComponent). Remesh the tutorial before running the solver."
        } catch { status = error.localizedDescription }
    }
}

/// Large single-choice control used by the basic CFD pages.
struct CFDBasicChoice: View {
    let title: String
    let detail: String
    let symbol: String
    let selected: Bool
    let accessibilityIdentifier: String?
    let action: () -> Void

    init(
        title: String,
        detail: String,
        symbol: String,
        selected: Bool,
        accessibilityIdentifier: String? = nil,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.selected = selected
        self.accessibilityIdentifier = accessibilityIdentifier
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol).font(.title2).frame(width: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.headline)
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if selected { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
            }
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.accentColor.opacity(selected ? 0.10 : 0.03)))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: selected ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(accessibilityIdentifier ?? "cfd.choice.\(title)")
    }
}

/// Reviewable summary of the effective settings + validation, then case creation.
struct CFDCasePage: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        let issues = model.cfdSetupIssues
        let errors = issues.filter { $0.severity == .error }
        let kind = model.cfdSettings.caseKind
        let isGeometryFree = kind == .channel || kind == .boxChannel
        VStack(alignment: .leading, spacing: 16) {
            GroupBox("Effective settings") {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    ForEach(Array(model.cfdSetupSummary.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            Text(row.title).foregroundStyle(.secondary)
                            Text(verbatim: row.value).textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }

            GroupBox("Validation") {
                VStack(alignment: .leading, spacing: 6) {
                    if issues.isEmpty {
                        Label("No problems found.", systemImage: "checkmark.circle")
                            .foregroundStyle(.green)
                    }
                    ForEach(issues) { issue in
                        Label(issue.message, systemImage: issue.severity == .error
                              ? "xmark.octagon" : "exclamationmark.triangle")
                            .foregroundStyle(issue.severity == .error ? Color.red : Color.orange)
                    }
                    if !errors.isEmpty {
                        Button("Fix in Setup", systemImage: "slider.horizontal.3") { model.cfdStep = .problem }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }

            GroupBox("Create case") {
                VStack(alignment: .leading, spacing: 10) {
                    LabeledContent("Mount", value: model.computeSettings.macPath.isEmpty ? L("not set") : model.computeSettings.macPath)
                    switch kind {
                    case .channel:
                        channelCaseControls(hasErrors: !errors.isEmpty)
                    case .boxChannel:
                        boxChannelCaseControls(hasErrors: !errors.isEmpty)
                    case .externalFlow, .internalFlow:
                        externalCaseControls(hasErrors: !errors.isEmpty)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }

            CFDStepFooter(canContinue: isGeometryFree ? !model.cfdChannelCasePath.isEmpty : !model.openFOAMCasePath.isEmpty)
        }
    }

    @ViewBuilder
    private func externalCaseControls(hasErrors: Bool) -> some View {
        @Bindable var model = model
        if model.experienceSettings.level == .basic {
            LabeledContent("Case name", value: model.openFOAMCaseName.isEmpty ? model.suggestedOpenFOAMCaseName() : model.openFOAMCaseName)
        } else {
            TextField("Case name", text: Binding(
                get: { model.openFOAMCaseName.isEmpty ? model.suggestedOpenFOAMCaseName() : model.openFOAMCaseName },
                set: { model.openFOAMCaseName = $0 }
            ))
            .textFieldStyle(.roundedBorder)
        }
        LabeledContent("Case path", value: model.openFOAMCasePath.isEmpty ? "—" : model.openFOAMCasePath)
        if model.isComputeBusy {
            ProgressView(value: min(max(model.computeProgress, 0.01), 1.0)) {
                Text(model.computeDetail.isEmpty ? L("Working…") : model.computeDetail)
            }
        }
        HStack {
            Button("Create case", systemImage: "folder.badge.plus") {
                Task {
                    await model.createOpenFOAMCase()
                    if !model.openFOAMCasePath.isEmpty { model.cfdStep = .mesh }
                }
            }
            .disabled(model.isComputeBusy || hasErrors)
            .keyboardShortcut(.defaultAction)
            if model.openFOAMCasePath.isEmpty {
                Button("Reconnect existing case…", systemImage: "link") {
                    model.restoreSolverSessionState()
                    if model.openFOAMCasePath.isEmpty {
                        model.meshStatusText = L("No OpenFOAM case found under \(model.computeSettings.macPath).")
                    }
                }
                .disabled(model.computeSettings.macPath.isEmpty)
            }
        }
        Text("Changes to the setup or domain need a new case; an existing mesh keeps its previous settings.")
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func boxChannelCaseControls(hasErrors: Bool) -> some View {
        let root = URL(fileURLWithPath: model.computeSettings.macPath, isDirectory: true)
        let previousCases = ((try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [])
            .filter { CFDBoxChannelCase.storedSettings(at: $0) != nil }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        LabeledContent("Case path", value: model.cfdChannelCasePath.isEmpty ? "—" : model.cfdChannelCasePath)
        if let stored = CFDBoxChannelCase.storedSettings(at: URL(fileURLWithPath: model.cfdChannelCasePath)),
           !model.cfdChannelCasePath.isEmpty,
           stored != model.cfdSettings.boxChannel {
            Label(L("The setup differs from this case. Apply solver controls on the Setup page, or create a new case for geometry, fluid and boundary changes."),
                  systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
        HStack {
            Button(L("Create box channel case"), systemImage: "folder.badge.plus") {
                let previousPath = model.cfdChannelCasePath
                if model.createBoxChannelCase() != nil, model.cfdChannelCasePath != previousPath {
                    model.cfdStep = .mesh
                }
            }
            .disabled(model.isComputeBusy || model.isSimulationRunning || hasErrors)
            .keyboardShortcut(.defaultAction)
            if !previousCases.isEmpty {
                Menu("Open existing box case") {
                    ForEach(previousCases, id: \.path) { folder in
                        Button(folder.lastPathComponent) {
                            if let stored = CFDBoxChannelCase.storedSettings(at: folder) {
                                model.cfdSettings.boxChannel = stored
                            }
                            model.cfdChannelCasePath = folder.path
                            model.cfdChannelStatus = L("Selected \(folder.lastPathComponent).")
                            model.project.recordAnalysisCase(
                                moduleID: WorkbenchModel.boxChannelAnalysisModuleID,
                                name: folder.lastPathComponent,
                                caseDirectoryPath: folder.path,
                                status: .ready)
                            if model.projectBundleURL != nil {
                                do { try model.saveProject() }
                                catch { model.cfdChannelStatus = error.localizedDescription }
                            }
                        }
                    }
                }
            }
        }
        Text(L("Changes to size, cells or walls need a new case; an existing mesh keeps its previous settings."))
            .font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private func channelCaseControls(hasErrors: Bool) -> some View {
        LabeledContent("Case path", value: model.cfdChannelCasePath.isEmpty ? "—" : model.cfdChannelCasePath)
        if model.cfdChannelCasePath.isEmpty, !model.cfdChannelUnavailablePath.isEmpty {
            Label(L("Recorded channel case is unavailable: \(model.cfdChannelUnavailablePath). Use “Reconnect latest channel case…” or create a new case."),
                  systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .textSelection(.enabled)
        }
        if let stored = model.cfdChannelCaseSettings, stored != model.cfdSettings.channel {
            Label("The setup changed after the case was created. Create a new case to apply it.",
                  systemImage: "exclamationmark.triangle")
                .foregroundStyle(.orange)
        }
        HStack {
            Button("Create channel case", systemImage: "folder.badge.plus") {
                let previousPath = model.cfdChannelCasePath
                model.createChannelCase()
                if model.cfdChannelCasePath != previousPath { model.cfdStep = .mesh }
            }
            .disabled(model.isComputeBusy || model.isSimulationRunning || hasErrors)
            .keyboardShortcut(.defaultAction)
            Button("Reconnect latest channel case…", systemImage: "link") { model.reconnectLatestChannelCase() }
                .disabled(model.computeSettings.macPath.isEmpty)
        }
        if !model.cfdChannelStatus.isEmpty {
            Text(model.cfdChannelStatus).font(.caption).textSelection(.enabled)
        }
    }
}
