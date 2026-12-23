//
//  OpenFOAMTutorialView.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// A separate path for unmodified upstream tutorials: discover the installed
/// Allrun cases, copy one onto the shared mount, run that copy and follow it.
struct OpenFOAMTutorialPicker: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var choices: [String] = []
    @State private var selected = ""
    @State private var filter = ""
    @State private var editableFiles: [String] = []
    @State private var selectedFile = ""
    @State private var fileText = ""
    @State private var geometryTarget: URL?
    @State private var importingGeometry = false
    @State private var showsFiles = false
    @State private var confirmsRerun = false
    @State private var status = ""
    @State private var busy = false

    private var session: OpenFOAMTutorialSession { model.openFOAMTutorial }
    private var isLocked: Bool { busy || session.isRunning }

    var body: some View {
        let savedCases = OpenFOAMTutorialCases.copiedCases(in: model.computeSettings.macPath)
        GroupBox("OpenFOAM tutorials") {
            VStack(alignment: .leading, spacing: 12) {
                Text("Finished example cases that come with OpenFOAM. Kernfield copies one, computes it and shows every step and the result.")
                    .font(.callout).foregroundStyle(.secondary)
                chooser(savedCases)
                if busy { ProgressView().controlSize(.small) }
                if !status.isEmpty { Text(status).font(.caption).textSelection(.enabled) }
                if let caseURL = session.caseURL {
                    Divider()
                    caseHeader(caseURL)
                    OpenFOAMTutorialRunView(session: session)
                    caseFiles(caseURL)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
        .onAppear {
            if session.caseURL == nil, let latest = savedCases.max(by: { modified($0) < modified($1) }) { session.select(latest) }
            loadFileList()
        }
        .onChange(of: session.caseURL) { _, _ in loadFileList() }
        .onChange(of: session.isRunning) { _, running in if !running { loadFileList() } }
        .fileImporter(isPresented: $importingGeometry, allowedContentTypes: [.data]) { result in
            replaceGeometry(result)
        }
        .confirmationDialog("Compute this tutorial again?", isPresented: $confirmsRerun) {
            Button("Compute again", role: .destructive) { model.runOpenFOAMTutorial() }
        } message: {
            Text("The mesh, results and logs of the last run in this copy are deleted. Your changes to the case files stay.")
        }
    }

    // MARK: Choosing

    @ViewBuilder
    private func chooser(_ savedCases: [URL]) -> some View {
        HStack {
            Button("Find installed tutorials", systemImage: "arrow.clockwise") { Task { await discover() } }
                .disabled(isLocked || model.computeSettings.macPath.isEmpty)
            if !savedCases.isEmpty {
                Menu("Open copied tutorial") {
                    ForEach(savedCases, id: \.path) { folder in
                        Button(folder.lastPathComponent) { session.select(folder) }
                    }
                }
                .fixedSize()
                .disabled(isLocked)
            }
        }
        if !choices.isEmpty {
            HStack {
                TextField("Filter tutorials", text: $filter)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 180)
                    .onChange(of: filter) { _, value in
                        selected = choices.first { value.isEmpty || $0.localizedCaseInsensitiveContains(value) } ?? ""
                    }
                Picker("Tutorial", selection: $selected) {
                    ForEach(choices.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }, id: \.self) { path in
                        Text(path).tag(path)
                    }
                }
                .pickerStyle(.menu)
                .frame(maxWidth: 420)
                Button("Copy tutorial case", systemImage: "doc.on.doc") { Task { await copy() } }
                    .disabled(isLocked || selected.isEmpty)
            }
            if let topic = OpenFOAMProgramGuide.topic(of: selected) {
                Text(topic).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func caseHeader(_ caseURL: URL) -> some View {
        let source = (try? String(contentsOf: caseURL.appendingPathComponent(OpenFOAMTutorialCases.markerName), encoding: .utf8)) ?? ""
        return HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(caseURL.lastPathComponent).font(.headline)
                Text([source, OpenFOAMProgramGuide.topic(of: source)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Show in Finder", systemImage: "folder") { NSWorkspace.shared.activateFileViewerSelecting([caseURL]) }
            if session.isRunning {
                Button("Stop", systemImage: "stop.fill") { Task { await model.stopOpenFOAMTutorial() } }
                    .disabled(session.stopRequested)
            } else {
                let hasRun = session.progress.outcome != .notRun
                Button(hasRun ? L("Compute again") : L("Compute tutorial"), systemImage: "play.fill") {
                    if hasRun { confirmsRerun = true } else { model.runOpenFOAMTutorial() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy || model.isComputeBusy)
            }
        }
    }

    // MARK: Case files

    private func caseFiles(_ caseURL: URL) -> some View {
        DisclosureGroup("Change case files", isExpanded: $showsFiles) {
            VStack(alignment: .leading, spacing: 8) {
                let stlFiles = OpenFOAMTutorialCases.stlFiles(at: caseURL)
                if !stlFiles.isEmpty {
                    Menu("Replace object STL") {
                        ForEach(stlFiles, id: \.path) { file in
                            Button(file.lastPathComponent) {
                                geometryTarget = file
                                importingGeometry = true
                            }
                        }
                    }
                    .disabled(isLocked)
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
                        .disabled(isLocked || selectedFile.isEmpty)
                }
            }
            .padding(.top, 6)
        }
    }

    // MARK: Actions

    private func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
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
            status = L("\(choices.count) tutorials found.")
        } catch { status = error.localizedDescription }
    }

    private func copy() async {
        busy = true
        defer { busy = false }
        do {
            let backend = try await readyBackend()
            session.select(try await OpenFOAMTutorialCases.copy(selected, compute: backend, settings: model.computeSettings))
            status = ""
        } catch { status = error.localizedDescription }
    }

    private func loadFileList() {
        guard let caseURL = session.caseURL else { return }
        editableFiles = OpenFOAMTutorialCases.editableFiles(at: caseURL)
        if !editableFiles.contains(selectedFile) { selectedFile = editableFiles.first ?? "" }
        loadSelectedFile()
    }

    private func loadSelectedFile() {
        guard let caseURL = session.caseURL, !selectedFile.isEmpty else { fileText = ""; return }
        do {
            fileText = try String(contentsOf: caseURL.appendingPathComponent(selectedFile), encoding: .utf8)
        } catch { status = error.localizedDescription }
    }

    private func saveSelectedFile() {
        guard let caseURL = session.caseURL, !selectedFile.isEmpty else { return }
        do {
            try fileText.write(to: caseURL.appendingPathComponent(selectedFile), atomically: true, encoding: .utf8)
            status = L("Saved \(selectedFile).")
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
            status = L("Replaced \(geometryTarget.lastPathComponent). Compute the tutorial again to use it.")
        } catch { status = error.localizedDescription }
    }
}

/// Verdict, steps, figures and convergence of one tutorial run.
struct OpenFOAMTutorialRunView: View {
    let session: OpenFOAMTutorialSession
    @State private var showsLog = false

    private var progress: OpenFOAMTutorialProgress { session.progress }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            verdict
            if !session.message.isEmpty {
                Text(session.message).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
            if progress.outcome == .running {
                ProgressView(value: progress.fraction)
                    .accessibilityLabel(L("Progress of the tutorial"))
            }
            if !progress.figures.isEmpty { figures }
            if !progress.steps.isEmpty { steps }
            ResidualChartView(residuals: progress.residuals, countsIterations: progress.countsIterations)
            if !progress.lastLines.isEmpty {
                DisclosureGroup("Last lines of the log", isExpanded: $showsLog) {
                    Text(progress.lastLines.joined(separator: "\n"))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
    }

    // MARK: Verdict

    private var verdict: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.title2).foregroundStyle(tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(headline).font(.headline)
                Text(explanation).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if progress.outcome == .failed, let error = progress.errorText {
                    Text(error).font(.caption.monospaced()).textSelection(.enabled).padding(.top, 4)
                }
            }
            Spacer(minLength: 0)
            if progress.outcome == .running, let start = session.startedAt {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(ComputeProgressETA.formatDuration(context.date.timeIntervalSince(start)))
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private var headline: String {
        switch progress.outcome {
        case .notRun: return L("Not computed yet")
        case .running: return session.stopRequested ? L("Stopping the tutorial…") : session.statusLine
        case .finished: return L("Computed successfully")
        case .failed: return L("Failed at \(progress.failedStep?.name ?? "Allrun")")
        case .stopped: return L("Stopped by you")
        case .interrupted: return L("Not finished")
        }
    }

    private var explanation: String {
        switch progress.outcome {
        case .notRun:
            return L("“Compute tutorial” runs the \(progress.steps.count) programs below one after another.")
        case .running:
            if progress.countsIterations, progress.solverFraction != nil {
                return L("The run ends earlier once the solution has settled.")
            }
            return progress.solverFraction.map { L("\(Int(($0 * 100).rounded())) % of the simulated time is computed.") }
                ?? L("Meshing and preparation come first, then the flow is computed.")
        case .finished:
            var text = L("All steps ran without an error.")
            if let start = session.startedAt, let end = session.endedAt {
                text += " " + L("Computing time \(ComputeProgressETA.formatDuration(end.timeIntervalSince(start))).")
            }
            return text + " " + L("The fields are in the case folder and open in ParaView. A tutorial has no target value; reference cases have one.")
        case .failed:
            return L("This step ended with an error. OpenFOAM reports:")
        case .stopped, .interrupted:
            let reached = (progress.countsIterations ? nil : progress.solverFraction).map { L("\(Int(($0 * 100).rounded())) % of the simulated time was computed.") + " " } ?? ""
            return reached + L("The run ended before its last step, so the result is incomplete. “Compute again” starts it from the beginning.")
        }
    }

    private var symbol: String {
        switch progress.outcome {
        case .notRun: return "circle.dashed"
        case .running: return "hourglass"
        case .finished: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .stopped, .interrupted: return "pause.circle.fill"
        }
    }

    private var tint: Color {
        switch progress.outcome {
        case .notRun: return .secondary
        case .running: return .accentColor
        case .finished: return .green
        case .failed: return .red
        case .stopped, .interrupted: return .orange
        }
    }

    // MARK: Figures and steps

    private var figures: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 10)], alignment: .leading, spacing: 10) {
            ForEach(progress.figures) { figure in
                VStack(alignment: .leading, spacing: 2) {
                    Text(figure.label).font(.caption).foregroundStyle(.secondary)
                    Text(figure.value).font(.callout.weight(.semibold).monospacedDigit()).textSelection(.enabled)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private var steps: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L("Steps")).font(.caption.bold())
            ForEach(progress.steps) { step in
                HStack(spacing: 8) {
                    Group {
                        if step.state == .running {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: Self.symbol(step.state)).foregroundStyle(Self.tint(step.state))
                        }
                    }
                    .frame(width: 16)
                    Text(step.name).font(.callout.monospaced())
                    if let purpose = OpenFOAMProgramGuide.purpose(of: step.name) {
                        Text(purpose).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if let processes = step.processes, processes > 1 {
                        Text(L("\(processes) cores")).font(.caption).foregroundStyle(.secondary)
                    }
                    if let seconds = step.seconds, step.state != .pending {
                        Text(seconds < 1 ? "< 1 s" : ComputeProgressETA.formatDuration(seconds))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                .opacity(step.state == .pending ? 0.6 : 1)
                .accessibilityElement(children: .combine)
                .accessibilityValue(Self.title(step.state))
            }
        }
    }

    private static func symbol(_ state: OpenFOAMTutorialProgress.StepState) -> String {
        switch state {
        case .pending, .running: return "circle.dotted"
        case .done: return "checkmark.circle.fill"
        case .reused: return "arrow.uturn.left.circle"
        case .failed: return "xmark.circle.fill"
        case .interrupted: return "pause.circle.fill"
        }
    }

    private static func tint(_ state: OpenFOAMTutorialProgress.StepState) -> Color {
        switch state {
        case .pending, .running, .reused: return .secondary
        case .done: return .green
        case .failed: return .red
        case .interrupted: return .orange
        }
    }

    private static func title(_ state: OpenFOAMTutorialProgress.StepState) -> String {
        switch state {
        case .pending: return L("waiting")
        case .running: return L("running…")
        case .done: return L("done")
        case .reused: return L("taken from an earlier run")
        case .failed: return L("failed")
        case .interrupted: return L("not finished")
        }
    }
}
