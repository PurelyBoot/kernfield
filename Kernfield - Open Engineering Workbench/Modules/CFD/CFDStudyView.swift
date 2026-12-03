//
//  CFDStudyView.swift
//  Kernfield - Open Engineering Workbench
//

import Charts
import SwiftUI

/// Run page: parameter study, mesh independence study and overnight queue.
struct CFDStudyView: View {
    @Environment(WorkbenchModel.self) private var model

    private enum Mode: String, CaseIterable, Identifiable {
        case parameter, mesh, queue
        var id: String { rawValue }
        var title: String {
            switch self {
            case .parameter: return L("Parameter study")
            case .mesh: return L("Mesh study")
            case .queue: return L("Queue")
            }
        }
    }

    @State private var mode: Mode = .parameter
    @State private var parameter: CFDStudyParameter = .angleOfAttack
    @State private var valuesText = "0, 4, 8, 12"

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Runs several cases one after another — each one is created, meshed and solved with the settings above, so it can run unattended (e.g. overnight). Every variant stays a normal case you can open later; results go to exports/CFD/study-….")
                .font(.caption)
                .foregroundStyle(.secondary)

            Picker("Study", selection: $mode) {
                ForEach(Mode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .disabled(model.isCFDStudyRunning)

            setup
                .disabled(model.isCFDStudyRunning)

            if let study = model.cfdStudy {
                Divider()
                jobList(study)
                results(study)
            }
        }
    }

    @ViewBuilder
    private var setup: some View {
        switch mode {
        case .parameter:
            HStack {
                Picker("Parameter", selection: $parameter) {
                    ForEach(CFDStudyParameter.allCases) { Text("\($0.title) (\($0.unit))").tag($0) }
                }
                .frame(maxWidth: 260)
                TextField("Values", text: $valuesText)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                    .help(L("Comma-separated values, or start:step:end (e.g. 0:2:10)."))
                Button("Create study", systemImage: "plus.rectangle.on.rectangle") {
                    let values = CFDStudy.parseValues(valuesText)
                    model.setCFDStudy(.parameter(parameter, values: values, name: "\(parameter.title) \(valuesText)"))
                }
                .disabled(CFDStudy.parseValues(valuesText).isEmpty)
            }
            if parameter == .angleOfAttack {
                Text("The body is pitched nose-up about its centre in each case; drag and lift stay along and across the freestream.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        case .mesh:
            HStack {
                Text(L("Coarse \(CFDStudy.format(model.cfdSettings.cellSizeMillimetres * 2)) mm · medium \(CFDStudy.format(model.cfdSettings.cellSizeMillimetres * CFDStudy.meshRefinementRatio)) mm · fine \(CFDStudy.format(model.cfdSettings.cellSizeMillimetres)) mm"))
                    .font(.caption.monospaced())
                Spacer()
                Button("Create mesh study", systemImage: "plus.rectangle.on.rectangle") {
                    model.setCFDStudy(.meshIndependence(
                        baseCellSizeMillimetres: model.cfdSettings.cellSizeMillimetres,
                        name: L("Mesh study \(CFDStudy.format(model.cfdSettings.cellSizeMillimetres)) mm")
                    ))
                }
            }
            Text("Three meshes, each √2 finer in cell size. If Cd changes by less than 2 % from medium to fine (and the GCI is below 5 %), the result no longer depends on the mesh.")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .queue:
            HStack {
                Button("Add current setup to queue", systemImage: "text.badge.plus") { model.addCurrentSetupToCFDQueue() }
                Text("Change settings between additions to queue different runs.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func jobList(_ study: CFDStudy) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(study.kind.title).font(.headline)
                Spacer()
                if model.isCFDStudyRunning {
                    Button("Stop study", systemImage: "stop.fill") { Task { await model.cancelCFDStudy() } }
                } else {
                    Button("Start study", systemImage: "play.fill") { model.startCFDStudy() }
                        .disabled(!study.jobs.contains { $0.status == .queued } || model.isComputeBusy)
                }
            }
            ForEach(study.jobs) { job in
                HStack(spacing: 8) {
                    Image(systemName: job.status.symbol)
                        .foregroundStyle(job.status == .failed ? Color.red : job.status == .done ? Color.green : Color.secondary)
                    Text(job.label)
                    Spacer()
                    if let cd = job.cd, let cl = job.cl {
                        Text(String(format: "Cd %.4f · Cl %.4f", cd, cl)).font(.caption.monospaced())
                    }
                    if let cells = job.cells {
                        Text(L("\(cells) cells")).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Text(job.status.title).font(.caption).foregroundStyle(.secondary)
                    if job.status != .running, !model.isCFDStudyRunning {
                        Button {
                            model.removeCFDStudyJob(job.id)
                        } label: {
                            Image(systemName: "minus.circle")
                                .accessibilityLabel(L("Remove \(job.label) from the study"))
                        }
                        .buttonStyle(.borderless)
                        .help(L("Remove from the study"))
                    }
                }
                if job.status == .failed, let message = job.message {
                    Text(message).font(.caption).foregroundStyle(.red).lineLimit(3)
                }
            }
        }
    }

    @ViewBuilder
    private func results(_ study: CFDStudy) -> some View {
        let finished = study.finishedJobs
        if finished.count >= 2 {
            switch study.kind {
            case .parameter(let parameter):
                Chart {
                    ForEach(finished) { job in
                        LineMark(x: .value(parameter.title, job.value), y: .value("Cd", job.cd ?? 0))
                            .foregroundStyle(by: .value(L("Coefficient"), "Cd"))
                        PointMark(x: .value(parameter.title, job.value), y: .value("Cd", job.cd ?? 0))
                            .foregroundStyle(by: .value(L("Coefficient"), "Cd"))
                        LineMark(x: .value(parameter.title, job.value), y: .value("Cl", job.cl ?? 0))
                            .foregroundStyle(by: .value(L("Coefficient"), "Cl"))
                        PointMark(x: .value(parameter.title, job.value), y: .value("Cl", job.cl ?? 0))
                            .foregroundStyle(by: .value(L("Coefficient"), "Cl"))
                    }
                }
                .chartXAxisLabel("\(parameter.title) [\(parameter.unit)]")
                .frame(height: 200)
                if parameter == .angleOfAttack,
                   let best = finished.max(by: { ($0.cl ?? 0) / max(abs($0.cd ?? 1), 1e-9) < ($1.cl ?? 0) / max(abs($1.cd ?? 1), 1e-9) }),
                   let cd = best.cd, let cl = best.cl {
                    Text(L("Best glide ratio L/D = \(String(format: "%.1f", cl / max(abs(cd), 1e-9))) at \(CFDStudy.format(best.value))°."))
                        .font(.caption)
                }
            case .meshIndependence:
                Chart(finished) { job in
                    LineMark(x: .value(L("Cells"), job.cells ?? 0), y: .value("Cd", job.cd ?? 0))
                    PointMark(x: .value(L("Cells"), job.cells ?? 0), y: .value("Cd", job.cd ?? 0))
                }
                .chartXAxisLabel(L("Cells"))
                .frame(height: 180)
                if let independence = CFDMeshIndependence(study: study) {
                    Label(independence.verdict, systemImage: independence.isIndependent ? "checkmark.seal" : "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(independence.isIndependent ? Color.green : Color.orange)
                }
            case .queue:
                EmptyView()
            }
        }
    }
}
