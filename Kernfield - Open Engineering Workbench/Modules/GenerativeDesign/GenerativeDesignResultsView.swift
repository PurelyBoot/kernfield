//
//  GenerativeDesignResultsView.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

struct GenerativeResultsPage: View {
    @Environment(WorkbenchModel.self) private var model
    @Bindable var state: GenerativeDesignState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let result = state.selectedResult {
                if state.results.count > 1 {
                    Picker("Run", selection: Binding(get: { result.id }, set: { model.selectGenerativeResult($0) })) {
                        ForEach(state.results.reversed()) { r in
                            Text(verbatim: "\(r.process.shortTitle) · \(Int((r.settings.volumeFraction * 100).rounded())) % · \(r.finishedAt.formatted(date: .omitted, time: .shortened))").tag(r.id)
                        }
                    }
                    .frame(maxWidth: 420)
                }
                preview(result)
                metrics(result)
                rules(result)
                if !state.comparison.isEmpty { comparison }
                actions(result)
                if !result.notes.isEmpty {
                    GroupBox("Notes") {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(result.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            } else {
                ContentUnavailableView("No result yet", systemImage: "wand.and.stars",
                                       description: Text("Run the optimisation on the Run step."))
            }
        }
        .onAppear {
            if state.previewMesh == nil, let result = state.selectedResult { model.selectGenerativeResult(result.id) }
        }
    }

    private func preview(_ result: GenerativeDesignResult) -> some View {
        GroupBox {
            if let mesh = state.previewMesh {
                ResultsPreviewView(
                    mesh: mesh,
                    deformationScale: .constant(0),
                    showDeformationSlider: false,
                    exportBaseName: "generative-\(result.process.shortTitle)-\(model.project.name)",
                    exportDirectoryURL: model.exportsDirectoryURL(for: .generativeDesign),
                    showExtremaLabels: model.showFieldExtremaLabels
                )
                .frame(minHeight: 360)
            } else {
                ProgressView("Building the surface…")
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
    }

    private func metrics(_ result: GenerativeDesignResult) -> some View {
        GroupBox("Result") {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    metric(L("Mass"), String(format: "%.3f kg", result.massKilograms),
                           String(format: L("−%.0f%% of the design space (%.3f kg)"), result.massReduction * 100, result.baselineMassKilograms))
                    metric(L("Stiffness"), String(format: "%.0f %%", result.relativeStiffness * 100),
                           String(format: L("of the full design space · compliance %.3g J"), result.compliance))
                }
                GridRow {
                    metric(L("Max. displacement"), String(format: "%.3f mm", result.maxDisplacementMetres * 1000), L("voxel solver, linear elastic"))
                    metric(L("Peak von Mises"), String(format: "%.0f MPa", result.peakVonMisesPa / 1e6),
                           result.yieldStrengthPa.map { String(format: L("Rp %.0f MPa · element centres on a voxel grid, check in FEM"), $0 / 1e6) } ?? L("check in FEM"))
                }
                GridRow {
                    metric(L("Grid"), String(format: "%.1f mm", result.domain.cellMillimetres.max()),
                           String(format: L("%d design elements · %d iterations"), result.domain.designable.filter { $0 }.count, result.history.count))
                    metric(L("Stiffness per mass"), String(format: "%.2f×", result.specificStiffness), L("relative to the full design space"))
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func metric(_ title: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold).monospacedDigit())
            Text(detail).font(.caption2).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func rules(_ result: GenerativeDesignResult) -> some View {
        GroupBox(String(format: L("Manufacturing rules · %@"), result.process.title)) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(result.checks) { check in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: check.passed ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(check.passed ? .green : .red)
                            .accessibilityLabel(check.passed ? L("Passed") : L("Failed"))
                        VStack(alignment: .leading, spacing: 2) {
                            Text(check.title).font(.callout.weight(.medium))
                            Text(check.detail).font(.caption)
                            Text(check.why).font(.caption).foregroundStyle(.secondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if result.process == .milling3Axis, !result.pocketFloorsMillimetres.isEmpty {
                    Text(String(format: L("Tool axis %@ · cutter Ø %.1f mm"), result.settings.toolAxis.title, result.settings.toolDiameterMillimetres))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var comparison: some View {
        let rows = state.comparison
        let bestStiffness = rows.map(\.specificStiffness).max() ?? 1
        return GroupBox("Process comparison") {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Text("Process").bold()
                    Text("Mass").bold()
                    Text("Stiffness").bold()
                    Text("Stiffness / mass").bold()
                    Text("Rules").bold()
                }
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(rows) { r in
                    GridRow {
                        Button(r.process.title) { model.selectGenerativeResult(r.id) }
                            .buttonStyle(.link)
                        Text(String(format: "%.3f kg", r.massKilograms)).monospacedDigit()
                        Text(String(format: "%.0f %%", r.relativeStiffness * 100)).monospacedDigit()
                        HStack(spacing: 4) {
                            Text(String(format: "%.2f×", r.specificStiffness)).monospacedDigit()
                            if r.specificStiffness >= bestStiffness - 1e-9 {
                                Image(systemName: "star.fill").foregroundStyle(.yellow).accessibilityLabel(L("Best"))
                            }
                        }
                        Image(systemName: r.allRulesPassed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(r.allRulesPassed ? .green : .orange)
                            .accessibilityLabel(r.allRulesPassed ? L("All rules met") : L("Some rules not met"))
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("Same loads, supports and material budget for every process. Stiffness is relative to the full design space; freer processes usually reach more stiffness for the same mass.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding([.horizontal, .bottom], 8)
        }
    }

    private func actions(_ result: GenerativeDesignResult) -> some View {
        GroupBox("Export and hand-over") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Button("Open in CAD", systemImage: "cube") { Task { await model.sendGenerativeResultToCAD() } }
                        .help(result.process == .milling3Axis
                              ? L("Rebuilds the part as sketches with lines and fillets plus extrusions, one per depth level.")
                              : L("Adds the smoothed surface as a faceted body."))
                    Button("Check in FEM", systemImage: "checkmark.shield") { Task { await model.sendGenerativeResultToFEM() } }
                        .help(L("Activates the result surface as project geometry; mesh and solve it with CalculiX."))
                        .disabled(model.isComputeBusy)
                }
                HStack(spacing: 10) {
                    Button("STEP", systemImage: "square.and.arrow.up") { model.exportGenerativeSTEP() }
                    Button("STL", systemImage: "square.and.arrow.up") { model.exportGenerativeSTL() }
                    Button("3MF", systemImage: "printer") { model.exportGenerative3MF() }
                    Button("Report CSV", systemImage: "tablecells") { model.exportGenerativeReportCSV() }
                }
                Text(state.statusText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
