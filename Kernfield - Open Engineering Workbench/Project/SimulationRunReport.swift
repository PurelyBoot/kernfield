//
//  SimulationRunReport.swift
//  Kernfield - Open Engineering Workbench
//
//  Overall rating of a finished run and the next steps that follow from its
//  checks. The rating summarises recorded evidence; it does not validate the
//  physical model.
//

import Foundation

enum ResultVerdict: Equatable, Sendable {
    case supported, incomplete, limited, unusable

    var title: String {
        switch self {
        case .supported: return L("Well supported")
        case .incomplete: return L("Plausible, checks incomplete")
        case .limited: return L("Usable with reservations")
        case .unusable: return L("Not usable")
        }
    }
}

struct RunRecommendation: Equatable, Identifiable, Sendable {
    /// Follow-up calculations Kernfield can set up; none of them starts a solver.
    enum Action: Equatable, Sendable { case meshStudy, runUntilConverged, finerFEMMesh }

    var id: String { text }
    var text: String
    var action: Action?
}

extension SimulationRun {
    var verdict: ResultVerdict? {
        guard status == .completed || status == .failed else { return nil }
        if status == .failed || checks.contains(where: { $0.state == .failed }) { return .unusable }
        if checks.contains(where: { $0.state == .review }) { return .limited }
        if checks.isEmpty || checks.contains(where: { $0.state == .unknown }) { return .incomplete }
        return .supported
    }

    var recommendations: [RunRecommendation] {
        guard status == .completed else { return [] }
        let fem = module == "fem.calculix"
        var items: [RunRecommendation] = []
        for check in checks where check.state != .pass {
            guard let kind = check.kind else { continue }
            let item: RunRecommendation?
            switch kind {
            case .mesh:
                item = .init(text: L("Improve the mesh before interpreting results: refine distorted areas and mesh again."))
            case .residuals where check.state == .unknown:
                item = module == "cfd.openfoam" ? .init(text: L("Repeat a transient run with half the time step and compare the averages.")) : nil
            case .residuals:
                item = .init(text: L("Keep iterating until residuals and forces settle."), action: .runUntilConverged)
            case .forces:
                item = check.state == .review
                    ? .init(text: L("Keep iterating until residuals and forces settle."), action: .runUntilConverged) : nil
            case .massBalance:
                item = check.state == .unknown ? nil
                    : .init(text: L("Check openings and iterate further until inflow and outflow match."), action: .runUntilConverged)
            case .wall:
                item = check.state == .unknown ? nil
                    : .init(text: L("Adjust the first layer height so that y⁺ fits the turbulence model."))
            case .meshIndependence:
                item = fem ? .init(text: L("Repeat with a finer mesh and compare stress and displacement."), action: .finerFEMMesh)
                    : module == "cfd.openfoam" ? .init(text: L("Quantify the mesh influence with three mesh sizes."), action: .meshStudy) : nil
            case .validity:
                item = check.state == .review ? .init(text: L("Compare with a second turbulence model or a measurement.")) : nil
            }
            if let item, !items.contains(where: { $0.text == item.text || ($0.action != nil && $0.action == item.action) }) {
                items.append(item)
            }
        }
        return items
    }

    /// Checks the flow regime against the chosen model. Guide values: internal
    /// flow is laminar below Re 2300 and turbulent above 4000 (hydraulic
    /// diameter); external boundary layers change over at roughly
    /// Re 10⁴ … 3·10⁶, bluff bodies at the lower end. Incompressible solvers are limited to Ma 0.3.
    static func modelValidity(_ settings: CFDAnalysisSettings) -> ResultCheck {
        let title = L("Model validity")
        let re = settings.reynoldsNumber
        guard re.isFinite, re > 0 else {
            return .init(title, .unknown, L("Reynolds number not available."), kind: .validity)
        }
        let label = String(format: "Re %.2g · ", re) + settings.turbulenceModel + " · "
        if settings.fluid == .air {
            let mach = abs(settings.inletVelocity) / (1.4 * 287.05 * (settings.temperatureCelsius + 273.15)).squareRoot()
            if mach > 0.3 {
                return .init(title, .review, String(format: "Ma %.2f · ", mach) +
                    L("Above Ma 0.3 the incompressible model misses density changes."), kind: .validity)
            }
        }
        let laminar = CFDTurbulenceModel(rawValue: settings.turbulenceModel) == .laminar
        let range: ClosedRange<Double> = settings.caseKind == .externalFlow ? 1e4...3e6 : 2300...4000
        if range.contains(re) {
            return .init(title, .review, label + L("Transition range: the model does not predict where the flow becomes turbulent."), kind: .validity)
        }
        if laminar == (re > range.upperBound) {
            return .init(title, .review, label + (laminar
                ? L("Laminar model in the turbulent range.")
                : L("Turbulence model in the laminar range.")), kind: .validity)
        }
        return .init(title, .pass, label + L("Flow regime and model match. Not a comparison with measurements."), kind: .validity)
    }
}
