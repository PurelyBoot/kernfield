//
//  LaminateModuleView.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

struct LaminateModule: WorkbenchModule {
    static let moduleID = "structures.laminate"
    let id = LaminateModule.moduleID
    var title: String { L("Laminate") }
    var subtitle: String { L("Fibre composites: layup stiffness, ply stresses, first ply failure") }
    let capabilities: Set<ModuleCapability> = [.fem]
    func makeRootView() -> AnyView { AnyView(LaminateModuleView()) }
}

struct LaminateModuleView: View {
    @Environment(WorkbenchModel.self) private var model
    @State private var message = ""

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text(L("Laminate")).font(.largeTitle.weight(.semibold))
                    ModuleMaturityBadge(maturity: LaminateModule().maturity)
                }
                Text(L("Classical laminate theory for thin, flat plates. Transverse shear, free edges and delamination are not included."))
                    .foregroundStyle(.secondary)
                layup($model.laminateSettings)
                materials($model.laminateSettings)
                loads($model.laminateSettings)
                results(model.laminateSettings)
            }
            .padding(24)
            .frame(maxWidth: 1_000, alignment: .leading)
        }
        .onDisappear { if model.projectBundleURL != nil { try? model.saveProject() } }
    }

    private func layup(_ settings: Binding<LaminateSettings>) -> some View {
        GroupBox(L("Layup, from the bottom to the top")) {
            VStack(alignment: .leading, spacing: 6) {
                TextField(L("Name"), text: settings.name).frame(maxWidth: 300)
                ForEach(settings.plies) { $ply in
                    HStack {
                        Picker(L("Material"), selection: $ply.materialID) {
                            ForEach(settings.wrappedValue.materials) { Text($0.name).tag($0.id) }
                        }
                        .labelsHidden().frame(width: 230)
                        TextField(L("Angle"), value: $ply.angleDegrees, format: .number).labelsHidden().frame(width: 60)
                        Text(verbatim: "°")
                        TextField(L("Thickness"), value: $ply.thickness, format: .number.precision(.fractionLength(0...3))).labelsHidden().frame(width: 60)
                        Text(verbatim: "mm")
                        Button(L("Remove"), systemImage: "trash") { settings.wrappedValue.plies.removeAll { $0.id == ply.id } }
                            .labelStyle(.iconOnly)
                    }
                }
                HStack {
                    Button(L("Add ply"), systemImage: "plus") {
                        let last = settings.wrappedValue.plies.last
                        settings.wrappedValue.plies.append(LaminatePly(materialID: last?.materialID ?? "ud-carbon", angleDegrees: 0, thickness: last?.thickness ?? 0.2))
                    }
                    Toggle(L("Mirror to a symmetric layup"), isOn: settings.symmetric)
                    let plies = model.availableMaterials.compactMap(PlyMaterial.init)
                    if !plies.isEmpty {
                        Menu(L("Ply material from Materials")) {
                            ForEach(plies) { ply in
                                Button(ply.name) {
                                    if let i = settings.wrappedValue.materials.firstIndex(where: { $0.id == ply.id }) { settings.wrappedValue.materials[i] = ply }
                                    else { settings.wrappedValue.materials.append(ply) }
                                }
                            }
                        }
                        .fixedSize()
                        .help(L("Adds the material to the list above, or updates it. It needs stiffness and strength in directions 1 and 2 and a shear strength."))
                    }
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func materials(_ settings: Binding<LaminateSettings>) -> some View {
        GroupBox {
            DisclosureGroup(L("Ply materials (typical values: replace them with those of your data sheet)")) {
                ScrollView(.horizontal) {
                    Grid(alignment: .leading, horizontalSpacing: 6, verticalSpacing: 5) {
                        GridRow {
                            Text(L("MPa"))
                            ForEach(["E1", "E2", "G12", "ν12", "Xt", "Xc", "Yt", "Yc", "S", "kg/m³"], id: \.self) { Text(verbatim: $0) }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        ForEach(settings.materials) { $material in
                            GridRow {
                                Text(material.name)
                                ForEach(Array([$material.e1, $material.e2, $material.g12, $material.nu12, $material.xt, $material.xc,
                                               $material.yt, $material.yc, $material.s, $material.densityKgM3].enumerated()), id: \.offset) { item in
                                    TextField(material.name, value: item.element, format: .number.grouping(.never)).labelsHidden().frame(width: 66)
                                }
                            }
                        }
                    }
                    .padding(6)
                }
            }
        }
    }

    private func loads(_ settings: Binding<LaminateSettings>) -> some View {
        GroupBox(L("Section loads per width")) {
            HStack {
                ForEach(0..<3, id: \.self) { i in
                    Text(verbatim: ["Nx", "Ny", "Nxy"][i])
                    TextField(["Nx", "Ny", "Nxy"][i], value: settings.forces[i], format: .number).labelsHidden().frame(width: 70)
                }
                Text(verbatim: "N/mm").foregroundStyle(.secondary)
                ForEach(0..<3, id: \.self) { i in
                    Text(verbatim: ["Mx", "My", "Mxy"][i])
                    TextField(["Mx", "My", "Mxy"][i], value: settings.moments[i], format: .number).labelsHidden().frame(width: 70)
                }
                Text(verbatim: "N·mm/mm").foregroundStyle(.secondary)
            }
            .padding(6)
        }
    }

    @ViewBuilder private func results(_ settings: LaminateSettings) -> some View {
        GroupBox(L("Result")) {
            VStack(alignment: .leading, spacing: 8) {
                switch Result(catching: { try LaminateSolver.solve(settings) }) {
                case .failure(let error):
                    Label(error.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                case .success(let r):
                    Text(String(format: L("Thickness %.2f mm · %.2f kg/m²"), r.thickness, r.arealMass))
                    Text(String(format: L("In-plane: Ex %.1f GPa · Ey %.1f GPa · Gxy %.1f GPa · νxy %.2f"), r.ex / 1_000, r.ey / 1_000, r.gxy / 1_000, r.nuxy))
                    Text(String(format: L("Bending: Ex %.1f GPa · Ey %.1f GPa"), r.flexuralEx / 1_000, r.flexuralEy / 1_000))
                    if !r.isSymmetric {
                        Label(L("The layup is not symmetric: it warps when it cools down and when it is pulled."), systemImage: "info.circle").foregroundStyle(.orange)
                    }
                    if let first = r.firstPlyFailure, first.tsaiWuReserve.isFinite {
                        Text(String(format: L("First ply failure at %.2f times the load (ply %d, %.0f°)"), first.tsaiWuReserve, first.id + 1, first.angleDegrees))
                            .font(.headline).foregroundStyle(first.tsaiWuReserve < 1 ? .red : .primary)
                    }
                    Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 3) {
                        GridRow {
                            Text(L("Ply")).gridColumnAlignment(.leading)
                            ForEach(["σ1 [MPa]", "σ2 [MPa]", "τ12 [MPa]", "Tsai-Wu", L("Maximum stress")], id: \.self) { Text(verbatim: $0) }
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        ForEach(r.plies.reversed()) { ply in
                            GridRow {
                                Text(verbatim: String(format: "%d · %@ · %.0f°", ply.id + 1, ply.materialName, ply.angleDegrees))
                                ForEach(0..<3, id: \.self) { Text(verbatim: String(format: "%.1f", ply.stress[$0])) }
                                Text(verbatim: Self.reserve(ply.tsaiWuReserve))
                                Text(verbatim: Self.reserve(ply.maxStressReserve))
                            }
                        }
                    }
                    .monospacedDigit()
                    Button(L("Use as FEM material")) { handOver(settings) }
                    Text(L("The FEM receives one smeared, direction-dependent solid material: x of the layup is direction 1, the thickness direction 3. In-plane stiffness is kept, the bending stiffness of the ply order and the strength are not."))
                        .font(.caption).foregroundStyle(.secondary)
                    if !message.isEmpty { Text(message).font(.callout) }
                }
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
        }
    }

    private static func reserve(_ value: Double) -> String { value.isFinite ? String(format: "%.2f", value) : "–" }

    private func handOver(_ settings: LaminateSettings) {
        do {
            // The same name replaces the earlier hand-over instead of piling up copies.
            let known = model.project.customMaterials.first { $0.name == settings.name && $0.family == L("Laminate") }
            let material = try LaminateSolver.femMaterial(settings, id: known?.id ?? UUID())
            model.upsertCustomMaterial(material)
            model.femSettings.materialID = material.id
            model.femSettings.nonlinear.directionalStiffness = true
            model.femSettings.nonlinear.plasticity = false
            message = L("Set in the FEM. Check there which axes of the part are direction 1 and direction 3.")
        } catch {
            message = error.localizedDescription
        }
    }
}
