//
//  RocketInputValidation.swift
//  Kernfield - Open Engineering Workbench
//

import SwiftUI

/// One problem with the rocket inputs. Errors block the calculation; warnings
/// only explain a limit of the model.
struct RocketInputIssue: Equatable, Sendable, Identifiable {
    var message: String
    var isError: Bool
    var id: String { message }
}

/// Checks the inputs before the ideal model clamps them silently.
enum RocketInputValidation {
    static let maximumChamberTemperature = 5_000.0
    static let maximumExpansionRatio = 400.0

    static func engine(_ s: RocketEngineSettings) -> [RocketInputIssue] {
        var issues: [RocketInputIssue] = []
        func error(_ text: String) { issues.append(.init(message: text, isError: true)) }
        func warning(_ text: String) { issues.append(.init(message: text, isError: false)) }
        let numbers = [s.chamberPressureBar, s.throatDiameterMillimetres, s.expansionRatio, s.mixtureRatio,
                       s.targetThrustNewtons, s.ambientPressurePa, s.chamberTemperatureKelvin,
                       s.bellLengthFraction, s.bellStartAngleDegrees, s.bellExitAngleDegrees,
                       s.nozzleLengthOverrideMillimetres]
        if numbers.contains(where: { !$0.isFinite }) {
            error(L("An input is not a finite number."))
            return issues
        }
        if s.solveTarget != .pcFromThrust, s.chamberPressureBar <= 0 {
            error(L("Chamber pressure Pc must be greater than 0 bar."))
        } else if s.solveTarget != .pcFromThrust, s.chamberPressureBar > 500 {
            warning(L("Pc above 500 bar is beyond any flown engine; the frozen γ/c* table was not made for it."))
        }
        if s.throatDiameterMillimetres <= 0 {
            error(L("Throat diameter Dt must be greater than 0 mm."))
        }
        if s.solveTarget != .expansionFromAltitude {
            if s.expansionRatio <= 1 {
                error(L("Expansion ratio ε = Ae/At must be greater than 1 for a supersonic nozzle."))
            } else if s.expansionRatio > maximumExpansionRatio {
                error(String(format: L("Expansion ratio ε must not exceed %.0f (model limit)."), maximumExpansionRatio))
            }
        }
        if s.ambientPressurePa < 0 {
            error(L("Ambient pressure p∞ must not be negative."))
        }
        if s.solveTarget == .expansionFromAltitude, s.chamberPressureBar > 0 {
            let g = s.propellant.gamma
            let critical = s.chamberPressurePa * pow(2 / (g + 1), g / (g - 1))
            if s.ambientPressurePa >= critical {
                error(String(format: L("For “ε from ambient pressure”, p∞ must be below the critical pressure %.0f Pa (Pc·(2/(γ+1))^(γ/(γ−1))); otherwise the nozzle is not supersonic."), critical))
            } else if s.ambientPressurePa == 0 {
                warning(String(format: L("p∞ = 0 (vacuum) asks for an infinite expansion ratio; ε is capped at %.0f."), maximumExpansionRatio))
            }
        }
        if s.solveTarget == .pcFromThrust, s.targetThrustNewtons <= 0 {
            error(L("Target thrust must be greater than 0 N when solving for Pc."))
        }
        if s.chamberTemperatureKelvin < 300 || s.chamberTemperatureKelvin > maximumChamberTemperature {
            error(String(format: L("Chamber temperature T₀ must lie between 300 K and %.0f K."), maximumChamberTemperature))
        }
        if s.mixtureRatio <= 0 {
            error(L("Mixture ratio O/F must be greater than 0."))
        }
        if s.nozzleLengthOverrideMillimetres < 0 {
            error(L("A fixed nozzle length must be 0 (off) or positive."))
        }
        if !issues.contains(where: \.isError), let issue = overexpansion(s) {
            issues.append(issue)
        }
        return issues
    }

    /// Summerfield limit: below this share of p∞ real bell nozzles separate inside.
    static let summerfieldPressureRatio = 0.4

    /// Warning when the nozzle is so overexpanded at p∞ that the flow separates
    /// inside (pe < 0.4 p∞), with the expansion ratios that would avoid it.
    static func overexpansion(_ s: RocketEngineSettings) -> RocketInputIssue? {
        guard s.ambientPressurePa > 0 else { return nil }
        let p = RocketIdealPerformance.evaluate(settings: s)
        let pa = s.ambientPressurePa
        guard p.exitPressurePa.isFinite, p.exitPressurePa < summerfieldPressureRatio * pa else { return nil }
        let g = s.propellant.gamma
        let limit = RocketIdealPerformance.expansionRatio(gamma: g, pressureRatio: summerfieldPressureRatio * pa / p.chamberPressurePa)
        let matched = RocketIdealPerformance.expansionRatio(gamma: g, pressureRatio: pa / p.chamberPressurePa)
        return .init(message: String(
            format: L("Strongly overexpanded: pe = %.2f bar is only %.0f %% of p∞ (Summerfield limit 40 %%). A real nozzle separates inside, and the jet simulation shows backflow into the bell. At this Pc, ε ≤ %.1f stays above the limit; ε ≈ %.1f expands exactly to p∞."),
            p.exitPressurePa / 1e5, 100 * p.exitPressurePa / pa, limit, matched
        ), isError: false)
    }

    static func curves(_ c: RocketFlightCurvesSettings) -> [RocketInputIssue] {
        var issues: [RocketInputIssue] = []
        func error(_ text: String) { issues.append(.init(message: text, isError: true)) }
        let p = c.profile
        if !(p.burnSeconds > 0) {
            error(L("Burn time must be greater than 0 s."))
        } else if p.startupSeconds < 0 || p.shutdownSeconds < 0 || p.startupSeconds + p.shutdownSeconds > p.burnSeconds {
            error(L("Start-up and shutdown must be ≥ 0 s and together not longer than the burn."))
        }
        if p.kind != .constant, !(5...100).contains(p.throttlePercent) {
            error(L("Throttle level must lie between 5 % and 100 %."))
        }
        if p.kind == .throttleBucket,
           !(p.bucketStartSeconds >= 0 && p.bucketEndSeconds > p.bucketStartSeconds && p.bucketEndSeconds <= p.burnSeconds) {
            error(L("The throttle bucket must start at ≥ 0 s, end after it starts and end within the burn."))
        }
        if !(0...200).contains(c.designAltitudeKilometres) {
            error(L("Design altitude must lie between 0 and 200 km."))
        }
        if !(10...200).contains(c.maximumAltitudeKilometres) {
            error(L("The altitude range must end between 10 and 200 km."))
        }
        let tokens = c.expansionRatiosText.split(whereSeparator: { $0 == ";" || $0 == " " || $0 == "\n" })
        let rejected = tokens.filter { token in
            guard let value = Double(token.replacingOccurrences(of: ",", with: ".")) else { return true }
            return !(value > 1.05 && value <= maximumExpansionRatio)
        }
        if !tokens.isEmpty, rejected.count == tokens.count {
            error(L("No valid expansion ratio in the list (each must lie between 1.05 and 400)."))
        } else if !rejected.isEmpty {
            issues.append(.init(message: String(format: L("Ignored entries: %@ (each ε must lie between 1.05 and 400)."),
                                                rejected.joined(separator: ", ")), isError: false))
        }
        return issues
    }

    static func jet(_ j: RocketJetSimulationSettings) -> [RocketInputIssue] {
        var issues: [RocketInputIssue] = []
        func error(_ text: String) { issues.append(.init(message: text, isError: true)) }
        if !j.automaticDomain, !(j.domainLengthExitDiameters > 0 && j.domainRadiusExitDiameters > 0) {
            error(L("Domain length and radius must be greater than 0."))
        }
        if !j.automaticTiming {
            if j.rampStartMilliseconds < 0 || j.rampMilliseconds < 0 || j.igniterMilliseconds < 0 {
                error(L("Igniter, ramp start and ramp duration must not be negative."))
            } else if j.durationMilliseconds <= j.rampStartMilliseconds + j.rampMilliseconds {
                error(L("The simulated duration must be longer than the start-up ramp."))
            }
        }
        if j.runUntilConverged {
            if !(j.convergenceTolerancePercent > 0) { error(L("The convergence tolerance must be greater than 0 %.")) }
            if !(j.averagingFlowThroughs > 0) { error(L("The averaging window must be greater than 0 flow-through times.")) }
            if !(j.maximumFlowThroughs >= 2 * j.averagingFlowThroughs) {
                error(L("The maximum must cover at least two averaging windows, otherwise steadiness can never be judged."))
            }
        }
        if !(150...400).contains(j.ambientTemperatureKelvin) {
            error(L("Ambient temperature must lie between 150 K and 400 K."))
        }
        return issues
    }
}

/// Red errors and orange warnings, one per line.
struct RocketInputIssuesView: View {
    let issues: [RocketInputIssue]

    var body: some View {
        if !issues.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(issues) { issue in
                    Label(issue.message, systemImage: issue.isError ? "xmark.octagon" : "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(issue.isError ? Color.red : Color.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}
