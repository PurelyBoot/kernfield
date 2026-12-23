//
//  SolverRunMonitorTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Live run monitor: forceCoeffs/log parsing and the cautious trend verdict
//  for valid, missing and contradictory data.
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class SolverRunMonitorTests: XCTestCase {

    // MARK: Fixtures (format of OpenFOAM 13 output)

    private func forceFile(_ rows: [(Double, Double, Double)], header: Bool = true) -> String {
        var text = """
        # Force coefficients
        # magUInf     : 1.000000e+01
        # Aref        : 2.000000e-03

        """
        if header { text += "# Time        \tCm            \tCd            \tCl            \tCl(f)         \tCl(r)\n" }
        for (time, cd, cl) in rows {
            text += "\(time)\t0.01\t\(cd)\t\(cl)\t0.0\t0.0\n"
        }
        return text
    }

    private func solverLog(steps: Int, secondsPerStep: (Int) -> Double = { _ in 0.4 }, courant: Double? = nil, suffix: String = "") -> String {
        // Banner line every OpenFOAM 13 log carries on macOS VMs — must not count as an error.
        var text = "sigFpe : Floating point exception trapping - not supported on this platform\nStarting time loop\n\n"
        var execution = 1.5
        for step in 1...steps {
            if let courant { text += "Courant Number mean: 0.01 max: \(courant)\n" }
            text += "Time = \(step)s\n\nsmoothSolver:  Solving for Ux, Initial residual = 0.001, Final residual = 1e-05, No Iterations 2\n"
            execution += secondsPerStep(step)
            text += "ExecutionTime = \(execution) s  ClockTime = \(Int(execution)) s\n\n"
        }
        return text + suffix
    }

    // MARK: Parsing

    func testForceFileHeaderNamesColumns() {
        let series = ForceCoefficientSeriesParser.parse(forceFile([(1, 0.3, 0.1), (2, 0.31, 0.11)]))
        XCTAssertEqual(series.components, ["Cm", "Cd", "Cl", "Cl(f)", "Cl(r)"])
        XCTAssertEqual(series.values(of: "Cd").map(\.value), [0.3, 0.31])
        XCTAssertEqual(series.values(of: "Cl").map(\.value), [0.1, 0.11])
        XCTAssertEqual(series.magUInf, 10)
        XCTAssertEqual(series.referenceArea, 0.002)
        XCTAssertEqual(series.plottedComponents, ["Cd", "Cl", "Cm"])
    }

    func testDifferentColumnOrderIsReadFromHeader() {
        let text = "# Time Cd Cs Cl CmRoll CmPitch CmYaw\n1 0.5 0.0 -0.2 0 0 0\n"
        let series = ForceCoefficientSeriesParser.parse(text)
        XCTAssertEqual(series.values(of: "Cd").first?.value, 0.5)
        XCTAssertEqual(series.values(of: "Cl").first?.value, -0.2)
        XCTAssertEqual(series.plottedComponents, ["Cd", "Cl", "Cs"])
    }

    func testHeaderlessFileUsesPositionalFallback() {
        let series = ForceCoefficientSeriesParser.parse(forceFile([(1, 0.3, 0.1)], header: false))
        XCTAssertEqual(series.values(of: "Cd").first?.value, 0.3)
    }

    func testMalformedForceLinesAreSkippedAndCounted() {
        let text = "# Time Cm Cd Cl\n1 0 0.3 0.1\n2 0 0.3\nabc def ghi\n3 0 0.31 0.1\n"
        let series = ForceCoefficientSeriesParser.parse(text)
        XCTAssertEqual(series.rows.count, 2)
        XCTAssertEqual(series.skippedLines, 2)
    }

    func testSegmentsOfContinuedRunAreJoined() {
        let first = ForceCoefficientSeriesParser.parse(forceFile([(1, 0.3, 0.1), (2, 0.3, 0.1), (3, 0.3, 0.1)]))
        let second = ForceCoefficientSeriesParser.parse(forceFile([(3, 0.29, 0.1), (4, 0.29, 0.1)]))
        let joined = ForceCoefficientSeriesParser.joined([first, second])
        XCTAssertEqual(joined.rows.map(\.time), [1, 2, 3, 4])
        XCTAssertEqual(joined.values(of: "Cd").map(\.value), [0.3, 0.3, 0.29, 0.29])
        XCTAssertEqual(joined.nonIncreasingTimes, 0)
    }

    func testLogGivesSecondsPerStepAndCourant() {
        let log = SolverLogParser.parse(solverLog(steps: 3, secondsPerStep: { Double($0) * 0.1 }, courant: 0.42, suffix: "End\n"))
        XCTAssertEqual(log.steps.map(\.time), [1, 2, 3])
        XCTAssertEqual(log.steps[1].seconds, 0.2, accuracy: 1e-9)
        XCTAssertEqual(log.steps[2].seconds, 0.3, accuracy: 1e-9)
        XCTAssertEqual(log.maxCourant, 0.42)
        XCTAssertEqual(log.lastTime, 3)
        XCTAssertTrue(log.finished)
        XCTAssertNil(log.fatalMessage)
        XCTAssertEqual(log.courantHistory.map(\.time), [1, 2, 3])
        XCTAssertEqual(log.courantHistory.map(\.maxCourant), [0.42, 0.42, 0.42])
        XCTAssertEqual(log.residuals.samples.count, 3)
        XCTAssertEqual(log.residuals.fields, ["Ux"])
        XCTAssertEqual(log.residuals.samples(of: "Ux").map(\.initialResidual), [0.001, 0.001, 0.001])
    }

    func testLogParsesMultipleResidualFieldsAndSkipsNonFinite() {
        let text = """
        Time = 1
        smoothSolver:  Solving for Ux, Initial residual = 0.01, Final residual = 1e-05, No Iterations 2
        smoothSolver:  Solving for Uy, Initial residual = 0.02, Final residual = 1e-05, No Iterations 2
        GAMG:  Solving for p, Initial residual = 0.2, Final residual = 1e-06, No Iterations 12
        ExecutionTime = 1 s  ClockTime = 1 s

        Time = 2
        smoothSolver:  Solving for Ux, Initial residual = 0.001, Final residual = 1e-05, No Iterations 2
        smoothSolver:  Solving for Uy, Initial residual = 0.002, Final residual = 1e-05, No Iterations 2
        GAMG:  Solving for p, Initial residual = nan, Final residual = nan, No Iterations 1000
        ExecutionTime = 2 s  ClockTime = 2 s
        """
        let log = SolverLogParser.parse(text)
        XCTAssertEqual(log.residuals.plottedFields, ["Ux", "Uy", "p"])
        XCTAssertEqual(log.residuals.samples(of: "Ux").map(\.initialResidual), [0.01, 0.001])
        XCTAssertEqual(log.residuals.samples(of: "p").map(\.initialResidual), [0.2])
        XCTAssertTrue(log.containsNonFinite)
    }

    func testEmptyLogYieldsEmptyResidualSeries() {
        let log = SolverLogParser.parse("Starting time loop\n")
        XCTAssertTrue(log.residuals.isEmpty)
        XCTAssertTrue(log.courantHistory.isEmpty)
        XCTAssertTrue(log.residuals.plottedFields.isEmpty)
    }

    func testLogDetectsFatalErrorAndNaN() {
        let text = solverLog(steps: 2) + "smoothSolver:  Solving for Ux, Initial residual = nan, Final residual = nan\n--> FOAM FATAL ERROR: Maximum number of iterations exceeded\n"
        let log = SolverLogParser.parse(text)
        XCTAssertTrue(log.containsNonFinite)
        XCTAssertNotNil(log.fatalMessage)
        let assessment = SolverRunAnalysis.evaluate(forces: ForceCoefficientSeries(), log: log, isTransient: false)
        XCTAssertEqual(assessment.trend, .instability)
    }

    // MARK: Missing / insufficient data

    func testNoDataIsReportedAsSuch() {
        let assessment = SolverRunAnalysis.evaluate(forces: ForceCoefficientSeries(), log: SolverLogSummary(), isTransient: false)
        XCTAssertEqual(assessment.trend, .noData)
        XCTAssertFalse(assessment.isWarning)
    }

    func testCaseWithoutForcesDoesNotClaimForcesWillAppear() {
        let log = SolverLogParser.parse(solverLog(steps: 30))
        let assessment = SolverRunAnalysis.evaluate(forces: ForceCoefficientSeries(), log: log, isTransient: true, expectsForces: false)
        XCTAssertEqual(assessment.trend, .noData)
        XCTAssertFalse(assessment.headline.contains("postProcessing"))
    }

    func testFewSamplesAreInsufficient() {
        let series = ForceCoefficientSeriesParser.parse(forceFile((1...5).map { (Double($0), 0.3, 0.1) }))
        let assessment = SolverRunAnalysis.evaluate(forces: series, log: SolverLogSummary(), isTransient: false)
        XCTAssertEqual(assessment.trend, .insufficientData)
    }

    func testEmptyLogAndForceFolderOnDisk() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RunMonitor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root.appendingPathComponent("postProcessing/forceCoeffs1/0"), withIntermediateDirectories: true)
        try "".write(to: root.appendingPathComponent("log.simpleFoam"), atomically: true, encoding: .utf8)
        let snapshot = SolverRunSnapshot.load(casePath: root.path, solvers: ["simpleFoam"])
        XCTAssertTrue(snapshot.logFound)
        XCTAssertFalse(snapshot.forceFileFound)
        XCTAssertTrue(snapshot.log.steps.isEmpty)
        XCTAssertEqual(SolverRunSnapshot.load(casePath: "", solvers: ["simpleFoam"]), SolverRunSnapshot())
    }

    func testSnapshotReadsCaseFolder() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("RunMonitor-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("postProcessing/forceCoeffs1/0")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try forceFile([(1, 0.3, 0.1), (2, 0.3, 0.1)]).write(to: folder.appendingPathComponent("forceCoeffs.dat"), atomically: true, encoding: .utf8)
        try solverLog(steps: 2).write(to: root.appendingPathComponent("log.simpleFoam"), atomically: true, encoding: .utf8)
        let snapshot = SolverRunSnapshot.load(casePath: root.path, solvers: ["simpleFoam"])
        XCTAssertEqual(snapshot.forces.rows.count, 2)
        XCTAssertEqual(snapshot.log.steps.count, 2)
    }

    // MARK: Trends

    func testDecayingSteadyHistoryApproachesConvergence() {
        let rows = (1...100).map { i -> (Double, Double, Double) in
            let t = Double(i)
            return (t, 0.3 + 0.2 * exp(-t / 30) * cos(t), 0.1 + 0.1 * exp(-t / 30) * sin(t))
        }
        let assessment = SolverRunAnalysis.evaluate(forces: ForceCoefficientSeriesParser.parse(forceFile(rows)), log: SolverLogSummary(), isTransient: false)
        XCTAssertEqual(assessment.trend, .approachingConvergence)
    }

    func testFlatSteadyHistoryIsSettled() {
        let rows = (1...60).map { (i: Int) -> (Double, Double, Double) in
            let ripple: Double = 1e-5 * Double(i % 2)
            return (Double(i), 0.3 + ripple, 0.1)
        }
        let assessment = SolverRunAnalysis.evaluate(forces: ForceCoefficientSeriesParser.parse(forceFile(rows)), log: SolverLogSummary(), isTransient: false)
        XCTAssertEqual(assessment.trend, .settled)
    }

    func testGrowingOscillationIsFlaggedAsInstability() {
        let rows = (1...100).map { i -> (Double, Double, Double) in
            let t = Double(i)
            return (t, 0.3 + 0.01 * exp(t / 20) * cos(t), 0.1)
        }
        let assessment = SolverRunAnalysis.evaluate(forces: ForceCoefficientSeriesParser.parse(forceFile(rows)), log: SolverLogSummary(), isTransient: false)
        XCTAssertEqual(assessment.trend, .instability)
        XCTAssertTrue(assessment.isCritical)
    }

    func testTransientSheddingWithStableMeanIsNotAWarning() {
        let rows = (1...200).map { i -> (Double, Double, Double) in
            let t = Double(i) * 0.01
            return (t, 1.3 + 0.02 * sin(2 * .pi * 8 * t), 0.4 * sin(2 * .pi * 4 * t))
        }
        let assessment = SolverRunAnalysis.evaluate(forces: ForceCoefficientSeriesParser.parse(forceFile(rows)), log: SolverLogSummary(), isTransient: true)
        XCTAssertEqual(assessment.trend, .stableOscillation)
    }

    func testRisingStepTimeAddsNote() {
        let log = SolverLogParser.parse(solverLog(steps: 30, secondsPerStep: { $0 > 25 ? 4.0 : 0.4 }))
        let notes = SolverRunAnalysis.timingNotes(log.steps)
        XCTAssertEqual(notes.count, 1)
    }

    func testCourantAboveLimitAddsNote() {
        let log = SolverLogParser.parse(solverLog(steps: 3, courant: 3.2))
        let assessment = SolverRunAnalysis.evaluate(forces: ForceCoefficientSeries(), log: log, isTransient: true, courantLimit: 1)
        XCTAssertFalse(assessment.notes.isEmpty)
    }

    // MARK: Contradictory data

    func testNegativeDragIsNeverReportedAsConverged() {
        let rows = (1...60).map { (Double($0), -0.4, 0.1) }
        let assessment = SolverRunAnalysis.evaluate(forces: ForceCoefficientSeriesParser.parse(forceFile(rows)), log: SolverLogSummary(), isTransient: false)
        XCTAssertEqual(assessment.trend, .notSettled)
        XCTAssertTrue(assessment.isWarning)
    }

    func testLargeRemainingChangeIsNotCalledConvergence() {
        // Start-up spike of a short steady run (shape of a real Benchy log): still decaying, but far from settled.
        let rows = (1...25).map { i -> (Double, Double, Double) in (Double(i), 0.3 + 25 * exp(-Double(i) / 4), 0.1) }
        let assessment = SolverRunAnalysis.evaluate(forces: ForceCoefficientSeriesParser.parse(forceFile(rows)), log: SolverLogSummary(), isTransient: false)
        XCTAssertEqual(assessment.trend, .notSettled)
    }

    func testForceFileAheadOfLogIsInconsistent() {
        let rows = (1...50).map { (Double($0), 0.3, 0.1) }
        let log = SolverLogParser.parse(solverLog(steps: 10))
        let assessment = SolverRunAnalysis.evaluate(forces: ForceCoefficientSeriesParser.parse(forceFile(rows)), log: log, isTransient: false)
        XCTAssertEqual(assessment.trend, .inconsistentData)
    }

    func testTimeGoingBackwardsIsInconsistent() {
        let rows: [(Double, Double, Double)] = (1...30).map { (Double($0), 0.3, 0.1) } + [(5, 0.3, 0.1)]
        let parsed = ForceCoefficientSeriesParser.parse(forceFile(rows))
        let joined = ForceCoefficientSeriesParser.joined([parsed])
        XCTAssertEqual(joined.nonIncreasingTimes, 1)
        let assessment = SolverRunAnalysis.evaluate(forces: joined, log: SolverLogSummary(), isTransient: false)
        XCTAssertEqual(assessment.trend, .inconsistentData)
    }

    func testNaNCoefficientsAreInstability() {
        let text = "# Time Cm Cd Cl\n1 0 0.3 0.1\n2 0 nan 0.1\n"
        let series = ForceCoefficientSeriesParser.parse(text)
        let assessment = SolverRunAnalysis.evaluate(forces: series, log: SolverLogSummary(), isTransient: false)
        XCTAssertEqual(assessment.trend, .instability)
    }

    func testHugeCoefficientsAreInstability() {
        let rows = (1...40).map { (Double($0), 250.0 * Double($0), 0.1) }
        let assessment = SolverRunAnalysis.evaluate(forces: ForceCoefficientSeriesParser.parse(forceFile(rows)), log: SolverLogSummary(), isTransient: false)
        XCTAssertEqual(assessment.trend, .instability)
    }
}
