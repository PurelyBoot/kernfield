//
//  CFDStepRecommendation.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// Suggested solver step counts. Transient counts follow the physics: one
/// "flow-through" is the time the air needs to pass the model length once, and
/// lift/drag only settle after several of them.
struct CFDStepRecommendation: Identifiable, Equatable {
    let id: String
    let title: String
    let steps: Int
    let detail: String

    static func recommendations(for settings: CFDAnalysisSettings) -> [CFDStepRecommendation] {
        let simulation = settings.asSimulationSettings()
        guard simulation.solver.isTransient else {
            // simpleFoam stops on its own once the residuals fall below 1e-4.
            return [
                CFDStepRecommendation(id: "quick", title: L("Quick test"), steps: 200,
                                      detail: L("Checks that the setup runs; forces not yet reliable.")),
                CFDStepRecommendation(id: "standard", title: L("Standard"), steps: 600,
                                      detail: L("Usually enough for settled lift and drag.")),
                CFDStepRecommendation(id: "accurate", title: L("Accurate"), steps: 1500,
                                      detail: L("For fine meshes or separated flow; stops early once converged."))
            ]
        }

        let stepsPerFlowThrough = flowThroughSteps(
            length: settings.characteristicLengthMetres,
            velocity: settings.inletVelocity,
            timeStep: simulation.timeStepSeconds
        )
        func steps(_ flowThroughs: Double) -> Int {
            max(100, Int((flowThroughs * stepsPerFlowThrough / 50).rounded()) * 50)
        }
        return [
            CFDStepRecommendation(id: "quick", title: L("Quick test"), steps: steps(2),
                                  detail: L("≈ 2 flow-throughs: shows whether the flow develops; averages not yet usable.")),
            CFDStepRecommendation(id: "standard", title: L("Standard"), steps: steps(6),
                                  detail: L("≈ 6 flow-throughs: start-up has passed, averaged lift and drag are usable.")),
            CFDStepRecommendation(id: "accurate", title: L("Accurate"), steps: steps(15),
                                  detail: L("≈ 15 flow-throughs: stable averages and clear vortex shedding."))
        ]
    }

    /// Time steps the air needs to travel one model length.
    static func flowThroughSteps(length: Double, velocity: Double, timeStep: Double) -> Double {
        guard length > 0, velocity > 0, timeStep > 0 else { return 0 }
        return length / velocity / timeStep
    }

    /// Wall-clock seconds per solver step, measured from a previous run of this case.
    static func measuredSecondsPerStep(casePath: String) -> Double? {
        guard !casePath.isEmpty else { return nil }
        let caseURL = URL(fileURLWithPath: casePath)
        for solver in ["pimpleFoam", "simpleFoam", "icoFoam"] {
            let logURL = caseURL.appendingPathComponent("log.\(solver)")
            guard let text = try? String(contentsOf: logURL, encoding: .utf8) else { continue }
            var steps = 0
            var lastClock: Double?
            for line in text.split(whereSeparator: \.isNewline) {
                if line.hasPrefix("Time = ") { steps += 1 }
                if let range = line.range(of: "ClockTime = ") {
                    lastClock = Double(line[range.upperBound...].split(separator: " ").first ?? "")
                }
            }
            if steps >= 5, let lastClock, lastClock > 0 {
                return lastClock / Double(steps)
            }
        }
        return nil
    }
}

/// Clickable presets shown next to the step count field.
struct CFDStepRecommendationView: View {
    @Binding var steps: Double
    let settings: CFDAnalysisSettings
    let casePath: String

    var body: some View {
        let recommendations = CFDStepRecommendation.recommendations(for: settings)
        let secondsPerStep = CFDStepRecommendation.measuredSecondsPerStep(casePath: casePath)

        VStack(alignment: .leading, spacing: 4) {
            Text(settings.solver.isTransient ? "Recommended time steps" : "Recommended iterations")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            ForEach(recommendations) { recommendation in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Button("\(recommendation.title) · \(recommendation.steps)") {
                        steps = Double(recommendation.steps)
                    }
                    .buttonStyle(.link)
                    .fontWeight(Int(steps) == recommendation.steps ? .semibold : .regular)
                    if let secondsPerStep {
                        Text("≈ \(ComputeProgressETA.formatDuration(secondsPerStep * Double(recommendation.steps)))")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                    Text(recommendation.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if settings.solver.isTransient {
                let simulation = settings.asSimulationSettings()
                Text(String(
                    format: L("One flow-through = air passing the model length once (%.3g m at %.3g m/s) ≈ %d time steps of %.2g s."),
                    settings.characteristicLengthMetres,
                    settings.inletVelocity,
                    Int(CFDStepRecommendation.flowThroughSteps(
                        length: settings.characteristicLengthMetres,
                        velocity: settings.inletVelocity,
                        timeStep: simulation.timeStepSeconds
                    ).rounded()),
                    simulation.timeStepSeconds
                ))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            if secondsPerStep != nil {
                Text("Durations measured from the last run of this case.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
