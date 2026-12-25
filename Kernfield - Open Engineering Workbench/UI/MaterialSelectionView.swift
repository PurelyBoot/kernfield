//
//  MaterialSelectionView.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Requirements, ranking and property map.
struct MaterialSelectionView: View {
    @Environment(WorkbenchModel.self) private var model
    @Binding var selection: MaterialSelection
    @Binding var selected: UUID?
    let onOpen: (UUID) -> Void
    @State private var x = MaterialProperty.density
    @State private var y = MaterialProperty.yieldStrength
    @State private var showsRejected = false

    var body: some View {
        let materials = model.availableMaterials
        let result = selection.evaluate(materials)
        let shown = result.candidates.map(\.material)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                requirements
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            axis(L("Horizontal"), $x)
                            axis(L("Vertical"), $y)
                            Button("Axes for the goal") { (x, y) = selection.objective.axes }
                        }
                        AshbyChart(materials: shown, x: x, y: y, selection: selection, selected: $selected)
                    }
                    .padding(.vertical, 4)
                } label: {
                    Text("Property map (Ashby)")
                }
                ranking(result)
            }
            .padding(24)
            .frame(maxWidth: 1_100, alignment: .leading)
        }
        .onChange(of: selection.objective) { _, goal in (x, y) = goal.axes }
    }

    private func axis(_ title: String, _ value: Binding<MaterialProperty>) -> some View {
        Picker(title, selection: value) {
            ForEach(MaterialProperty.allCases.filter(\.isPositive)) { Text($0.title).tag($0) }
        }
        .frame(maxWidth: 330)
    }

    private var requirements: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("Goal", selection: $selection.objective) {
                        ForEach(MaterialObjective.allCases) { Text($0.title).tag($0) }
                    }
                    .frame(maxWidth: 420)
                    Text(verbatim: selection.objective.formula).font(.callout.monospaced()).foregroundStyle(.secondary)
                }
                HStack(spacing: 14) {
                    ForEach(MaterialCategory.allCases) { category in
                        Toggle(category.title, isOn: Binding(
                            get: { selection.categories.contains(category) },
                            set: { if $0 { selection.categories.insert(category) } else { selection.categories.remove(category) } }
                        ))
                    }
                }
                HStack {
                    Text("Operating temperature")
                    TextField("T", value: $selection.operatingCelsius, format: .number).labelsHidden().textFieldStyle(.roundedBorder).frame(width: 70)
                    Text(verbatim: "°C")
                    Toggle("Only guaranteed strength values", isOn: $selection.needsLowerBounds)
                        .help(L("Accepts minimum values and 5 % fractiles only. Typical and mean values are left out."))
                }
                ForEach($selection.requirements) { $requirement in
                    HStack {
                        Picker("Property", selection: $requirement.property) {
                            ForEach(MaterialProperty.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden().frame(width: 240)
                        Picker("Limit", selection: $requirement.limit) { ForEach(MaterialRequirement.Limit.allCases) { Text($0.title).tag($0) } }
                            .labelsHidden().frame(width: 60)
                        TextField("Value", value: Binding(get: { requirement.value / requirement.property.scale }, set: { requirement.value = $0 * requirement.property.scale }), format: .number)
                            .labelsHidden().textFieldStyle(.roundedBorder).frame(width: 90)
                        Text(requirement.property.unit)
                        Button("Remove", systemImage: "trash") { let id = requirement.id; selection.requirements.removeAll { $0.id == id } }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                    .onChange(of: requirement.property) { old, new in
                        // The typed number stays, only its unit changes.
                        requirement.value = requirement.value / old.scale * new.scale
                    }
                }
                HStack {
                    Button("Add requirement", systemImage: "plus") { selection.requirements.append(MaterialRequirement(property: .yieldStrength, value: 200e6)) }
                    if let stress = femStress {
                        Button("Take over from the FEM result") { takeOver(stress) }
                            .help(L("Yield strength at least \(MaterialProperty.yieldStrength.formatted(stress)): highest stress times safety factor. Also takes the operating temperature."))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        } label: {
            Text("Requirements")
        }
    }

    /// Stress of the current FEM result times the safety factor asked for.
    private var femStress: Double? {
        guard let peak = model.femResultsSummary?.maxVonMises, peak > 0, !model.femSettings.nonlinear.plasticity else { return nil }
        return peak * max(model.topoSettings.safetyFactor, 1)
    }

    private func takeOver(_ stress: Double) {
        selection.requirements.removeAll { $0.property == .yieldStrength && $0.limit == .atLeast }
        selection.requirements.append(MaterialRequirement(property: .yieldStrength, value: stress))
        if model.femSettings.temperature.isEnabled { selection.operatingCelsius = model.femSettings.temperature.operatingCelsius }
    }

    private func ranking(_ result: MaterialSelection.Result) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if result.candidates.isEmpty {
                    Text("No material meets all requirements. The reasons are listed below.").foregroundStyle(.orange)
                }
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    if !result.candidates.isEmpty {
                        GridRow { Text(verbatim: "#"); Text("Material"); Text("Index"); Text("Density ρ"); Text("Yield strength Rp0.2"); Text("Check"); Text(verbatim: "") }
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    ForEach(Array(result.candidates.enumerated()), id: \.element.id) { place, candidate in
                        GridRow {
                            Text(verbatim: "\(place + 1)").foregroundStyle(.secondary)
                            Button(candidate.material.name) { selected = candidate.id }
                                .buttonStyle(.plain).fontWeight(candidate.id == selected ? .semibold : .regular)
                            Text(verbatim: String(format: "%.0f %%", candidate.relative * 100)).monospacedDigit()
                            Text(MaterialProperty.density.formatted(candidate.material.densityKgM3)).monospacedDigit()
                            Text(candidate.material.yieldStrengthPa.map(MaterialProperty.yieldStrength.formatted) ?? "–").monospacedDigit()
                            Text(candidate.notes.joined(separator: "\n")).font(.caption).foregroundStyle(.secondary).frame(maxWidth: 320, alignment: .leading)
                            Button("Show") { onOpen(candidate.id) }.controlSize(.small)
                        }
                    }
                }
                if !result.rejected.isEmpty {
                    DisclosureGroup(L("Not suitable or values missing: \(result.rejected.count)"), isExpanded: $showsRejected) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(result.rejected) { item in
                                HStack(alignment: .firstTextBaseline) {
                                    Image(systemName: item.isMissingData ? "questionmark.circle" : "xmark.circle").foregroundStyle(.secondary)
                                    Text(item.material.name).frame(width: 240, alignment: .leading)
                                    Text(item.reasons.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 6)
                    }
                }
                Text("The ranking compares material values only. Shape, joining, corrosion, manufacture and availability are not part of it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        } label: {
            Text("Suitable materials: \(result.candidates.count)")
        }
    }
}
