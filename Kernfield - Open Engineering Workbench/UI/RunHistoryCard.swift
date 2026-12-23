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
                Picker(L("Run"), selection: Binding(get: { run.id }, set: { selected = $0; baseline = nil })) {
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
        run.started.formatted(date: .abbreviated, time: .standard) + " · " + run.name + " · " + run.status.rawValue
    }

    private func report(_ run: SimulationRun, other: SimulationRun?) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L("Result assessment")).font(.headline)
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
            if run.module == "cfd.openfoam", run.status == .completed,
               let hash = run.geometryHash, hash == model.activeGeometrySHA256,
               let config = run.configuration, config == (try? ProjectModuleConfiguration(model.cfdSettings)) {
                Button(L("Prepare three-mesh study…")) { confirmStudy = true }
                    .disabled(model.isComputeBusy || model.isCFDStudyRunning)
                    .confirmationDialog(L("Replace the current study queue with three mesh sizes? No solver will start."),
                                        isPresented: $confirmStudy, titleVisibility: .visible) {
                        Button(L("Prepare study")) {
                            guard model.verifyCaseGeometry(moduleID: run.module) else { return }
                            model.setCFDStudy(.meshIndependence(baseCellSizeMillimetres: model.cfdSettings.cellSizeMillimetres,
                                                                name: "GCI-" + run.id.uuidString.prefix(8)))
                            model.selection = .module(run.module)
                            model.cfdStep = .run
                        }
                    }
            }
            DisclosureGroup(L("Solver inputs and environment")) {
                Text(inputs(run)).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
        }.font(.callout)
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
