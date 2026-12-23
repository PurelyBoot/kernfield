import Foundation

struct ResultCheck: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case pass, review, failed, unknown }
    var title: String
    var state: State
    var detail: String

    init(_ title: String, _ state: State, _ detail: String) {
        self.title = title
        self.state = state
        self.detail = detail
    }
}

struct SimulationRun: Codable, Identifiable, Equatable, Sendable {
    var id = UUID()
    var started = Date()
    var finished: Date?
    var module: String
    var analysisID: UUID?
    var name: String
    var geometryHash: String?
    var configuration: ProjectModuleConfiguration?
    var solver: String
    var version: String?
    var environment: [String: String] = [:]
    var status: AnalysisStatus = .running
    var metrics: [String: Double] = [:]
    var checks: [ResultCheck] = []

    static func versionHeader(_ log: String) -> String? {
        let lines = log.prefix(16384).split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        return lines.first { $0.hasPrefix("Build  :") || $0.hasPrefix("CalculiX Version") }
            ?? lines.first { $0.contains("Version:") || $0.hasPrefix("Build :") }
    }

    mutating func assessFlow(_ settings: CFDAnalysisSettings, mesh: String, log: String,
                             forces: ForceCoefficientsResult?, internalFlow: CFDInternalFlowResult?,
                             walls: [CFDWallResolution]) {
        metrics = [:]
        let failed = mesh.contains("Failed ") || mesh.contains("FOAM FATAL")
        let passed = !failed && mesh.contains("Mesh OK")
        checks = [ResultCheck(L("Mesh quality"), failed ? .failed : passed ? .pass : .unknown,
                              passed ? "checkMesh · Mesh OK" : L("Inspect log.checkMesh and distorted cells."))]
        let summary = SolverLogParser.parse(log)
        let residuals = summary.residuals
        let tails = residuals.fields.map { residuals.samples(of: $0).suffix(5) }
        let worst = tails.flatMap { $0.map(\.initialResidual) }.max()
        let residualTitle = L("Residuals")
        if summary.containsNonFinite || summary.fatalMessage != nil {
            checks.append(.init(residualTitle, .failed, L("Inspect the solver log, time step and boundary conditions.")))
        } else if let worst, worst.isFinite, !settings.solver.isTransient,
                  tails.allSatisfy({ $0.count == 5 }), residuals.fields.contains(where: { $0.hasPrefix("U") }),
                  residuals.fields.contains(where: { $0 == "p" || $0 == "p_rgh" }) {
            metrics["max residual"] = worst
            checks.append(.init(residualTitle, worst <= 1e-4 ? .pass : .review,
                String(format: L("Last five initial residuals per field, max %.2g (guide ≤ 1e−4)."), worst)))
        } else {
            checks.append(.init(residualTitle, .unknown, L("Requires steady pressure and velocity histories. Check transient time-step sensitivity separately.")))
        }
        if let forces {
            metrics["Cd"] = forces.cd
            metrics["Cl"] = forces.cl
            metrics["A [m²]"] = forces.referenceArea
            checks.append(.init(L("Force history"), forces.assessment.isReliable ? .pass : .review, forces.assessment.message))
        } else {
            checks.append(.init(L("Force history"), .unknown, L("No current force coefficients.")))
        }
        if let flow = internalFlow, flow.massImbalance.isFinite {
            let percent = abs(flow.massImbalance) * 100
            metrics["Δṁ [%]"] = percent
            metrics["Δp [Pa]"] = flow.totalPressureLoss
            checks.append(.init(L("Mass balance"), percent <= 0.5 ? .pass : .review,
                                String(format: L("Inlet/outlet difference %.3g %% (guide ≤ 0.5 %%)."), percent)))
        } else {
            checks.append(.init(L("Mass balance"), .unknown, L("Requires patch fluxes at all openings.")))
        }
        if let model = CFDTurbulenceModel(rawValue: settings.turbulenceModel), model != .laminar, !walls.isEmpty {
            for wall in walls {
                let ok = wall.isSuitable(for: model) && wall.regime != .buffer && wall.maximum <= 300 &&
                    (model == .kOmegaSST || wall.minimum >= 30) && wall.minimum >= 0
                checks.append(.init("y⁺ · " + wall.patch, ok ? .pass : .review,
                    String(format: "%.2g … %.2g · ", wall.minimum, wall.maximum) + wall.advice(for: model)))
            }
        } else {
            checks.append(.init(L("Wall resolution"), .unknown, L("No applicable y⁺ data.")))
        }
        checks.append(.init(L("Mesh independence"), .unknown, L("Compare three meshes using the same physical inputs.")))
        metrics["Re"] = settings.reynoldsNumber
        checks.append(.init(L("Model validity"), .unknown, settings.turbulenceModel + " · " +
            L("Check characteristic length, transition and boundary conditions against the experiment.")))
        metrics = metrics.filter { $0.value.isFinite }
    }

    func differences(from other: Self) -> [String: Double] {
        guard module == other.module, status == .completed, other.status == .completed else { return [:] }
        var delta: [String: Double] = [:]
        for (key, value) in metrics { delta[key] = other.metrics[key].map { value - $0 } }
        return delta
    }
}

extension EngineeringProject {
    mutating func markInterruptedRuns() {
        for index in runs.indices where runs[index].status == .running {
            runs[index].status = .failed
            runs[index].checks = [.init(L("Interrupted"), .review, L("Check the remote process and existing results before restarting."))]
        }
        for index in analyses.indices where analyses[index].status == .running { analyses[index].status = .failed }
    }
}
