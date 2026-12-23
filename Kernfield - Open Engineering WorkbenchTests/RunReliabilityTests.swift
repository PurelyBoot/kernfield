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
        // The flow regime follows from the inputs; everything else needs output files.
        XCTAssertTrue(run.checks.filter { $0.kind != .validity }.allSatisfy { $0.state == .unknown })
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
        XCTAssertEqual(run.checks.map(\.state), [.pass, .pass, .unknown, .pass, .review, .unknown, .review])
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
    }

    func testDiagnosisNamesTheCause() {
        let cases: [(String, RunDiagnosis.Cause)] = [
            ("write failed: No space left on device", .diskFull),
            ("std::bad_alloc", .outOfMemory),
            ("bash: ccx: command not found", .missingTool),
            ("*ERROR in e_c3d: nonpositive jacobian determinant in element 12", .badElements),
            ("*ERROR: zero pivot, matrix is singular", .rigidBody),
            ("*ERROR: too many cutbacks", .noConvergence),
            ("keyword div(phi,k) is undefined in dictionary fvSchemes", .caseSetup),
            ("Permission denied", .permission),
            ("exit 1", .unknown)
        ]
        for (message, cause) in cases { XCTAssertEqual(RunDiagnosis(message: message).cause, cause, message) }
        // The start-up banner of every OpenFOAM log is not a divergence.
        let banner = "sigFpe : Enabling floating point exception trapping (FOAM_SIGFPE).\nTime = 1"
        XCTAssertEqual(RunDiagnosis(message: "exit 1", log: banner).cause, .unknown)
        XCTAssertEqual(RunDiagnosis(message: "exit 1", log: banner + "\nFloating point exception").cause, .divergence)
        XCTAssertEqual(RunDiagnosis(message: "No space left on device", log: "Floating point exception").cause, .diskFull)
    }

    func testModelValidityFollowsTheFlowRegime() {
        var settings = CFDAnalysisSettings.standard
        settings.fluid = .custom
        settings.fluidDensity = 1
        settings.inletVelocity = 1
        settings.characteristicLengthMetres = 1
        func state(_ re: Double, _ model: String, _ kind: CFDCaseKind) -> ResultCheck.State {
            settings.dynamicViscosity = 1 / re
            settings.turbulenceModel = model
            settings.caseKind = kind
            return SimulationRun.modelValidity(settings).state
        }
        XCTAssertEqual(state(1e7, "kOmegaSST", .externalFlow), .pass)
        XCTAssertEqual(state(5e5, "kOmegaSST", .externalFlow), .review)
        XCTAssertEqual(state(1e4, "kOmegaSST", .externalFlow), .review)
        XCTAssertEqual(state(1000, "Laminar", .internalFlow), .pass)
        XCTAssertEqual(state(3000, "kEpsilon", .internalFlow), .review)
        XCTAssertEqual(state(1e5, "Laminar", .internalFlow), .review)
        settings.fluid = .air
        settings.inletVelocity = 150
        XCTAssertTrue(SimulationRun.modelValidity(settings).detail.contains("Ma 0.4"))
    }

    func testVerdictAndRecommendations() {
        var run = sample()
        XCTAssertNil(run.verdict)
        run.status = .completed
        run.checks = [.init("a", .pass, "", kind: .mesh)]
        XCTAssertEqual(run.verdict, .supported)
        run.checks.append(.init("b", .unknown, "", kind: .meshIndependence))
        XCTAssertEqual(run.verdict, .incomplete)
        XCTAssertEqual(run.recommendations.map(\.action), [.meshStudy])
        run.checks += [.init("c", .review, "", kind: .residuals), .init("d", .review, "", kind: .forces)]
        XCTAssertEqual(run.verdict, .limited)
        XCTAssertEqual(run.recommendations.map(\.action), [.meshStudy, .runUntilConverged])
        run.checks.append(.init("e", .failed, "", kind: .mesh))
        XCTAssertEqual(run.verdict, .unusable)
        run.module = "fem.calculix"
        run.checks = [.init("b", .unknown, "", kind: .meshIndependence)]
        XCTAssertEqual(run.recommendations.map(\.action), [.finerFEMMesh])
        run.status = .failed
        XCTAssertEqual(run.verdict, .unusable)
        XCTAssertTrue(run.recommendations.isEmpty)
        XCTAssertNotNil(SimulationRun.continuityNote("time step continuity errors : sum local = 1e-05, global = -2e-07, cumulative = 1e-06"))
    }

    func testBackupsRestoreGeometryKeepRunsAndAreLimited() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore()
        var (project, folder) = try store.createNew(named: "Study", at: root)
        let geometry = folder.appendingPathComponent("geometry")
        try FileManager.default.createDirectory(at: geometry, withIntermediateDirectories: true)
        let part = geometry.appendingPathComponent("wing.stl")
        try Data("original".utf8).write(to: part)
        project.name = "Before"
        try store.save(project, to: folder)
        let backup = try store.createBackup(in: folder, reason: .geometryRemoval)
        XCTAssertEqual(store.backups(in: folder).map(\.id), [backup.id])
        try FileManager.default.removeItem(at: part)
        project.name = "After"
        project.runs = [sample()]
        try store.save(project, to: folder)
        try store.restoreBackup(backup, in: folder)
        let restored = try store.load(from: folder)
        XCTAssertEqual(restored.name, "Before")
        XCTAssertEqual(restored.runs.count, 1)
        XCTAssertTrue(backup.includesGeometry)
        XCTAssertEqual(try Data(contentsOf: part), Data("original".utf8))
        for offset in 1...12 {
            try store.createBackup(in: folder, reason: .manual, now: Date().addingTimeInterval(Double(offset)))
        }
        XCTAssertEqual(store.backups(in: folder).count, ProjectStore.maximumBackups)
        XCTAssertFalse(store.backups(in: folder).contains { $0.id == backup.id })
        // A backup of another project is refused.
        let other = try store.createNew(named: "Other", at: root).bundleURL
        let foreign = try store.createBackup(in: other, reason: .manual)
        try FileManager.default.copyItem(at: other.appendingPathComponent("backups/" + foreign.id),
                                         to: folder.appendingPathComponent("backups/" + foreign.id))
        XCTAssertThrowsError(try store.restoreBackup(foreign, in: folder))
    }
}

@MainActor
final class RunRecoveryIntegrationTests: XCTestCase {
    func testRecoveryIsOfferedBeforeReplacingSavedInputs() async throws {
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
        XCTAssertNil(model.checkpointProject(), "nothing changed since the save")
        model.cfdSettings.inletVelocity = 23
        // A save while the copy is encoded makes it outdated.
        let outdated = model.checkpointProject()
        model.cfdSettings.inletVelocity = 11
        try model.saveProject()
        await outdated?.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathComponent("recovery.json").path))
        model.cfdSettings.inletVelocity = 23
        await model.checkpointProject()?.value
        try model.openProject(at: url)
        XCTAssertTrue(model.recoveryAvailable)
        XCTAssertEqual(model.cfdSettings.inletVelocity, 11)
        model.resolveRecovery(restore: true)
        XCTAssertEqual(model.cfdSettings.inletVelocity, 23)
        XCTAssertFalse(model.recoveryAvailable)
        XCTAssertEqual(model.projectBackups.map(\.reason), [.recovery])
        model.restoreProjectBackup(try XCTUnwrap(model.projectBackups.first))
        XCTAssertEqual(model.cfdSettings.inletVelocity, 11)
        model.restoreProjectBackup(try XCTUnwrap(model.projectBackups.first { $0.reason == .restore }))
        XCTAssertEqual(model.cfdSettings.inletVelocity, 23)
        model.runThermalNetwork()
        try model.openProject(at: url)
        XCTAssertEqual(model.project.runs.last?.module, "thermal.lumped")
        XCTAssertNotNil(model.project.runs.last?.configuration)
        XCTAssertEqual(model.cfdSettings.inletVelocity, 23)
    }
}
