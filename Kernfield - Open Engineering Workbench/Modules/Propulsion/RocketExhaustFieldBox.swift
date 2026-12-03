//
//  RocketExhaustFieldBox.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Results-page exhaust field: the transient axisymmetric Euler start-up with
/// playback and video export, or — until it has been computed — the instant
/// parametric illustration.
struct RocketExhaustFieldBox: View {
    @Environment(WorkbenchModel.self) private var model

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                if let performance = model.rocketPerformance,
                   let result = model.rocketJetResult,
                   result.isCurrent(for: performance, engine: model.rocketSettings) {
                    RocketJetPlaybackView(result: result, initialMode: .velocity)
                    if let report = result.convergence {
                        RocketJetConvergenceView(report: report, exitRadius: result.exitRadius)
                    }
                    Text(result.notes)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    runRow(title: L("Recompute"))
                } else {
                    Text("Time-dependent start-up of the jet: compressible 2D axisymmetric Euler solution on this Mac, from still air through the ignition ramp until shock cells and Mach disks have formed. Takes from a few seconds to a few minutes depending on the grid (see Jet simulation).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if model.rocketJetResult != nil {
                        Label("The design changed since the last run; recompute the transient field.", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                    runRow(title: L("Simulate start-up transient"))
                    if let plume = model.rocketPlumeSketch {
                        Divider()
                        Text("Instant preview (parametric illustration, not a flow solution)")
                            .font(.subheadline.weight(.semibold))
                        Text(plume.notes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        RocketPlumeFieldView(plume: plume)
                        Button("Export illustrative field CSV…", systemImage: "square.and.arrow.up") { model.exportRocketPlumeCSV() }
                    }
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            FieldInfoLabel(
                title: L("Transient 2D exhaust field"),
                info: L("Inviscid, single-gas axisymmetric Euler solution driven by the 1D exit state and a start-up ramp. Shock cells, Mach disks and shear-layer roll-up are computed; turbulence, chemistry, afterburning, nozzle-internal separation and the real engine start sequence are not modelled.")
            )
        }
    }

    private func runRow(title: String) -> some View {
        HStack(spacing: 12) {
            if model.isRocketJetRunning {
                Button("Cancel") { model.cancelRocketJetSimulation() }
                ProgressView(value: model.rocketJetProgress)
                    .frame(maxWidth: 220)
            } else {
                Button(title) { model.runRocketJetSimulation() }
                    .disabled(RocketInputValidation.jet(model.rocketJetSettings).contains(where: \.isError))
                    .buttonStyle(.borderedProminent)
                Button("Grid & timing…", systemImage: "slider.horizontal.3") { model.rocketStep = .jet }
            }
            Text(model.rocketJetStatusText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }
}
