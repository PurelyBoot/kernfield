//
//  CFDRichardsonPanel.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Expert mode, mesh study: Richardson extrapolation of Cd and Cl to zero
/// cell size, with observed order, GCI and the asymptotic-range check.
struct CFDRichardsonPanel: View {
    let study: CFDStudy
    @State private var ratioSource: CFDRefinementRatioSource = .cellSize

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Richardson extrapolation").font(.headline)
                Spacer()
                Picker("Refinement ratio from", selection: $ratioSource) {
                    ForEach(CFDRefinementRatioSource.allCases) { Text($0.title).tag($0) }
                }
                .frame(maxWidth: 300)
                .help(L("Cell size uses the nominal background sizes. Cell count uses h = (V/N)^(1/3) of each mesh, which includes snappyHexMesh's surface refinement and prism layers (Celik et al. 2008)."))
            }
            Text("Estimates the value for infinitely fine cells (h → 0) from the three meshes: f∞ = (r^p·f₁ − f₂) / (r^p − 1), with the observed order p. The band is the grid convergence index (GCI, safety factor 1.25) of the fine mesh. Removes discretisation error only, not turbulence-model or domain error.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let evaluation = CFDMeshStudyEvaluation(study: study, ratioSource: ratioSource) {
                Text(String(format: L("r₂₁ = %.3f · r₃₂ = %.3f"), evaluation.ratio21, evaluation.ratio32))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                table(evaluation)
                ForEach(notes(evaluation), id: \.self) { note in
                    Label(note, systemImage: "info.circle").font(.caption).foregroundStyle(.orange)
                }
                Label(CFDMeshStudyEvaluation.summary(evaluation.cd, name: "Cd"), systemImage: "scope")
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .accessibilityIdentifier("cfd.richardson.cd")
                if let cl = evaluation.cl, !cl.isNearZero {
                    Label(CFDMeshStudyEvaluation.summary(cl, name: "Cl"), systemImage: "scope")
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                }
            } else {
                Text(ratioSource == .cellCount
                     ? L("Needs three finished meshes with known cell counts.")
                     : L("Needs three finished meshes of different cell size."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 4)
    }

    private func table(_ evaluation: CFDMeshStudyEvaluation) -> some View {
        let rows: [(String, CFDRichardsonExtrapolation)] = [("Cd", evaluation.cd)] + (evaluation.cl.map { [("Cl", $0)] } ?? [])
        func number(_ value: Double?, _ format: String = "%.4f") -> String {
            value.map { String(format: format, $0) } ?? "—"
        }
        return Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 4) {
            GridRow {
                Text("").gridColumnAlignment(.leading)
                Text("Coarse"); Text("Medium"); Text("Fine")
                Text("Convergence"); Text("p obs."); Text("h → 0"); Text("GCI fine"); Text("Asympt.")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            ForEach(rows, id: \.0) { name, estimate in
                GridRow {
                    Text(name).gridColumnAlignment(.leading)
                    Text(number(estimate.coarse)); Text(number(estimate.medium)); Text(number(estimate.fine))
                    Text(estimate.convergence.title)
                        .foregroundStyle(estimate.convergence == .monotone || estimate.convergence == .converged ? Color.primary : Color.orange)
                    Text(number(estimate.observedOrder, "%.2f"))
                    Text(number(estimate.extrapolated)).fontWeight(.semibold)
                    Text(estimate.gciFine.map { String(format: "%.2f %%", $0 * 100) } ?? "—")
                    Text(number(estimate.asymptoticRatio, "%.2f"))
                        .foregroundStyle(estimate.asymptoticRatio == nil || estimate.isInAsymptoticRange ? Color.primary : Color.orange)
                }
                .font(.caption.monospaced())
            }
        }
    }

    private func notes(_ evaluation: CFDMeshStudyEvaluation) -> [String] {
        var notes: [String] = []
        let cd = evaluation.cd
        switch cd.convergence {
        case .oscillatory:
            notes.append(L("Cd oscillates between the meshes; Richardson extrapolation does not apply. Report the fine value with the spread of the three meshes as uncertainty."))
        case .divergent:
            notes.append(L("Cd changes more from medium to fine than from coarse to medium. The meshes are not in the asymptotic range yet; refine further."))
        case .monotone, .converged:
            break
        }
        if cd.orderIsLimited, let observed = cd.observedOrder {
            notes.append(L("Observed order \(String(format: "%.2f", observed)) is above the formal order 2 of the schemes; p = 2 is used, which gives the more conservative estimate."))
        }
        if cd.asymptoticRatio != nil, !cd.isInAsymptoticRange {
            notes.append(L("The asymptotic-range check (should be ≈ 1) is off: treat the extrapolated value as a trend, not as the mesh-independent result."))
        }
        if let cl = evaluation.cl, cl.isNearZero {
            notes.append(L("Cl is close to zero, so relative errors and the GCI are not meaningful for it."))
        }
        return notes
    }
}
