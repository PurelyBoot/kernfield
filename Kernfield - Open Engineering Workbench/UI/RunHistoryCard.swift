import SwiftUI

struct RunHistoryCard: View {
    @Bindable var model: WorkbenchModel
    @State private var selected: UUID?
    @State private var baseline: UUID?
    @State private var confirmStudy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.recoveryAvailable {
                GroupBox {
                    HStack {
                        Text(L("Unsaved project checkpoint available. Restoring replaces the current settings."))
                        Spacer()
                        Button(L("Restore")) { model.resolveRecovery(restore: true) }
                        Button(L("Discard")) { model.resolveRecovery(restore: false) }
                    }.disabled(model.isComputeBusy)
                }
            }
            if let warning = model.historyWarning {
                Label(warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let run = model.project.runs.first(where: { $0.id == selected }) ?? model.project.runs.last {
                Text(L("Simulation history")).font(.title2.bold())
                Picker(L("Simulation run"), selection: Binding(get: { run.id }, set: { selected = $0; baseline = nil })) {
                    ForEach(model.project.runs.reversed()) { item in
                        Text(label(item)).tag(item.id)
                    }
                }
                let peers = model.project.runs.filter { $0.id != run.id && $0.module == run.module && $0.status == .completed }
                if !peers.isEmpty && run.status == .completed {
                    Picker(L("Compare with"), selection: $baseline) {
                        Text(L("None")).tag(UUID?.none)
                        ForEach(peers.reversed()) { item in Text(label(item)).tag(Optional(item.id)) }
                    }
                }
                report(run, other: peers.first { $0.id == baseline })
            }
        }
    }

    private func label(_ run: SimulationRun) -> String {
        run.started.formatted(date: .abbreviated, time: .standard) + " · " + run.name + " · " + statusTitle(run.status)
    }

    private func statusTitle(_ status: AnalysisStatus) -> String {
        switch status {
        case .completed: return L("Run finished")
        case .failed: return L("Run failed")
        case .running: return L("Run in progress")
        case .draft, .ready: return L("Run not started")
        }
    }

    private func report(_ run: SimulationRun, other: SimulationRun?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Result assessment")).font(.headline)
            if let verdict = run.verdict { RunVerdictLabel(verdict: verdict).font(.title3.weight(.medium)) }
            Text(run.solver + " · " + (run.version ?? L("Version unavailable"))).foregroundStyle(.secondary)
            if let other, run.configuration != other.configuration || run.geometryHash != other.geometryHash || run.version != other.version {
                Label(L("Inputs, geometry or solver version differ. Review before comparing."), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            let delta = other.map { run.differences(from: $0) } ?? [:]
            Grid(alignment: .leading, horizontalSpacing: 22) {
                if other != nil {
                    GridRow { Text(" "); Text(L("Run")); Text(L("Reference")); Text("Δ") }.font(.caption)
                }
                ForEach(run.metrics.keys.sorted(), id: \.self) { key in
                    GridRow {
                        Text(key)
                        Text(number(run.metrics[key]))
                        if let other {
                            Text(number(other.metrics[key]))
                            Text(number(delta[key]))
                        }
                    }
                }
            }.monospacedDigit()
            ForEach(Array(run.checks.enumerated()), id: \.offset) { _, check in
                HStack(alignment: .firstTextBaseline) {
                    icon(check.state)
                    Text(check.title).frame(width: 155, alignment: .leading)
                    Text(check.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            let steps = run.recommendations
            if !steps.isEmpty {
                Text(L("Recommended next steps")).font(.headline).padding(.top, 4)
                ForEach(steps) { step in
                    HStack(alignment: .firstTextBaseline) {
                        Text(step.text).fixedSize(horizontal: false, vertical: true)
                        if let action = step.action, model.canPrepareFollowUp(action, for: run) {
                            Button(title(action)) {
                                if action == .meshStudy { confirmStudy = true } else { model.prepareFollowUp(action, for: run) }
                            }
                        }
                    }
                }
                .confirmationDialog(L("Replace the current study queue with three mesh sizes? No solver will start."),
                                    isPresented: $confirmStudy, titleVisibility: .visible) {
                    Button(L("Prepare study")) { model.prepareFollowUp(.meshStudy, for: run) }
                }
            }
            DisclosureGroup(L("Solver inputs and environment")) {
                Text(inputs(run)).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.font(.callout)
    }

    private func title(_ action: RunRecommendation.Action) -> String {
        switch action {
        case .meshStudy: return L("Prepare three-mesh study…")
        case .runUntilConverged: return L("Prepare run until converged")
        case .finerFEMMesh: return L("Prepare finer mesh")
        }
    }

    private func inputs(_ run: SimulationRun) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let settings = (try? encoder.encode(run.configuration)).map { String(decoding: $0, as: UTF8.self) } ?? "—"
        return "SHA-256 · " + (run.geometryHash ?? "—") + "\n" +
            run.environment.sorted { $0.key < $1.key }.map { $0.key + " · " + $0.value }.joined(separator: "\n") + "\n" + settings
    }

    private func number(_ value: Double?) -> String { value.map { String(format: "%.6g", $0) } ?? "—" }

    @ViewBuilder private func icon(_ state: ResultCheck.State) -> some View {
        switch state {
        case .pass: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel(L("Passed"))
        case .review: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityLabel(L("Review"))
        case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).accessibilityLabel(L("Failed"))
        case .unknown: Image(systemName: "questionmark.circle").foregroundStyle(.secondary).accessibilityLabel(L("Not assessed"))
        }
    }
}

struct RunVerdictLabel: View {
    let verdict: ResultVerdict

    var body: some View {
        Label { Text(verdict.title) } icon: { Image(systemName: symbol).foregroundStyle(color) }
    }

    private var symbol: String {
        switch verdict {
        case .supported: return "checkmark.seal.fill"
        case .incomplete: return "questionmark.circle"
        case .limited: return "exclamationmark.triangle.fill"
        case .unusable: return "xmark.octagon.fill"
        }
    }

    private var color: Color {
        switch verdict {
        case .supported: return .green
        case .incomplete: return .secondary
        case .limited: return .orange
        case .unusable: return .red
        }
    }
}

/// Rating of the latest finished run below the solver controls, with the way to the full report.
struct LatestRunVerdict: View {
    let model: WorkbenchModel
    let moduleID: String

    var body: some View {
        if let run = model.project.runs.last(where: { $0.module == moduleID }), let verdict = run.verdict {
            HStack {
                Text(L("Last run")).foregroundStyle(.secondary)
                RunVerdictLabel(verdict: verdict)
                Button(L("Open result report")) { model.selection = .project }
                    .buttonStyle(.link)
            }
            .font(.callout)
        }
    }
}

struct ProjectBackupsCard: View {
    let model: WorkbenchModel
    @State private var pending: ProjectBackup?

    var body: some View {
        if model.projectBundleURL != nil {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L("Project backups")).font(.title2.bold())
                    Spacer()
                    Button(L("Back up now")) { model.backUpProjectNow() }.disabled(model.isComputeBusy)
                }
                Text(L("Kernfield also backs up before removing geometry, re-tessellating, restoring and upgrading. The newest 10 stay in the project."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                ForEach(model.projectBackups) { backup in
                    HStack {
                        Text(backup.created.formatted(date: .abbreviated, time: .shortened)).monospacedDigit()
                        Text(backup.reason.title).foregroundStyle(.secondary)
                        if !backup.includesGeometry {
                            Text(L("Settings only")).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L("Restore…")) { pending = backup }
                            .disabled(model.isComputeBusy || model.recoveryAvailable)
                    }.font(.callout)
                }
            }
            .confirmationDialog(L("Restore this backup? The current state is backed up first; runs stay in the history."),
                                isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                                titleVisibility: .visible, presenting: pending) { backup in
                Button(L("Restore")) { model.restoreProjectBackup(backup) }
            }
        }
    }
}
