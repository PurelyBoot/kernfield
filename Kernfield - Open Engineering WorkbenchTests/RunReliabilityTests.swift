import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class RunReliabilityTests: XCTestCase {
    private func sample() -> SimulationRun {
        SimulationRun(module: "cfd.openfoam", name: "Wing", solver: "simpleFoam")
    }

    func testMissingOutputsCannotPass() {
        var run = sample()
        run.assessFlow(.standard, mesh: "", log: "", forces: nil, internalFlow: nil, walls: [])
        XCTAssertEqual(run.checks.count, 7)
        XCTAssertTrue(run.checks.allSatisfy { $0.state == .unknown })
        XCTAssertNil(SimulationRun.versionHeader("Time = 13"))
        XCTAssertEqual(SimulationRun.versionHeader("Build  : 13-abc\nExec   : foamRun"), "Build  : 13-abc")
        XCTAssertEqual(SimulationRun.versionHeader("CalculiX Version 2.22, Copyright"), "CalculiX Version 2.22, Copyright")
    }

    func testFlowThresholdsAndPressureBalance() throws {
        let log = (1...6).map { step in
            """
            Time = \(step)
            smoothSolver: Solving for Ux, Initial residual = 0.00002, Final residual = 0, No Iterations 1
            GAMG: Solving for p, Initial residual = 0.00009, Final residual = 0, No Iterations 1

            """
        }.joined()
        var run = sample()
        var settings = CFDAnalysisSettings.standard
        settings.solver = .simpleFoam
        settings.turbulenceModel = "kEpsilon"
        let flow = CFDInternalFlowResult(openings: [], staticPressureLoss: 10, totalPressureLoss: 15,
                                         lossCoefficient: 1, volumeFlow: 1, massImbalance: -0.0003)
        run.assessFlow(settings, mesh: "Mesh OK.", log: log, forces: nil, internalFlow: flow,
                       walls: [.init(patch: "wall", minimum: 7, maximum: 100, average: 51)])
        XCTAssertEqual(run.checks.map(\.state), [.pass, .pass, .unknown, .pass, .review, .unknown, .unknown])
        XCTAssertEqual(try XCTUnwrap(run.metrics["Δṁ [%]"]), 0.03, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(run.metrics["max residual"]), 9e-5, accuracy: 1e-12)
        run.assessFlow(settings, mesh: "Failed 1 mesh checks", log: log + "\nFOAM FATAL ERROR: diverged",
                       forces: nil, internalFlow: nil, walls: [])
        XCTAssertEqual(run.checks[0].state, .failed)
        XCTAssertEqual(run.checks[1].state, .failed)
    }

    func testRunComparisonAndInterruption() throws {
        var a = sample()
        a.metrics = ["Cd": 0.32]
        a.status = .completed
        var b = a
        b.metrics = ["Cd": 0.30, "Cl": 1.2]
        XCTAssertEqual(try XCTUnwrap(b.differences(from: a)["Cd"]), -0.02, accuracy: 1e-12)
        XCTAssertNil(b.differences(from: a)["Cl"])
        b.module = "fem.calculix"
        XCTAssertTrue(b.differences(from: a).isEmpty)
        var project = EngineeringProject.blank(named: "Study")
        project.runs = [a, sample()]
        project.markInterruptedRuns()
        XCTAssertEqual(project.runs.map(\.status), [.completed, .failed])
        XCTAssertNil(project.runs.last?.finished)
    }

    func testBackupRecoveryAndFutureSchemaProtection() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore()
        let (original, folder) = try store.createNew(named: "Study", at: root)
        let manifest = folder.appendingPathComponent("project.json")
        let data = try Data(contentsOf: manifest)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json["schemaVersion"] = 4
        json.removeValue(forKey: "runs")
        let legacy = try JSONSerialization.data(withJSONObject: json)
        try legacy.write(to: manifest)
        XCTAssertTrue(store.needsMigration(in: folder))
        var copy = try store.load(from: folder)
        copy.runs.append(sample())
        try store.checkpoint(copy, in: folder)
        XCTAssertNil(store.recovery(in: folder, for: UUID()))
        XCTAssertEqual(store.recovery(in: folder, for: original.id)?.runs.first?.id, copy.runs.first?.id)
        XCTAssertEqual(try Data(contentsOf: manifest), legacy)
        try store.save(copy, to: folder)
        XCTAssertFalse(store.needsMigration(in: folder))
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent("previous.json")), legacy)
        store.discardRecovery(in: folder)
        XCTAssertNil(store.recovery(in: folder, for: original.id))
        json["schemaVersion"] = 999
        let future = try JSONSerialization.data(withJSONObject: json)
        try future.write(to: manifest)
        XCTAssertThrowsError(try store.save(copy, to: folder))
        XCTAssertEqual(try Data(contentsOf: manifest), future)
    }

    func testPlanningScalesWithOutputAndMesh() {
        let small = RunEstimate(count: 10000, fem: false, writes: 1)
        let many = RunEstimate(count: 10000, fem: false, writes: 30)
        XCTAssertGreaterThan(many.diskGiB, small.diskGiB)
        XCTAssertEqual(many.ramGiB, small.ramGiB)
        XCTAssertGreaterThan(RunEstimate(count: 30000, fem: true, writes: 1).ramGiB, small.ramGiB)
        XCTAssertNotEqual(RunDiagnosis.guidance("out of memory"), RunDiagnosis.guidance("no space left"))
    }
}

@MainActor
final class RunRecoveryIntegrationTests: XCTestCase {
    func testRecoveryIsOfferedBeforeReplacingSavedInputs() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = TemporaryDefaults.makeSuiteName("recovery")
        defer { TemporaryDefaults.remove(suiteName: suite) }
        let settings = ComputeSettings(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        settings.archivePath = root.appendingPathComponent("cases").path
        let model = WorkbenchModel(computeSettings: settings, workingRootOverride: root.appendingPathComponent("work"))
        try model.createProject(named: "Study", in: root)
        let url = try XCTUnwrap(model.projectBundleURL)
        model.cfdSettings.inletVelocity = 11
        try model.saveProject()
        model.cfdSettings.inletVelocity = 23
        model.checkpointProject()
        try model.openProject(at: url)
        XCTAssertTrue(model.recoveryAvailable)
        XCTAssertEqual(model.cfdSettings.inletVelocity, 11)
        model.resolveRecovery(restore: true)
        XCTAssertEqual(model.cfdSettings.inletVelocity, 23)
        XCTAssertFalse(model.recoveryAvailable)
        model.runThermalNetwork()
        try model.openProject(at: url)
        XCTAssertEqual(model.project.runs.last?.module, "thermal.lumped")
        XCTAssertNotNil(model.project.runs.last?.configuration)
        XCTAssertEqual(model.cfdSettings.inletVelocity, 23)
    }
}
