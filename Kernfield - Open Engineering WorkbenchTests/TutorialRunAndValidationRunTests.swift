//
//  TutorialRunAndValidationRunTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import SwiftUI
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class TutorialRunAndValidationRunTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("Tutorial_x-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("system"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("0"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    private func write(_ name: String, _ text: String) throws {
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private let solverLog = """
    Time = 0.01s
    smoothSolver:  Solving for Ux, Initial residual = 0.5, Final residual = 1e-05, No Iterations 1
    ExecutionTime = 1 s  ClockTime = 1 s
    Time = 0.02s
    smoothSolver:  Solving for Ux, Initial residual = 0.1, Final residual = 1e-05, No Iterations 1
    ExecutionTime = 2 s  ClockTime = 2 s

    """

    /// Case with an Allmesh of its own, as incompressibleFluid/propeller.
    private func prepareCase() throws {
        try write("Allrun", "#!/bin/sh\n# runApplication ignored\n    ./Allmesh\nrunApplication -a decomposePar -fields\nrunParallel -np 4 foamRun\nrunApplication reconstructPar\n")
        try write("Allmesh", "runApplication blockMesh -dict x\nrunApplication -s fluid $solver\nrunApplication decomposePar\n")
        try write("system/controlDict", "endTime         0.1;\ndeltaT 1e-5;\n")
    }

    private func start(_ name: String, parallel: Int? = nil) -> String {
        parallel.map { "Running \(name) in parallel on /home/u/my cases/\(folder.lastPathComponent) using \($0) processes\n" }
            ?? "Running \(name) on /home/u/my cases/\(folder.lastPathComponent)\n"
    }

    func testPlannedProgramsFollowAllmesh() throws {
        try prepareCase()
        XCTAssertEqual(OpenFOAMTutorialProgress.plannedPrograms(caseURL: folder), ["blockMesh", "decomposePar", "foamRun", "reconstructPar"])
        let progress = OpenFOAMTutorialProgress.read(caseURL: folder, isRunning: false)
        XCTAssertEqual(progress.outcome, .notRun)
        XCTAssertEqual(progress.steps.map(\.state), [.pending, .pending, .pending, .pending])
        XCTAssertEqual(OpenFOAMTutorialProgress.plannedPrograms(inScript: "runApplication $(getApplication)"), ["foamRun"])
    }

    func testRunningTutorialShowsTimeAndWaitingSteps() throws {
        try prepareCase()
        try write("log.blockMesh", "  nCells: 12225\n\nEnd\n\n")
        try write("log.decomposePar", "End\n")
        try write("log.foamRun", solverLog)
        try write(OpenFOAMTutorialProgress.allrunLogName, start("blockMesh") + start("decomposePar") + start("foamRun", parallel: 4))
        let progress = OpenFOAMTutorialProgress.read(caseURL: folder, isRunning: true)
        XCTAssertEqual(progress.outcome, .running)
        XCTAssertEqual(progress.steps.map(\.name), ["blockMesh", "decomposePar", "foamRun", "reconstructPar"])
        XCTAssertEqual(progress.steps.map(\.state), [.done, .done, .running, .pending])
        XCTAssertEqual(progress.steps[2].processes, 4)
        XCTAssertEqual(try XCTUnwrap(progress.solverFraction), 0.2, accuracy: 1e-9)
        XCTAssertGreaterThan(progress.fraction, 0.1)
        XCTAssertLessThan(progress.fraction, 0.5)
        XCTAssertEqual(progress.figures.first?.value, 12225.formatted())
        XCTAssertFalse(progress.countsIterations)
        // The same files without a running Kernfield: broken off, never "finished".
        let old = OpenFOAMTutorialProgress.read(caseURL: folder, isRunning: false)
        XCTAssertEqual(old.outcome, .interrupted)
        XCTAssertEqual(old.failedStep?.name, "foamRun")
    }

    /// Allrun can end with code 0 although a program in the middle failed.
    func testErrorInTheMiddleIsAFailure() throws {
        try prepareCase()
        try write("log.blockMesh", "--> FOAM FATAL ERROR:\nCannot find file\n\nFOAM exiting\n")
        try write("log.foamRun", solverLog + "End\n")
        try write(OpenFOAMTutorialProgress.allrunLogName, start("blockMesh") + start("foamRun"))
        OpenFOAMTutorialProgress.Record(startedAt: Date(), endedAt: Date(), outcome: .finished).save(caseURL: folder)
        let progress = OpenFOAMTutorialProgress.read(caseURL: folder, isRunning: false)
        XCTAssertEqual(progress.outcome, .failed)
        XCTAssertEqual(progress.failedStep?.name, "blockMesh")
        XCTAssertTrue(try XCTUnwrap(progress.errorText).contains("Cannot find file"))
    }

    func testFinishedTutorialHasFieldFiguresWithUnits() throws {
        try prepareCase()
        try write("log.foamRun", solverLog + "End\n")
        try write("0/p", "dimensions      [0 2 -2 0 0 0 0];\n")
        try write("0/U", "dimensions [0 1 -1 0 0 0 0];\n")
        try write(OpenFOAMTutorialProgress.fieldLogName, "    maxMag(all) of U = 10.1753 at location (0 0 0) in cell 1\n    min(all) of p = -8.99998 at location (0 0 0) in cell 2\n    max(all) of p = 17.9027 at location (1 1 1) in cell 3\n")
        try write(OpenFOAMTutorialProgress.allrunLogName, start("foamRun"))
        OpenFOAMTutorialProgress.Record(startedAt: Date(), endedAt: Date(), outcome: .finished).save(caseURL: folder)
        let progress = OpenFOAMTutorialProgress.read(caseURL: folder, isRunning: false)
        XCTAssertEqual(progress.outcome, .finished)
        XCTAssertEqual(progress.fraction, 1)
        XCTAssertFalse(progress.steps.contains { $0.state == .pending })
        let values = progress.figures.map(\.value)
        XCTAssertTrue(values.contains { $0.contains("10.18") && $0.hasSuffix("m/s") }, "\(values)")
        XCTAssertTrue(values.contains { $0.contains("-9") && $0.contains("17.9") && $0.hasSuffix("m²/s²") }, "\(values)")
    }

    func testSkippedProgramIsMarkedAsReused() {
        let starts = OpenFOAMTutorialProgress.startedPrograms(inAllrunLog: "foamRun already run on /home/u/case: remove log file 'log.foamRun' to re-run\n")
        XCTAssertEqual(starts, [.init(name: "foamRun", path: "/home/u/case", reused: true)])
    }

    /// Stop signals only the session of this script.
    func testStopCommandNeedsANumericSession() {
        let command = OpenFOAMTutorialCases.stopCommand(remote: "/home/u/a b")
        XCTAssertTrue(command.contains("*[!0-9]*) exit 0"))
        XCTAssertTrue(command.contains("pkill -TERM -s \"$pid\""))
        XCTAssertFalse(command.contains("pkill -f"))
    }

    // MARK: Reference cases

    func testRunReportsStagesOfEveryCalculation() throws {
        let run = ValidationRun(caseID: "x", runLabels: ["0°", "4°"])
        XCTAssertEqual(run.steps.count, 10)
        let start = Date()
        try run.begin(.environment, newCalculation: true, at: start)
        try run.begin(.solve, at: start.addingTimeInterval(2))
        run.report("half", fraction: 0.5, stage: .solve)
        run.report("late", fraction: 0.9, stage: .mesh)
        XCTAssertEqual(run.message, "half")
        run.note("Cl", "0.2")
        try run.begin(.environment, newCalculation: true, at: start.addingTimeInterval(9))
        run.note("Cl", "0.4")
        XCTAssertEqual(run.figures.map(\.label), ["Cl · 0°", "Cl · 4°"])
        XCTAssertEqual(run.steps[3].endedAt?.timeIntervalSince(run.steps[3].startedAt!), 7)
        XCTAssertEqual(run.currentStep?.calculation, 1)
        XCTAssertGreaterThan(run.fraction, 0.4)
        run.stopRequested = true
        XCTAssertThrowsError(try run.begin(.mesh))
    }

    private func item(_ id: String, value: @escaping @MainActor (WorkbenchModel) async throws -> Double) -> ValidationCase {
        ValidationCase(id: id, moduleID: "m", title: id, reference: "r", expected: 1, tolerance: 0.1, unit: "—", needsCompute: false, run: value)
    }

    func testOutcomesAreStoredWithFiguresAndDuration() async throws {
        let store = folder.appendingPathComponent("results/reference.json")
        let model = WorkbenchModel()
        model.runValidation(cases: [
            item("good") { model in model.validationRun?.note("Cells", "10"); return 1.05 },
            item("bad") { _ in 2 },
            item("broken") { _ in throw ComputeBackendError.notReady("no solver") },
        ], storeURL: store)
        XCTAssertTrue(model.isComputeBusy, "other calculations must wait")
        await model.validationTask?.value
        XCTAssertFalse(model.isComputeBusy)
        let loaded = ValidationOutcomeStore.load(from: store)
        XCTAssertEqual(loaded["good"]?.state, .passed)
        XCTAssertEqual(loaded["good"]?.figures, [ValidationFigure(label: "Cells", value: "10")])
        XCTAssertNotNil(loaded["good"]?.seconds)
        XCTAssertEqual(loaded["bad"]?.state, .failed)
        XCTAssertEqual(loaded["broken"]?.state, .error("no solver"))
        XCTAssertEqual(model.validationRuns["broken"]?.isRunning, false)
    }

    func testStopKeepsTheEarlierResultAndDropsWaitingCases() async {
        let model = WorkbenchModel()
        let earlier = ValidationOutcome(id: "slow", state: .passed, value: 1, deviation: 0)
        model.validationOutcomes = ["slow": earlier]
        var ranSecond = false
        model.runValidation(cases: [
            item("slow") { model in
                while model.validationRun?.stopRequested == false { try await Task.sleep(for: .milliseconds(20)) }
                try model.validationRun?.begin(.evaluate)
                return 5
            },
            item("second") { _ in ranSecond = true; return 1 },
        ], storeURL: folder.appendingPathComponent("s.json"))
        try? await Task.sleep(for: .milliseconds(100))
        await model.cancelValidation()
        XCTAssertFalse(model.isValidationRunning)
        XCTAssertEqual(model.validationOutcomes["slow"], earlier)
        XCTAssertEqual(model.validationRuns["slow"]?.wasStopped, true)
        XCTAssertFalse(ranSecond)
    }

    func testEveryReferenceCaseIsExplained() {
        for item in ValidationCatalog.all {
            XCTAssertNotNil(ValidationGuide.entry(for: item.id), item.id)
        }
    }

    func testToleranceScaleContainsBandAndValue() {
        let near = ToleranceScale.domain(expected: 1.05, tolerance: 0.15, value: 1.11)
        XCTAssertEqual(near.upperBound - near.lowerBound, 4 * 1.05 * 0.15, accuracy: 1e-9)
        let far = ToleranceScale.domain(expected: 1, tolerance: 0.05, value: 3)
        XCTAssertTrue(far.contains(3))
    }

    // MARK: Load rings

    func testRingsShowTheVMOnlyWhileItRuns() {
        let host = HostRuntimeMetrics.sample(previous: nil)
        XCTAssertEqual(ResourceRings.rings(host: host, vm: nil, showsVM: false).map(\.tint), [.blue, .purple])
        let rings = ResourceRings.rings(host: host, vm: nil, showsVM: true)
        XCTAssertEqual(rings.map(\.tint), [.blue, .orange, .purple])
        XCTAssertNil(rings[0].percent)
    }
}
