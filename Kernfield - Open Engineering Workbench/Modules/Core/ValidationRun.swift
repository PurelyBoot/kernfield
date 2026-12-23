//
//  ValidationRun.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Progress of one reference case: which stage runs, how long each one took
/// and what was found on the way. The cases report here while they compute.
@MainActor @Observable
final class ValidationRun {
    enum Stage: String, CaseIterable, Sendable {
        case environment, setup, mesh, solve, evaluate

        var title: String {
            switch self {
            case .environment: return L("Prepare the compute environment")
            case .setup: return L("Create body, loads and boundary conditions")
            case .mesh: return L("Create the mesh")
            case .solve: return L("Compute")
            case .evaluate: return L("Read the result and compare")
            }
        }

        /// Rough share of the computing time, for the overall bar.
        var weight: Double {
            switch self {
            case .environment: return 0.03
            case .setup: return 0.05
            case .mesh: return 0.25
            case .solve: return 0.62
            case .evaluate: return 0.05
            }
        }
    }

    enum StepState: Equatable { case pending, running, done, failed }

    struct Step: Identifiable, Equatable {
        let id: Int
        let calculation: Int
        let stage: Stage
        var state: StepState = .pending
        var startedAt: Date?
        var endedAt: Date?
    }

    let caseID: String
    let runLabels: [String]
    let startedAt = Date()
    private(set) var endedAt: Date?
    private(set) var steps: [Step]
    private(set) var figures: [ValidationFigure] = []
    private(set) var message = ""
    private(set) var stageFraction = 0.0
    /// Case folder and solver of the calculation that runs now.
    private(set) var casePath: String?
    private(set) var solver = ""
    private var maxIterations: Double?
    private(set) var casePaths: [String] = []
    private(set) var residuals = SolverResidualSeries()
    var stopRequested = false
    private(set) var wasStopped = false
    private var calculation = -1

    init(caseID: String, runLabels: [String] = [""]) {
        self.caseID = caseID
        self.runLabels = runLabels
        steps = runLabels.indices.flatMap { index in Stage.allCases.map { (index, $0) } }
            .enumerated().map { Step(id: $0.offset, calculation: $0.element.0, stage: $0.element.1) }
    }

    var isRunning: Bool { endedAt == nil }
    var currentStep: Step? { steps.first { $0.state == .running } }

    var fraction: Double {
        guard isRunning else { return 1 }
        let done = steps.reduce(0.0) { sum, step in
            sum + step.stage.weight * (step.state == .done ? 1 : (step.state == .running ? stageFraction : 0))
        }
        return min(0.99, done / Double(max(1, runLabels.count)))
    }

    /// "Compute · Angle of attack 4°"
    var headline: String {
        guard let step = currentStep else { return "" }
        let label = runLabels[step.calculation]
        return label.isEmpty ? step.stage.title : step.stage.title + " · " + label
    }

    /// What happens right now, in words instead of the solver's log line.
    var explanation: String {
        switch currentStep?.stage {
        case .environment: return L("The first start of the compute environment takes a moment.")
        case .mesh:
            let program = message.components(separatedBy: " · ").first ?? ""
            return OpenFOAMProgramGuide.purpose(of: program).map { "\($0) (\(program))" } ?? L("The body is divided into small cells or elements.")
        case .solve:
            if solver == CalculiXSolverPipeline.solverBinary { return L("CalculiX solves the equations.") }
            guard let time = residuals.samples.last?.time, let maxIterations else { return L("The flow solver starts.") }
            return L("Iteration \(Int(time)) of at most \(Int(maxIterations)). It ends earlier once the forces settle.")
        default: return ""
        }
    }

    /// Closes the running stage and starts the next; throws once a stop was requested.
    func begin(_ stage: Stage, newCalculation: Bool = false, at date: Date = Date()) throws {
        if stopRequested { throw CancellationError() }
        closeRunningStep(as: .done, at: date)
        if newCalculation { calculation = min(calculation + 1, runLabels.count - 1) }
        guard let index = steps.firstIndex(where: { $0.calculation == max(0, calculation) && $0.stage == stage }) else { return }
        // Stages the case does in one go (e.g. set-up and mesh) count as done.
        for earlier in steps.indices where earlier < index && steps[earlier].state == .pending { steps[earlier].state = .done }
        steps[index].state = .running
        steps[index].startedAt = date
        message = ""
        stageFraction = 0
    }

    func report(_ message: String, fraction: Double, stage: Stage) {
        guard isRunning, currentStep?.stage == stage else { return }
        self.message = message
        stageFraction = max(stageFraction, min(1, max(0, fraction)))
    }

    func opened(casePath: String, solver: String, maxIterations: Double? = nil) {
        self.maxIterations = maxIterations
        self.casePath = casePath
        self.solver = solver
        casePaths.append(casePath)
        residuals = SolverResidualSeries()
    }

    func note(_ label: String, _ value: String) {
        let name = runLabels[max(0, min(calculation, runLabels.count - 1))]
        let full = name.isEmpty ? label : "\(label) · \(name)"
        figures.removeAll { $0.label == full }
        figures.append(ValidationFigure(label: full, value: value))
    }

    /// Re-reads the convergence curve while the solver runs.
    func refreshHistory() async {
        guard let casePath, solver != CalculiXSolverPipeline.solverBinary, currentStep?.stage == .solve else { return }
        let series = await Self.residuals(casePath: casePath, solver: solver)
        if self.casePath == casePath, !series.isEmpty { residuals = series }
    }

    /// Last curve, cell count and iterations, before the case folder is removed.
    func collectSolverHistory() async {
        guard let casePath else { return }
        residuals = await Self.residuals(casePath: casePath, solver: solver)
        let (cells, settled) = await Task.detached(priority: .utility) {
            let log = URL(fileURLWithPath: casePath).appendingPathComponent("log.checkMesh")
            return (OpenFOAMTutorialProgress.cellCount(in: OpenFOAMMeshPipeline.readLogTail(at: log, maxBytes: 262_144)),
                    OpenFOAMSolverPipeline.settledIteration(casePath: casePath))
        }.value
        if let cells { note(L("Cells"), cells.formatted()) }
        if let last = residuals.samples.last?.time {
            note(L("Iterations"), settled.map { L("\(Int(last)), settled at \($0)") } ?? "\(Int(last))")
        }
    }

    private nonisolated static func residuals(casePath: String, solver: String) async -> SolverResidualSeries {
        await Task.detached(priority: .utility) {
            let log = URL(fileURLWithPath: casePath).appendingPathComponent(OpenFOAMSolverPipeline.logFileName(for: solver))
            return SolverLogParser.parse(OpenFOAMMeshPipeline.readLogTail(at: log, maxBytes: 4_194_304)).residuals
        }.value
    }

    func finish(succeeded: Bool, stopped: Bool = false, at date: Date = Date()) {
        closeRunningStep(as: succeeded ? .done : .failed, at: date)
        wasStopped = stopped
        message = ""
        endedAt = date
    }

    private func closeRunningStep(as state: StepState, at date: Date) {
        for index in steps.indices where steps[index].state == .running {
            steps[index].state = state
            steps[index].endedAt = date
        }
    }
}

extension WorkbenchModel {
    /// Results of earlier launches; results of this session win.
    func loadValidationOutcomes(from url: URL = ValidationOutcomeStore.defaultURL) {
        validationOutcomes = ValidationOutcomeStore.load(from: url).merging(validationOutcomes) { _, current in current }
    }

    func showValidation(_ id: String? = nil) {
        if let id { selectedValidationCaseID = id }
        validationWindowRequests += 1
    }

    /// Runs reference cases one after another (see ValidationSuite).
    func runValidation(_ ids: [String], storeURL: URL = ValidationOutcomeStore.defaultURL) {
        guard !isValidationRunning, !isComputeBusy else { return }
        let cases = ValidationCatalog.all.filter { ids.contains($0.id) }
        guard !cases.isEmpty else { return }
        runValidation(cases: cases, storeURL: storeURL)
    }

    func runValidation(cases: [ValidationCase], storeURL: URL) {
        isValidationRunning = true
        isComputeBusy = true
        validationQueue = cases.map(\.id)
        validationTask = Task { @MainActor in
            var finished: [String] = []
            for (index, item) in cases.enumerated() {
                let run = ValidationRun(caseID: item.id, runLabels: item.runLabels)
                let previous = validationOutcomes[item.id]
                validationRun = run
                validationRuns[item.id] = run
                selectedValidationCaseID = item.id
                validationOutcomes[item.id] = ValidationOutcome(id: item.id, state: .running)
                let position = cases.count > 1 ? " (\(index + 1)/\(cases.count))" : ""
                statusMessage = L("Reference case: \(item.title)…") + position
                let watcher = watchValidation(run, title: item.title + position)
                var outcome: ValidationOutcome? = nil
                do {
                    let value = try await item.run(self)
                    run.finish(succeeded: true)
                    outcome = ValidationOutcome(id: item.id, state: item.passes(value) ? .passed : .failed,
                                                value: value, deviation: item.deviation(of: value))
                } catch {
                    run.finish(succeeded: false, stopped: run.stopRequested)
                    if !run.stopRequested { outcome = ValidationOutcome(id: item.id, state: .error(error.localizedDescription)) }
                }
                watcher.cancel()
                validationQueue.removeAll { $0 == item.id }
                guard var outcome else {
                    // Stopped: the earlier result stays valid.
                    validationOutcomes[item.id] = previous
                    break
                }
                outcome.finishedAt = Date()
                outcome.seconds = run.endedAt.map { $0.timeIntervalSince(run.startedAt) }
                outcome.appVersion = OutdatedResultCheck.currentVersion
                outcome.figures = run.figures
                outcome.casePaths = ValidationCatalog.keepsCaseFolders ? run.casePaths : nil
                validationOutcomes[item.id] = outcome
                finished.append(item.id)
                ValidationOutcomeStore.save(validationOutcomes, to: storeURL)
                if run.stopRequested { break }
            }
            let stopped = validationRun?.stopRequested == true
            validationRun = nil
            validationQueue = []
            isValidationRunning = false
            isComputeBusy = false
            computeDetail = ""
            computeProgress = 0
            let passed = finished.filter { validationOutcomes[$0]?.state == .passed }.count
            statusMessage = stopped
                ? L("Reference cases stopped: \(passed) of \(finished.count) finished cases within tolerance.")
                : L("Reference cases: \(passed) of \(finished.count) within tolerance.")
        }
    }

    /// Mirrors the case into the status bar and refreshes its curve.
    private func watchValidation(_ run: ValidationRun, title: String) -> Task<Void, Never> {
        Task { @MainActor in
            var tick = 0
            while !Task.isCancelled, run.isRunning {
                computeProgress = run.fraction
                computeDetail = [title, run.headline].filter { !$0.isEmpty }.joined(separator: " · ")
                if tick % 3 == 0 { await run.refreshHistory() }
                tick += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// Stops the running case and drops the waiting ones. Meshing cannot be
    /// interrupted; it ends its current step first.
    /// `limitSeconds` bounds the wait when the app quits.
    func cancelValidation(limitSeconds: Double? = nil) async {
        guard isValidationRunning, let run = validationRun else { return }
        let start = Date()
        run.stopRequested = true
        validationQueue = [run.caseID]
        while isValidationRunning, run.isRunning {
            if let limitSeconds, Date().timeIntervalSince(start) > limitSeconds { return }
            if run.currentStep?.stage == .solve, let path = run.casePath {
                if run.solver == CalculiXSolverPipeline.solverBinary {
                    try? await CalculiXSolverAdapter(compute: computeBackend, computeSettings: computeSettings).cancelSolver(casePath: path)
                } else {
                    try? await OpenFOAMSolverAdapter(compute: computeBackend, computeSettings: computeSettings).cancelSolver(casePath: path, solver: run.solver)
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
        await validationTask?.value
    }
}
