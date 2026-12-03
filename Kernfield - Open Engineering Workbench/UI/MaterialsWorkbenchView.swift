//
//  MaterialsWorkbenchView.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Categorized material library (catalog + project customs).
struct MaterialsWorkbenchView: View {
    @Environment(WorkbenchModel.self) private var model

    @State private var selectedCategory: MaterialCategory = .metals
    @State private var selectedFamily: String?
    @State private var selectedMaterialID: UUID?
    @State private var searchText = ""
    @State private var materialEditor: CustomMaterialEditorState?

    private var families: [String] {
        Array(Set(filteredByCategory.map(\.family))).sorted()
    }

    private var filteredByCategory: [EngineeringMaterial] {
        model.availableMaterials.filter { $0.category == selectedCategory }
    }

    private var listedMaterials: [EngineeringMaterial] {
        let base: [EngineeringMaterial]
        if let selectedFamily {
            base = filteredByCategory.filter { $0.family == selectedFamily }
        } else {
            base = filteredByCategory
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return base.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        return base.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.family.localizedCaseInsensitiveContains(query)
                || ($0.notes?.localizedCaseInsensitiveContains(query) ?? false)
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var selectedMaterial: EngineeringMaterial? {
        guard let selectedMaterialID else { return listedMaterials.first }
        return model.availableMaterials.first { $0.id == selectedMaterialID } ?? listedMaterials.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 16)

            Divider()

            HStack(spacing: 0) {
                categorySidebar
                    .frame(width: 220)
                Divider()
                materialList
                    .frame(width: 280)
                Divider()
                materialDetail
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            if selectedFamily == nil {
                selectedFamily = families.first
            }
            if selectedMaterialID == nil {
                selectedMaterialID = listedMaterials.first?.id
            }
        }
        .onChange(of: selectedCategory) { _, _ in
            selectedFamily = families.first
            selectedMaterialID = listedMaterials.first?.id
        }
        .onChange(of: selectedFamily) { _, _ in
            selectedMaterialID = listedMaterials.first?.id
        }
        .sheet(item: $materialEditor) { state in
            CustomMaterialEditorSheet(state: state) { material in
                model.upsertCustomMaterial(material)
                selectedCategory = material.category
                selectedFamily = material.family
                selectedMaterialID = material.id
                materialEditor = nil
            } onCancel: {
                materialEditor = nil
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Materials")
                    .font(.largeTitle.weight(.semibold))
                Text("Catalog by category · FEM picks a material; customs are stored in the project")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Add custom…") {
                materialEditor = .create(category: selectedCategory, family: selectedFamily ?? "Custom")
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private var categorySidebar: some View {
        List(selection: Binding(
            get: {
                CategorySelection(category: selectedCategory, family: selectedFamily)
            },
            set: { selection in
                selectedCategory = selection.category
                selectedFamily = selection.family
            }
        )) {
            ForEach(MaterialCategory.allCases) { category in
                Section {
                    let categoryFamilies = Array(Set(model.availableMaterials.filter { $0.category == category }.map(\.family))).sorted()
                    ForEach(categoryFamilies, id: \.self) { family in
                        Label(family, systemImage: category.systemImage)
                            .tag(CategorySelection(category: category, family: family))
                    }
                } header: {
                    Text(category.title)
                }
            }
        }
        .listStyle(.sidebar)
    }

    private var materialList: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Search", text: $searchText)
                .textFieldStyle(.roundedBorder)
                .padding(12)

            List(selection: $selectedMaterialID) {
                ForEach(listedMaterials) { material in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            Text(material.name)
                                .font(.body.weight(.medium))
                            if !material.isCatalogEntry {
                                Text("Custom")
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.accentColor.opacity(0.2)))
                            }
                        }
                        Text(material.summaryLine)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    .tag(material.id)
                }
            }
            .listStyle(.plain)
        }
    }

    @ViewBuilder
    private var materialDetail: some View {
        if let material = selectedMaterial {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(material.name)
                            .font(.title2.weight(.semibold))
                        Text("\(material.category.title) · \(material.family)")
                            .foregroundStyle(.secondary)
                        if let notes = material.notes, !notes.isEmpty {
                            Text(notes)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.top, 4)
                        }
                    }

                    propertyGroup(L("Elastic")) {
                        propertyRow(L("Young’s modulus E"), value: String(format: L("%.2f GPa"), material.youngsModulusPa / 1e9))
                        propertyRow(L("Poisson’s ratio ν"), value: String(format: "%.2f", material.poissonsRatio))
                        propertyRow(L("Density ρ"), value: String(format: "%.0f kg/m³", material.densityKgM3))
                        if let g = material.shearModulusPa {
                            propertyRow(L("Shear modulus G"), value: String(format: L("%.1f GPa"), g / 1e9))
                        }
                        if material.isAnisotropic, let eDir = material.youngsModulusDirectionalPa, eDir.hasAny {
                            propertyRow(L("E directional (1/2/3)"), value: eDir.formatted(scale: 1e9, unit: "GPa", digits: 2))
                        }
                    }

                    propertyGroup(L("Strength (tension / compression)")) {
                        if let rp = material.yieldStrengthPa {
                            propertyRow(L("Yield Rp / elastic limit"), value: String(format: L("%.0f MPa"), rp / 1e6))
                        }
                        if let rm = material.ultimateTensileStrengthPa {
                            propertyRow(L("Ultimate tensile Rm"), value: String(format: L("%.0f MPa"), rm / 1e6))
                        }
                        if let rcy = material.compressiveYieldStrengthPa {
                            propertyRow(L("Compressive yield"), value: String(format: L("%.0f MPa"), rcy / 1e6))
                        }
                        if let rcu = material.ultimateCompressiveStrengthPa {
                            propertyRow(L("Ultimate compressive Rc"), value: String(format: L("%.0f MPa"), rcu / 1e6))
                        }
                        if material.isAnisotropic {
                            if let tDir = material.tensileStrengthDirectionalPa, tDir.hasAny {
                                propertyRow(L("Rm directional"), value: tDir.formatted(scale: 1e6, unit: "MPa", digits: 0))
                            }
                            if let cDir = material.compressiveStrengthDirectionalPa, cDir.hasAny {
                                propertyRow(L("Rc directional"), value: cDir.formatted(scale: 1e6, unit: "MPa", digits: 0))
                            }
                        }
                    }

                    propertyGroup(L("Plastic / deformation")) {
                        if let a = material.elongationAtBreakPercent {
                            propertyRow(L("Elongation at break A"), value: String(format: "%.0f %%", a))
                        }
                        if let et = material.plasticTangentModulusPa {
                            propertyRow(L("Plastic tangent modulus"), value: String(format: L("%.2f GPa"), et / 1e9))
                        }
                        if material.elongationAtBreakPercent == nil && material.plasticTangentModulusPa == nil {
                            Text("No plasticity data in catalog for this entry.")
                                .foregroundStyle(.secondary)
                        }
                    }

                    propertyGroup(L("Thermal and fatigue")) {
                        if let k = material.thermalConductivityWPerMK {
                            propertyRow(L("Thermal conductivity k"), value: String(format: "%.3g W/(m·K)", k))
                        }
                        if let c = material.specificHeatJPerKgK {
                            propertyRow(L("Specific heat c"), value: String(format: "%.0f J/(kg·K)", c))
                        }
                        if let alpha = material.thermalExpansionPerK {
                            propertyRow(L("Thermal expansion α"), value: String(format: "%.3g · 10⁻⁶/K", alpha * 1e6))
                        }
                        if let fatigue = material.fatigueStrengthPa {
                            propertyRow(L("Fatigue strength (R = −1)"), value: String(format: L("%.0f MPa at %.0e cycles"), fatigue / 1e6, material.fatigueStrengthCycles ?? 1e6))
                        }
                        if material.thermalConductivityWPerMK == nil && material.fatigueStrengthPa == nil {
                            Text("No thermal or fatigue data for this entry.")
                                .foregroundStyle(.secondary)
                        }
                    }

                    if material.isAnisotropic {
                        GroupBox("Anisotropy") {
                            Text("Directions: 1 = primary / fibre / XY · 2 = transverse · 3 = through-thickness / Z (FFF build).")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                        }
                    }

                    HStack {
                        if !material.isCatalogEntry {
                            Button("Edit custom…", systemImage: "pencil") {
                                materialEditor = .edit(material)
                            }
                            Button("Remove custom", role: .destructive) {
                                model.removeCustomMaterial(id: material.id)
                                selectedMaterialID = listedMaterials.first?.id
                            }
                        }
                        Spacer()
                        Button("Use in FEM", systemImage: "cube") {
                            model.femSettings.materialID = material.id
                            model.selection = .module("fem.calculix")
                            model.femStep = .setup
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding(24)
                .frame(maxWidth: 720, alignment: .leading)
            }
        } else {
            ContentUnavailableView("No material", systemImage: "cube.transparent", description: Text("Select a category and material."))
        }
    }

    private func propertyGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        GroupBox(title) {
            VStack(alignment: .leading, spacing: 8) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }

    private func propertyRow(_ label: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 200, alignment: .leading)
            Text(value)
                .font(.body.monospaced())
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}

private struct CategorySelection: Hashable {
    var category: MaterialCategory
    var family: String?
}

private enum CustomMaterialEditorState: Identifiable {
    case create(category: MaterialCategory, family: String)
    case edit(EngineeringMaterial)

    var id: String {
        switch self {
        case .create: return "create"
        case .edit(let material): return material.id.uuidString
        }
    }

    var draft: EngineeringMaterial {
        switch self {
        case .create(let category, let family):
            return EngineeringMaterial(
                name: L("Custom material"),
                category: category,
                family: family,
                densityKgM3: 2700,
                youngsModulusPa: 70e9,
                poissonsRatio: 0.33,
                yieldStrengthPa: 200e6,
                ultimateTensileStrengthPa: 250e6,
                compressiveYieldStrengthPa: 200e6,
                ultimateCompressiveStrengthPa: 250e6,
                elongationAtBreakPercent: 10
            )
        case .edit(let material):
            return material
        }
    }
}

private struct CustomMaterialEditorSheet: View {
    @State private var draft: EngineeringMaterial
    let onSave: (EngineeringMaterial) -> Void
    let onCancel: () -> Void

    init(
        state: CustomMaterialEditorState,
        onSave: @escaping (EngineeringMaterial) -> Void,
        onCancel: @escaping () -> Void
    ) {
        _draft = State(initialValue: state.draft)
        self.onSave = onSave
        self.onCancel = onCancel
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Custom material")
                .font(.title2.weight(.semibold))

            Form {
                TextField("Name", text: $draft.name)
                Picker("Category", selection: $draft.category) {
                    ForEach(MaterialCategory.allCases) { Text($0.title).tag($0) }
                }
                TextField("Family", text: $draft.family)
                TextField("E [GPa]", value: Binding(
                    get: { draft.youngsModulusPa / 1e9 },
                    set: { draft.youngsModulusPa = $0 * 1e9 }
                ), format: .number.precision(.fractionLength(2)))
                TextField("ν", value: $draft.poissonsRatio, format: .number.precision(.fractionLength(3)))
                TextField("ρ [kg/m³]", value: $draft.densityKgM3, format: .number.precision(.fractionLength(0)))
                TextField("Rp [MPa]", value: Binding(
                    get: { (draft.yieldStrengthPa ?? 0) / 1e6 },
                    set: { draft.yieldStrengthPa = $0 * 1e6 }
                ), format: .number.precision(.fractionLength(0)))
                TextField("Rm [MPa]", value: Binding(
                    get: { (draft.ultimateTensileStrengthPa ?? 0) / 1e6 },
                    set: { draft.ultimateTensileStrengthPa = $0 * 1e6 }
                ), format: .number.precision(.fractionLength(0)))
                TextField("Rc [MPa]", value: Binding(
                    get: { (draft.ultimateCompressiveStrengthPa ?? 0) / 1e6 },
                    set: {
                        draft.ultimateCompressiveStrengthPa = $0 * 1e6
                        draft.compressiveYieldStrengthPa = $0 * 1e6
                    }
                ), format: .number.precision(.fractionLength(0)))
                TextField("A [%]", value: Binding(
                    get: { draft.elongationAtBreakPercent ?? 0 },
                    set: { draft.elongationAtBreakPercent = $0 }
                ), format: .number.precision(.fractionLength(0)))
                TextField("k [W/(m·K)]", value: Binding(
                    get: { draft.thermalConductivityWPerMK ?? 0 },
                    set: { draft.thermalConductivityWPerMK = $0 > 0 ? $0 : nil }
                ), format: .number.precision(.fractionLength(0...3)))
                TextField("c [J/(kg·K)]", value: Binding(
                    get: { draft.specificHeatJPerKgK ?? 0 },
                    set: { draft.specificHeatJPerKgK = $0 > 0 ? $0 : nil }
                ), format: .number.precision(.fractionLength(0)))
                TextField("α [10⁻⁶/K]", value: Binding(
                    get: { (draft.thermalExpansionPerK ?? 0) * 1e6 },
                    set: { draft.thermalExpansionPerK = $0 > 0 ? $0 * 1e-6 : nil }
                ), format: .number.precision(.fractionLength(0...2)))
                TextField(L("Fatigue strength σ_W [MPa]"), value: Binding(
                    get: { (draft.fatigueStrengthPa ?? 0) / 1e6 },
                    set: { draft.fatigueStrengthPa = $0 > 0 ? $0 * 1e6 : nil }
                ), format: .number.precision(.fractionLength(0)))
                Toggle("Anisotropic", isOn: $draft.isAnisotropic)
                TextField("Notes", text: Binding(
                    get: { draft.notes ?? "" },
                    set: { draft.notes = $0.isEmpty ? nil : $0 }
                ))
            }
            .formStyle(.grouped)
            .frame(minWidth: 460, minHeight: 420)

            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Save", systemImage: "square.and.arrow.down") { onSave(draft) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
    }
}
