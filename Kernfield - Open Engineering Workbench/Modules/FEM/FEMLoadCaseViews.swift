//
//  FEMLoadCaseViews.swift
//  Kernfield - Open Engineering Workbench
//
//  Choosing, weighting and comparing load cases.
//

import SwiftUI

/// Table of the saved load cases. The same cases drive FEM, Topo-Opt and generative design.
struct FEMLoadCaseTable: View {
    @Environment(WorkbenchModel.self) private var model
    /// Off where the loads themselves cannot be edited, as on the Topo-Opt page.
    var allowsEditing = true
    var showsWeight = true

    var body: some View {
        @Bindable var model = model
        let activeID = model.femSettings.activeLoadCaseID
        let isLast = model.femSettings.loadCases.filter(\.isIncluded).count == 1
        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
            GridRow {
                Text("Use"); Text("Load case"); Text("Contents")
                if showsWeight { Text("Weight") }
                if allowsEditing { Text("") }
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Divider().gridCellUnsizedAxes(.horizontal)
            ForEach(model.femSettings.currentLoadCases) { item in
                GridRow {
                    Toggle(item.name, isOn: binding(item.id, \.isIncluded, fallback: true))
                        .labelsHidden()
                        .disabled(isLast && item.isIncluded)
                        .help(isLast && item.isIncluded ? L("At least one load case must stay ticked.") : L("Use this load case in FEM and Topo-Opt"))
                    if allowsEditing {
                        TextField("Name", text: binding(item.id, \.name, fallback: ""))
                            .frame(minWidth: 110, maxWidth: 200)
                    } else {
                        Text(item.name)
                    }
                    Text(Self.contents(item)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    if showsWeight {
                        Stepper(value: binding(item.id, \.weight, fallback: 1), in: 0.25...10, step: 0.25) {
                            Text(item.weight.formatted(.number.precision(.fractionLength(0...2)))).monospacedDigit().frame(width: 34, alignment: .trailing)
                        }
                        .disabled(!item.isIncluded)
                    }
                    if allowsEditing {
                        HStack {
                            if item.id == activeID {
                                Label("Shown below", systemImage: "eye.fill").font(.caption).foregroundStyle(.tint)
                            } else {
                                Button("Show and edit") { model.activateFEMLoadCase(item.id) }
                            }
                            Button("Delete", systemImage: "trash") { model.deleteFEMLoadCase(item.id) }
                                .labelStyle(.iconOnly)
                                .help(L("Delete this load case"))
                        }
                        .controlSize(.small)
                    }
                }
            }
        }
        .disabled(model.isComputeBusy || model.isFEMSimulationRunning)
    }

    private func binding<Value>(_ id: UUID, _ path: WritableKeyPath<FEMLoadCase, Value>, fallback: Value) -> Binding<Value> {
        Binding(
            get: { model.femSettings.loadCases.first { $0.id == id }?[keyPath: path] ?? fallback },
            set: { value in
                guard let index = model.femSettings.loadCases.firstIndex(where: { $0.id == id }) else { return }
                model.femSettings.loadCases[index][keyPath: path] = value
            }
        )
    }

    static func contents(_ item: FEMLoadCase) -> String {
        var parts = [L("\(item.surfaceLoads.count) loads")]
        if !item.surfaceMoments.isEmpty { parts.append(L("\(item.surfaceMoments.count) moments")) }
        if (item.rotation?.revolutionsPerMinute ?? 0) != 0 { parts.append(L("rotation")) }
        parts.append(L("\(item.surfaceSupports.count + (item.autoFixMinZ ? 1 : 0)) supports"))
        return parts.joined(separator: " · ")
    }
}

/// What the next run does with the load cases, and why it may use fewer than ticked.
struct FEMLoadCaseNotice: View {
    @Environment(WorkbenchModel.self) private var model
    /// The optimiser always takes every ticked case; FEM has limits.
    var forFEM = true

    var body: some View {
        let settings = model.femSettings
        let used = forFEM ? settings.solvedLoadCases : settings.includedLoadCases
        if !settings.loadCases.isEmpty {
            if forFEM, let problem = settings.severalLoadCasesProblem {
                note(problem, warning: true)
            } else if used.count == 1, !settings.loadCases.contains(where: { $0.id == used[0].id }) {
                note(L("The loads shown are not a saved load case. Runs use only them; choose “Show and edit” on a saved case to use all ticked ones."), warning: true)
            } else {
                note(used.count == 1 ? L("The next run uses only “\(used[0].name)”.") : L("The next run solves \(used.count) load cases, each on its own."), warning: false)
            }
        }
    }

    private func note(_ text: String, warning: Bool) -> some View {
        Label(text, systemImage: warning ? "exclamationmark.triangle" : "checkmark.circle")
            .font(.caption)
            .foregroundStyle(warning ? Color.orange : Color.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Load case box of the FEM load page.
struct FEMLoadCaseBox: View {
    @Environment(WorkbenchModel.self) private var model
    var allowsCombinations = true

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 12) {
                if model.femSettings.loadCases.isEmpty {
                    Text("Loads that act at different times belong in separate load cases. Save the loads below as the first case, then add more.")
                        .foregroundStyle(.secondary)
                } else {
                    FEMLoadCaseTable()
                    FEMLoadCaseNotice()
                }
                HStack {
                    Button(model.femSettings.loadCases.isEmpty ? L("Save as load case") : L("Add load case"), systemImage: "plus") {
                        model.saveCurrentFEMLoadCase()
                    }
                    .fieldInfo(L("Copies the loads and supports shown below into a new load case. Changes below are saved in the case that is shown."))
                    if allowsCombinations, model.femSettings.loadCases.count >= 2 || !model.femSettings.loadCombinations.isEmpty {
                        Picker("Combination", selection: Binding(get: { Optional<UUID>.none }, set: { if let id = $0 { model.activateFEMLoadCombination(id) } })) {
                            Text("Apply combination…").tag(Optional<UUID>.none)
                            ForEach(model.femSettings.loadCombinations) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 220)
                        Button("New combination", systemImage: "plus") { model.createFEMLoadCombinationFromFirstTwoCases() }
                            .disabled(model.femSettings.loadCases.count < 2)
                            .fieldInfo(L("A combination adds the loads of several cases, as if they acted at the same time. Opposite forces then cancel. For loads that act one after the other, tick the cases instead."))
                    }
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        } label: {
            FieldInfoLabel(title: L("Load cases"),
                           info: L("Every ticked load case is solved on its own. FEM shows the worst value of all cases, and Topo-Opt builds one part that carries each of them. The weight only matters for Topo-Opt."))
        }
    }
}

/// Result per load case, with the choice of what the viewer shows.
struct FEMLoadCaseResultBox: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        if model.femLoadCaseResults.count > 1 {
            let yield = model.femEffectiveMaterial?.yieldStrengthPa
            GroupBox("Load cases") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Shown", selection: Binding(get: { model.femShownLoadCaseID }, set: { model.showFEMLoadCaseResult($0) })) {
                        Text("Worst value of all load cases").tag(Optional<UUID>.none)
                        ForEach(model.femLoadCaseResults) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .frame(maxWidth: 380)
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                        GridRow { Text("Load case"); Text("Peak von Mises"); Text("Largest displacement"); Text("Safety factor") }
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Divider().gridCellUnsizedAxes(.horizontal)
                        ForEach(model.femLoadCaseResults) { item in
                            GridRow {
                                Text(item.name).fontWeight(item.id == governing ? .semibold : .regular)
                                Text(item.results.maxVonMises.map { String(format: "%.2f MPa", $0 / 1e6) } ?? "—")
                                Text(String(format: "%.4g mm", item.results.maxDisplacementMagnitude * 1000))
                                Text(safety(item, yield: yield))
                            }
                            .monospacedDigit()
                        }
                    }
                    if model.femShownLoadCaseID == nil {
                        Text("Every location shows the load case that is worst there. The deformation slider shows the shape of the load case that moves most: \(mostDeformedName).")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
        }
    }

    private var mostDeformedName: String {
        FEMNodalResults.mostDeformed(model.femLoadCaseResults.map(\.results)).map { model.femLoadCaseResults[$0].name } ?? "—"
    }

    private var governing: UUID? {
        model.femLoadCaseResults.max { ($0.results.maxVonMises ?? 0) < ($1.results.maxVonMises ?? 0) }?.id
    }

    private func safety(_ item: FEMLoadCaseResult, yield: Double?) -> String {
        guard let yield, let peak = item.results.maxVonMises, peak > 0 else { return "—" }
        return String(format: "%.2f", yield / peak)
    }
}
