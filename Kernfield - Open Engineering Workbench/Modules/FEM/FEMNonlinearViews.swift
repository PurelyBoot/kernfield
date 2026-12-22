//
//  FEMNonlinearViews.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Buckling mode count, large deformation, plasticity and material directions.
struct FEMNonlinearSettingsEditor: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let kind = model.femSettings.analysisKind
        let material = model.selectedFEMMaterial
        VStack(alignment: .leading, spacing: 8) {
            if kind == .buckling {
                HStack {
                    Text("Buckling modes")
                    TextField("n", value: $model.femSettings.nonlinear.bucklingModeCount, format: .number).labelsHidden().frame(width: 60)
                }
                Text("The result is the factor by which all loads must grow until the part buckles. Real parts buckle earlier because of imperfections; plan for a factor of 3 or more.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if kind == .staticLinear {
                Toggle(isOn: $model.femSettings.nonlinear.largeDeformation) {
                    FieldInfoLabel(title: L("Large deformation"), info: L("Equilibrium on the deformed shape. Needed for thin, soft or strongly bent parts. The load is applied in steps, so the solve takes several times longer."))
                }
                Toggle(isOn: $model.femSettings.nonlinear.plasticity) {
                    FieldInfoLabel(title: L("Plasticity (yielding)"), info: L("Isotropic hardening from the material's stress-strain curve or tangent modulus. Without either, the material hardly hardens after yield. Includes large deformation."))
                }
            }
            Toggle(isOn: $model.femSettings.nonlinear.directionalStiffness) {
                FieldInfoLabel(title: L("Direction-dependent stiffness (printed parts, laminates)"), info: L("Uses the E-moduli for directions 1, 2 and 3 of the material. For a print, direction 3 is the build direction; for a laminate, direction 1 is the fibre and 3 the thickness."))
            }
            .disabled(material?.youngsModulusDirectionalPa?.hasAny != true && !model.femSettings.nonlinear.directionalStiffness)
            if model.femSettings.nonlinear.directionalStiffness {
                HStack {
                    Picker("Direction 1 (fibre)", selection: $model.femSettings.nonlinear.primaryAxis) {
                        ForEach(FEMAxis.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Picker("Direction 3 (build direction)", selection: $model.femSettings.nonlinear.normalAxis) {
                        ForEach(FEMAxis.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
                .frame(maxWidth: 460)
            }
            if let problem = model.femSettings.nonlinear.problem(material: material, kind: kind) {
                Label(problem, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        }
    }
}

/// Plastic strain, reached load and strength per material direction.
struct FEMNonlinearResultPanel: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        let settings = model.femSettings.nonlinear
        let directions = model.femNodalResults.flatMap { results in
            model.selectedFEMMaterial.map { FEMDirectionalUtilisation.evaluate(results: results, material: $0, settings: settings) }
        } ?? []
        let strain = model.femNodalResults?.maxPlasticStrain
        let fraction = settings.isNonlinear ? model.femNodalResults?.loadFraction : nil
        if strain != nil || fraction != nil || !directions.isEmpty {
            GroupBox("Nonlinear and directional result") {
                VStack(alignment: .leading, spacing: 8) {
                    if let fraction, fraction < 0.999 {
                        Label(String(format: L("The solve converged only up to %.0f %% of the load. The part collapses or buckles near this load, or the mesh is too coarse."), fraction * 100), systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                    if let strain {
                        LabeledContent("Largest plastic strain") { Text(String(format: "%.3f %%", strain * 100)).monospacedDigit() }
                        if let elongation = model.selectedFEMMaterial?.elongationAtBreakPercent, elongation > 0 {
                            Text(String(format: L("That is %.0f %% of the elongation at break."), strain * 100 / elongation * 100))
                                .font(.caption).foregroundStyle(strain * 100 > elongation ? .red : .secondary)
                        }
                    }
                    if !directions.isEmpty {
                        Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                            GridRow { Text("Direction"); Text("Tension"); Text("Compression"); Text("Used strength") }
                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            ForEach(directions) { item in
                                GridRow {
                                    Text(verbatim: "\(item.direction) (\(item.axis.rawValue))")
                                    Text(String(format: "%.1f MPa", item.tensionPa / 1e6))
                                    Text(String(format: "%.1f MPa", item.compressionPa / 1e6))
                                    Text(item.utilisation.map { String(format: "%.0f %%", $0 * 100) } ?? "—")
                                        .foregroundStyle((item.utilisation ?? 0) > 1 ? .red : .primary)
                                }
                                .monospacedDigit()
                            }
                        }
                        Text("Normal stresses without the highest 0.5 % of nodes. Shear between layers is not judged.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
        }
    }
}
