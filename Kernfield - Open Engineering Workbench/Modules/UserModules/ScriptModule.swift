//
//  ScriptModule.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Charts
import SwiftUI

/// A user module from a `.kfmodule` folder, shown in the sidebar like the
/// built-in ones. Its page is generated from module.json.
struct ScriptModule: WorkbenchModule {
    let entry: ScriptModuleLibrary.Entry
    let manifest: ScriptModuleManifest

    init?(entry: ScriptModuleLibrary.Entry) {
        guard let manifest = entry.manifest else { return nil }
        self.entry = entry
        self.manifest = manifest
    }

    var id: String { manifest.moduleID }
    var title: String { manifest.title }
    var subtitle: String { manifest.subtitle.isEmpty ? L("User module") : manifest.subtitle }
    var capabilities: Set<ModuleCapability> { [] }
    var topics: Set<ModuleTopic> { Set(manifest.topics.compactMap(ModuleTopic.init(rawValue:))) }
    var maturity: ModuleMaturity { .alpha }

    func makeRootView() -> AnyView {
        AnyView(ScriptModuleView(entry: entry, manifest: manifest).id(entry.fingerprint))
    }
}

/// Last inputs per module, so the form keeps its values between launches.
enum ScriptModuleInputStore {
    private static func key(_ id: String) -> String { "Kernfield.userModules.inputs.\(id)" }

    static func load(_ manifest: ScriptModuleManifest, defaults: UserDefaults = .standard) -> [String: ScriptModuleValue] {
        var values = Dictionary(uniqueKeysWithValues: manifest.inputs.map { ($0.id, $0.initialValue) })
        if let data = defaults.data(forKey: key(manifest.id)),
           let saved = try? JSONDecoder().decode([String: ScriptModuleValue].self, from: data) {
            for (id, value) in saved where values[id] != nil { values[id] = value }
        }
        return values
    }

    static func save(_ values: [String: ScriptModuleValue], for manifest: ScriptModuleManifest, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: key(manifest.id)) }
    }
}

private enum ScriptCasePage: Int, CaseIterable, Identifiable, CaseWorkflowStep {
    case inputs, run, results
    var id: Int { rawValue }
    var stepIndex: Int { rawValue }
    var stepTitle: String {
        switch self {
        case .inputs: L("Inputs")
        case .run: L("Run")
        case .results: L("Results")
        }
    }
    var stepSystemImage: String { "terminal" }
}

struct ScriptModuleView: View {
    @Environment(WorkbenchModel.self) private var model
    let entry: ScriptModuleLibrary.Entry
    let manifest: ScriptModuleManifest

    @State private var values: [String: ScriptModuleValue] = [:]
    @State private var running = false
    @State private var progress = 0.0
    @State private var progressText = ""
    @State private var result: ScriptModuleRunResult?
    @State private var errorText: String?
    @State private var work: Task<Void, Never>?
    @State private var trusted = false
    @State private var page: ScriptCasePage = .inputs

    private var isSimple: Bool { model.experienceSettings.level.usesSimpleChoices }

    var body: some View {
        CaseWorkflowScaffold(
            steps: ScriptCasePage.allCases,
            selection: $page,
            status: { CaseStepCheck.status(of: checks($0)) },
            footer: { step in
                let issues = checks(step)
                return CaseStepFooterState(canContinue: !issues.contains(where: { $0.state == .fail }),
                                           hint: issues.first(where: { $0.state == .fail })?.detail)
            },
            checks: { checks($0) },
            launchStep: .run,
            launchSummary: { launchSummary },
            openExternalInput: { model.openCaseInputOutsideModule($0) },
            header: { header },
            preview: { height in
                CaseWorkflowPreviewPanel(title: manifest.title, systemImage: "terminal",
                                         storageKey: "script-case-preview-\(manifest.id)") {
                    Text(page.stepTitle).font(.caption).foregroundStyle(.secondary)
                } content: {
                    if manifest.usesGeometry && !model.importedGeometryPath.isEmpty {
                        GeometryPreviewView(stlPath: model.importedGeometryPath,
                                            minimumViewportSize: CGSize(width: 240, height: min(max(height * 0.32, 170), 320)))
                            .frame(height: min(max(height * 0.32, 170), 320))
                    } else {
                        CaseWorkflowPreviewPlaceholder(text: manifest.usesGeometry
                            ? L("Import geometry to preview this module's input.")
                            : L("This module does not use geometry. Configure its inputs below."),
                            systemImage: "terminal")
                            .frame(height: min(max(height * 0.32, 170), 320))
                    }
                }
            },
            content: { step in
                VStack(alignment: .leading, spacing: 16) {
                    if step == .inputs || step == .run {
                        if isSimple {
                            CaseSimpleModeNote { model.experienceSettings.level = .advanced }
                        }
                        if !trusted { trustBox.caseInputAnchor("trust") }
                        inputsBox.caseInputAnchor("inputs")
                    }
                    if let errorText {
                        Label(errorText, systemImage: "xmark.octagon")
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                    }
                    if step == .results, let result {
                        ScriptModuleResultView(result: result)
                    }
                    CaseStepChecklist(checks: checks(step))
                }
            }
        )
        .onAppear {
            values = ScriptModuleInputStore.load(manifest)
            trusted = ScriptModuleLibrary.isTrusted(entry)
        }
    }

    private func checks(_ step: ScriptCasePage) -> [CaseStepCheck] {
        if step == .results {
            return [CaseStepCheck(id: "result", title: L("Result"),
                                  detail: result == nil ? L("Run the module to see its result.") : L("Result available."),
                                  state: result == nil ? .warning : .pass)]
        }
        if !trusted {
            return [CaseStepCheck(id: "trust", title: L("Module permission"),
                                  detail: L("Allow this module before running it."), state: .fail, focus: "trust")]
        }
        if manifest.usesGeometry && model.importedGeometryPath.isEmpty {
            return [CaseStepCheck(id: "geometry", title: L("Geometry"),
                                  detail: L("Import geometry for this module."), state: .fail, focus: CaseExternalInput.geometry)]
        }
        if let invalid = manifest.inputs.compactMap({ Self.rangeMessage($0, value: values[$0.id]) }).first {
            return [CaseStepCheck(id: "inputs", title: L("Inputs"), detail: invalid, state: .fail, focus: "inputs")]
        }
        return [CaseStepCheck(id: "inputs", title: L("Inputs"),
                              detail: L("Inputs are within the declared ranges."), state: .pass)]
    }

    /// Current input values shown in the launch summary above the Run page.
    private var launchSummary: [CaseLaunchSummaryItem<ScriptCasePage>] {
        manifest.inputs.prefix(8).map { input in
            let value: String
            switch values[input.id] ?? input.defaultValue {
            case .number(let number)?: value = number.formatted(.number.precision(.significantDigits(1...6)))
            case .bool(let flag)?: value = flag ? L("On") : L("Off")
            case .text(let text)?: value = text.isEmpty ? "–" : text
            case nil: value = "–"
            }
            return CaseLaunchSummaryItem(id: input.id, title: input.label,
                                         value: input.unit.map { "\(value) \($0)" } ?? value,
                                         systemImage: "slider.horizontal.3", step: .inputs, anchor: "inputs")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(manifest.title).font(.largeTitle.weight(.semibold))
                ModuleMaturityBadge(maturity: .alpha)
            }
            if !manifest.subtitle.isEmpty {
                Text(manifest.subtitle).foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                Text(L("User module · \(manifest.runtime == .mac ? L("runs on this Mac") : L("runs in the compute container"))"))
                if let version = manifest.version { Text("v\(version)") }
                if let author = manifest.author { Text(author) }
                Button("Show module folder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([entry.folder]) }
                    .buttonStyle(.link)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private var trustBox: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if isSimple {
                    CaseActionTile(
                        title: L("Allow this module"),
                        detail: L("Runs the module command with your user rights. Only allow modules you wrote or trust."),
                        systemImage: "checkmark.shield"
                    ) {
                        ScriptModuleLibrary.setTrusted(true, entry: entry)
                        trusted = true
                    }
                } else {
                    Label("Allow this module?", systemImage: "lock.shield")
                        .font(.headline)
                    Text(L("It runs “\(manifest.command.joined(separator: " "))” in \(entry.folder.path) with your user rights. Only allow modules you wrote yourself or trust. Editing module.json asks again."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Allow and enable", systemImage: "checkmark.shield") {
                        ScriptModuleLibrary.setTrusted(true, entry: entry)
                        trusted = true
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }
    }

    private var inputsBox: some View {
        GroupBox("Inputs") {
            VStack(alignment: .leading, spacing: 10) {
                if manifest.usesGeometry {
                    LabeledContent("Geometry", value: model.importedGeometryPath.isEmpty
                                   ? L("none — import one in Geometry")
                                   : URL(fileURLWithPath: model.importedGeometryPath).lastPathComponent)
                }
                if isSimple {
                    ForEach(manifest.inputs) { input in
                        simpleInput(input)
                    }
                } else {
                    Form {
                        ForEach(manifest.inputs) { input in
                            inputRow(input)
                        }
                    }
                }
                if running {
                    ProgressView(value: progress) {
                        Text(progressText.isEmpty ? L("Running…") : progressText)
                    }
                }
                HStack {
                    Button("Run", systemImage: "play.fill") { run() }
                        .keyboardShortcut(.defaultAction)
                        .controlSize(isSimple ? .large : .regular)
                        .disabled(running || !trusted)
                    Button("Cancel") { work?.cancel() }
                        .disabled(!running)
                    if !isSimple {
                        Button("Reset to defaults", systemImage: "arrow.counterclockwise") {
                            values = Dictionary(uniqueKeysWithValues: manifest.inputs.map { ($0.id, $0.initialValue) })
                        }
                        .disabled(running)
                    }
                }
            }
            .padding(4)
        }
    }

    @ViewBuilder
    private func simpleInput(_ input: ScriptModuleManifest.Input) -> some View {
        let label = input.unit.map { "\(input.label) [\($0)]" } ?? input.label
        switch input.kind {
        case .choice:
            CaseChoiceGrid(
                title: label,
                options: (input.options ?? []).map {
                    CaseChoiceOption(value: $0, title: $0, detail: input.help ?? L("Pick one option."), systemImage: "checklist")
                },
                selection: Binding(
                    get: { values[input.id]?.text ?? input.options?.first ?? "" },
                    set: { values[input.id] = .text($0) }
                )
            )
        case .bool:
            CaseChoiceGrid(
                title: label,
                options: [
                    CaseChoiceOption(value: true, title: L("On"), detail: input.help ?? L("Enable this option."), systemImage: "checkmark.circle"),
                    CaseChoiceOption(value: false, title: L("Off"), detail: L("Leave this option disabled."), systemImage: "circle")
                ],
                selection: Binding(
                    get: { values[input.id]?.bool ?? false },
                    set: { values[input.id] = .bool($0) }
                )
            )
        default:
            inputRow(input)
        }
        if let message = Self.rangeMessage(input, value: values[input.id]) {
            Text(message).font(.caption).foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private func inputRow(_ input: ScriptModuleManifest.Input) -> some View {
        let label = input.unit.map { "\(input.label) [\($0)]" } ?? input.label
        LabeledContent {
            switch input.kind {
            case .number, .integer:
                TextField(label, value: Binding(
                    get: { values[input.id]?.number ?? input.initialValue.number ?? 0 },
                    set: { values[input.id] = .number(input.kind == .integer ? $0.rounded() : $0) }
                ), format: .number)
                .labelsHidden()
                .frame(maxWidth: 160)
            case .bool:
                Toggle(label, isOn: Binding(
                    get: { values[input.id]?.bool ?? false },
                    set: { values[input.id] = .bool($0) }
                ))
                .labelsHidden()
            case .choice:
                Picker(label, selection: Binding(
                    get: { values[input.id]?.text ?? input.options?.first ?? "" },
                    set: { values[input.id] = .text($0) }
                )) {
                    ForEach(input.options ?? [], id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .frame(maxWidth: 220)
            case .text:
                TextField(label, text: Binding(
                    get: { values[input.id]?.text ?? "" },
                    set: { values[input.id] = .text($0) }
                ))
                .labelsHidden()
                .frame(maxWidth: 320)
            }
        } label: {
            if let help = input.help {
                FieldInfoLabel(title: label, info: help)
            } else {
                Text(label)
            }
        }
        if let message = Self.rangeMessage(input, value: values[input.id]) {
            Text(message).font(.caption).foregroundStyle(.orange)
        }
    }

    static func rangeMessage(_ input: ScriptModuleManifest.Input, value: ScriptModuleValue?) -> String? {
        guard let number = value?.number else { return nil }
        if let min = input.min, number < min { return L("\(input.label) must be at least \(ScriptModuleValue.number(min).display).") }
        if let max = input.max, number > max { return L("\(input.label) must be at most \(ScriptModuleValue.number(max).display).") }
        return nil
    }

    private func run() {
        guard let projectFolder = model.exportsDirectoryURL(for: .userModules, run: nil) else {
            errorText = L("Save the project first; module results are stored in its exports folder.")
            return
        }
        if let invalid = manifest.inputs.compactMap({ Self.rangeMessage($0, value: values[$0.id]) }).first {
            errorText = invalid
            return
        }
        ScriptModuleInputStore.save(values, for: manifest)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let runDirectory = projectFolder
            .appendingPathComponent(ProjectExportNaming.sanitizeStem(manifest.title), isDirectory: true)
            .appendingPathComponent(stamp, isDirectory: true)
        let input = ScriptModuleInputFile(
            module: manifest.id,
            inputs: values,
            geometry: manifest.usesGeometry && !model.importedGeometryPath.isEmpty
                ? .init(stlPath: model.importedGeometryPath) : nil,
            projectName: model.project.name,
            runDirectory: runDirectory.path
        )
        running = true
        progress = 0
        progressText = ""
        errorText = nil
        let manifest = manifest
        let folder = entry.folder
        let compute = model.computeBackend
        let settings = model.computeSettings
        work = Task {
            let started = Date()
            do {
                let output: ScriptModuleRunResult
                switch manifest.runtime {
                case .mac:
                    output = try await ScriptModuleRunner.runOnMac(
                        manifest: manifest, moduleFolder: folder, input: input, runDirectory: runDirectory
                    ) { value, text in
                        Task { @MainActor in
                            progress = value
                            if !text.isEmpty { progressText = text }
                        }
                    }
                case .compute:
                    progressText = L("Running in the compute container…")
                    output = try await ScriptModuleRunner.runInCompute(
                        manifest: manifest, moduleFolder: folder, input: input, runDirectory: runDirectory,
                        compute: compute, settings: settings
                    )
                }
                result = output
                model.statusMessage = L("\(manifest.title) finished.")
                postEvent(succeeded: true, summary: output.output.figures.prefix(3)
                    .map { "\($0.label) \($0.value.display)\($0.unit.map { " " + $0 } ?? "")" }
                    .joined(separator: " · "), figures: output.output.figures, started: started)
            } catch is CancellationError {
                model.statusMessage = L("\(manifest.title) cancelled.")
            } catch {
                errorText = error.localizedDescription
                postEvent(succeeded: false, summary: error.localizedDescription, figures: [], started: started)
            }
            running = false
        }
    }

    private func postEvent(succeeded: Bool, summary: String, figures: [ScriptModuleOutput.Figure], started: Date) {
        ComputeEventBus.shared.post(.jobFinished(ComputeJobSummary(
            id: UUID(),
            title: manifest.title,
            moduleID: manifest.moduleID,
            succeeded: succeeded,
            summary: summary,
            figures: figures.map { ComputeFigure(label: $0.label, value: $0.value.display + ($0.unit.map { " " + $0 } ?? "")) }
        )))
    }
}

struct ScriptModuleResultView: View {
    let result: ScriptModuleRunResult

    var body: some View {
        let output = result.output
        GroupBox("Results") {
            VStack(alignment: .leading, spacing: 12) {
                if !output.figures.isEmpty {
                    Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                        ForEach(output.figures) { figure in
                            GridRow {
                                Text(figure.label).foregroundStyle(.secondary)
                                Text(figure.value.display + (figure.unit.map { " " + $0 } ?? ""))
                                    .font(.body.monospaced())
                                    .foregroundStyle(color(figure.status))
                            }
                        }
                    }
                }
                ForEach(Array(output.series.enumerated()), id: \.offset) { _, series in
                    VStack(alignment: .leading) {
                        Text(series.title).font(.headline)
                        Chart(Array(series.points.enumerated()), id: \.offset) { _, point in
                            LineMark(x: .value(series.xLabel ?? "x", point.first ?? 0),
                                     y: .value(series.yLabel ?? "y", point.count > 1 ? point[1] : 0))
                        }
                        .chartXAxisLabel(series.xLabel ?? "")
                        .chartYAxisLabel(series.yLabel ?? "")
                        .frame(height: 200)
                    }
                }
                ForEach(Array(output.tables.enumerated()), id: \.offset) { _, table in
                    VStack(alignment: .leading, spacing: 4) {
                        if let title = table.title { Text(title).font(.headline) }
                        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 3) {
                            GridRow {
                                ForEach(table.columns, id: \.self) { Text($0).font(.caption.weight(.semibold)) }
                            }
                            ForEach(Array(table.rows.enumerated()), id: \.offset) { _, row in
                                GridRow {
                                    ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                                        Text(cell.display).font(.caption.monospaced())
                                    }
                                }
                            }
                        }
                    }
                }
                ForEach(output.images, id: \.self) { name in
                    if let image = NSImage(contentsOf: result.runDirectory.appendingPathComponent(name)) {
                        Image(nsImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 360)
                    }
                }
                ForEach(output.messages, id: \.self) { message in
                    Text(message).font(.caption.monospaced()).textSelection(.enabled)
                }
                HStack {
                    ForEach(output.files, id: \.self) { name in
                        Button(name) { NSWorkspace.shared.open(result.runDirectory.appendingPathComponent(name)) }
                    }
                    Spacer()
                    Button("Show run folder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([result.runDirectory]) }
                }
            }
            .padding(4)
        }
    }

    private func color(_ status: ScriptModuleOutput.Figure.Status?) -> Color {
        switch status {
        case .warning: return .orange
        case .fail: return .red
        case .ok: return .green
        case nil: return .primary
        }
    }
}
