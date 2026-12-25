//
//  OpenFOAMSolverPipelineTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class OpenFOAMSolverPipelineTests: XCTestCase {
    func testLatestSimulationTimeParsesLastTimeToken() {
        let log = """
        Time = 10
        Solving for Ux
        Time = 100s
        ExecutionTime = 264.685 s  ClockTime = 322 s
        End
        Finalising parallel run
        """
        XCTAssertEqual(OpenFOAMSolverPipeline.latestSimulationTime(from: log), 100)
        XCTAssertTrue(OpenFOAMSolverPipeline.solverFinished(in: log))
        XCTAssertNil(OpenFOAMSolverPipeline.latestSimulationTime(from: "ClockTime = 322 s\n"))
    }

    func testRemoteSolverCommandUsesPidFileAndNoTee() {
        let command = OpenFOAMSolverPipeline.remoteSolverCommand(
            bootstrap: "source /opt/openfoam13/etc/bashrc",
            solver: "simpleFoam",
            remoteCase: "/home/ubuntu/Kernfield-mac/case",
            logFileName: "log.simpleFoam",
            pidFileName: ".kernfield.simpleFoam.pid"
        )
        XCTAssertFalse(command.contains("| tee"))
        XCTAssertTrue(command.contains(".kernfield.simpleFoam.pid"))
        XCTAssertTrue(command.contains("stdbuf -oL -eL simpleFoam"))
        XCTAssertTrue(command.contains("decomposePar -time 0 -force"))
        XCTAssertTrue(command.contains("mpirun -np \"$ranks\""))
        XCTAssertTrue(command.contains("reconstructPar -latestTime"))
        XCTAssertTrue(command.contains("method scotch"))
        XCTAssertTrue(command.contains("wait $(cat"))
    }

    func testRecommendedParallelRanksLeavesCapacityForTheVM() {
        XCTAssertEqual(OpenFOAMSolverPipeline.recommendedParallelRanks(availableCores: 1), 1)
        XCTAssertEqual(OpenFOAMSolverPipeline.recommendedParallelRanks(availableCores: 4), 2)
        XCTAssertEqual(OpenFOAMSolverPipeline.recommendedParallelRanks(availableCores: 12), 10)
        XCTAssertEqual(OpenFOAMSolverPipeline.recommendedParallelRanks(availableCores: 32), 12)
    }

    func testForceCoeffsParseFiveColumnLayout() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldForceCoeffs-\(UUID().uuidString)", isDirectory: true)
        let post = temporary.appendingPathComponent("postProcessing/forceCoeffs1/500", isDirectory: true)
        try FileManager.default.createDirectory(at: post, withIntermediateDirectories: true)
        let dat = post.appendingPathComponent("coefficient.dat")
        try """
        # Time Cm Cd Cl
        500 0.01 0.32 -0.05
        """.write(to: dat, atomically: true, encoding: .utf8)

        defer { try? FileManager.default.removeItem(at: temporary) }

        let settings = CFDAnalysisSettings.standard.asSimulationSettings()
        let result = ForceCoeffsReader().readLatest(
            from: temporary.path,
            settings: settings,
            boundingBox: nil
        )

        guard case .success(let coeffs) = result else {
            return XCTFail("Expected success, got \(result)")
        }
        XCTAssertEqual(coeffs.cd, 0.32, accuracy: 1e-9)
        XCTAssertEqual(coeffs.cl, -0.05, accuracy: 1e-9)
        XCTAssertEqual(coeffs.timeDirectory, "500")
        XCTAssertFalse(coeffs.assessment.isReliable)
        XCTAssertEqual(coeffs.assessment.sampleCount, 1)
    }

    func testNegativeDragIsPreliminaryAndCaseAxesAreShown() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldForceSigns-\(UUID().uuidString)", isDirectory: true)
        let post = temporary.appendingPathComponent("postProcessing/forceCoeffs1/0", isDirectory: true)
        try FileManager.default.createDirectory(at: post, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let rows = (1...35).map { "\($0) 0 -0.30 0.8" }.joined(separator: "\n")
        try "# dragDir : (0 1 0)\n# liftDir : (0 0 1)\n\(rows)\n"
            .write(to: post.appendingPathComponent("coefficient.dat"), atomically: true, encoding: .utf8)

        let result = ForceCoeffsReader().readLatest(
            from: temporary.path,
            settings: CFDAnalysisSettings.standard.asSimulationSettings(),
            boundingBox: nil
        )
        guard case .success(let coefficients) = result else { return XCTFail("Expected coefficients") }
        XCTAssertEqual(coefficients.dragDirection, "+Y")
        XCTAssertEqual(coefficients.liftDirection, "+Z")
        XCTAssertFalse(coefficients.assessment.isReliable)
        XCTAssertTrue(coefficients.assessment.message.contains("drag is negative"))
    }

    func testForceCoeffsMarksOscillatingLargeCoefficientsAsPreliminary() {
        var samples: [(cd: Double, cl: Double)] = []
        for index in 0..<10 {
            if index.isMultiple(of: 2) {
                samples.append((cd: -700, cl: -400))
            } else {
                samples.append((cd: 600, cl: 240))
            }
        }

        let assessment = ForceCoefficientsAssessment.evaluate(samples: samples)

        XCTAssertFalse(assessment.isReliable)
        XCTAssertTrue(assessment.message.contains("implausibly large"))
        XCTAssertTrue(assessment.message.contains("still vary"))
    }

    func testForceCoeffsMarksSettledHistoryAsReliable() {
        var samples: [(cd: Double, cl: Double)] = []
        for index in 0..<40 {
            let offset = Double(index % 2)
            samples.append((cd: 0.10 + offset * 0.001, cl: 0.80 - offset * 0.002))
        }

        let assessment = ForceCoefficientsAssessment.evaluate(samples: samples)

        XCTAssertTrue(assessment.isReliable)
        XCTAssertLessThan(assessment.trailingRelativeVariation, 0.1)
    }

    /// Adaptive Δt: a long final step with Cd = 1 must dominate the mean.
    func testTransientTimeAverageWeightsByDeltaT() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldAdaptiveDt-\(UUID().uuidString)", isDirectory: true)
        let post = temporary.appendingPathComponent("postProcessing/forceCoeffs1/0", isDirectory: true)
        let system = temporary.appendingPathComponent("system", isDirectory: true)
        try FileManager.default.createDirectory(at: post, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try "application     pimpleFoam;\n".write(
            to: system.appendingPathComponent("controlDict"), atomically: true, encoding: .utf8)
        // First half discarded by the reader; settled window ends with a long Δt at Cd = 1.
        var rows = (0..<4).map { "\(Double($0) * 0.01) 0 0 0" }
        rows += ["0.04 0 0 0", "0.05 0 0 0", "0.06 0 0 0", "0.16 0 1 0"]
        try rows.joined(separator: "\n").write(
            to: post.appendingPathComponent("coefficient.dat"), atomically: true, encoding: .utf8)

        let direct = ForceCoeffsReader.timeWeightedMean([
            .init(time: 0, cd: 0, cl: 0), .init(time: 0.01, cd: 0, cl: 0),
            .init(time: 0.02, cd: 0, cl: 0), .init(time: 0.12, cd: 1, cl: 0),
        ])
        XCTAssertEqual(direct.cd, 0.1 / 0.12, accuracy: 1e-12, "right-Riemann mean of the audit case")

        let result = ForceCoeffsReader().readLatest(
            from: temporary.path,
            settings: CFDAnalysisSettings.standard.asSimulationSettings(),
            boundingBox: nil
        )
        guard case .success(let coefficients) = result else { return XCTFail("Expected coefficients") }
        XCTAssertTrue(coefficients.isTimeAveraged)
        // Settled window [0.04, 0.05, 0.06, 0.16]: Δt-weighted Cd = 0.10/0.12 ≈ 0.833.
        // An unweighted sample mean of the four points would be 0.25.
        XCTAssertEqual(coefficients.cd, 0.10 / 0.12, accuracy: 1e-9)
        XCTAssertGreaterThan(coefficients.cd, 0.5)
    }

    func testTransientCaseReportsTimeAverageOverSecondHalf() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldTransient-\(UUID().uuidString)", isDirectory: true)
        let post = temporary.appendingPathComponent("postProcessing/forceCoeffs1/0", isDirectory: true)
        let system = temporary.appendingPathComponent("system", isDirectory: true)
        try FileManager.default.createDirectory(at: post, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try "application     pimpleFoam;\n".write(
            to: system.appendingPathComponent("controlDict"), atomically: true, encoding: .utf8)
        // Start-up spike, then an even oscillation around Cd 0.10 / Cl 0.50.
        let rows = (0..<200).map { step -> String in
            let t = Double(step) * 0.001
            let swing = sin(Double(step) * 0.6)
            let startUp = step < 40 ? 2.0 : 0
            return "\(t) 0 \(0.10 + startUp + 0.02 * swing) \(0.50 + 0.1 * swing)"
        }.joined(separator: "\n")
        try rows.write(to: post.appendingPathComponent("coefficient.dat"), atomically: true, encoding: .utf8)

        let result = ForceCoeffsReader().readLatest(
            from: temporary.path,
            settings: CFDAnalysisSettings.standard.asSimulationSettings(),
            boundingBox: nil
        )
        guard case .success(let coefficients) = result else { return XCTFail("Expected coefficients") }
        XCTAssertTrue(coefficients.isTimeAveraged)
        XCTAssertEqual(coefficients.averagingStartTime ?? -1, 0.1, accuracy: 1e-9)
        XCTAssertEqual(coefficients.cd, 0.10, accuracy: 0.005)
        XCTAssertEqual(coefficients.cl, 0.50, accuracy: 0.02)
        XCTAssertEqual(coefficients.history.count, 200)
        XCTAssertTrue(coefficients.assessment.isReliable, coefficients.assessment.message)
    }

    func testContinuedRunJoinsForceSegmentsAndStartsFromLatestTime() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldContinue-\(UUID().uuidString)", isDirectory: true)
        let forces = temporary.appendingPathComponent("postProcessing/forceCoeffs1", isDirectory: true)
        let system = temporary.appendingPathComponent("system", isDirectory: true)
        for folder in ["0", "0.1"] {
            try FileManager.default.createDirectory(at: forces.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try "application     pimpleFoam;\nstartFrom       startTime;\nendTime 1;\n".write(
            to: system.appendingPathComponent("controlDict"), atomically: true, encoding: .utf8)
        // First run: t = 0 … 0.1; continued run restarts at 0.1 (overlap) up to 0.2.
        func rows(_ range: ClosedRange<Int>) -> String {
            range.map { "\(Double($0) * 0.001) 0 0.2 0.5" }.joined(separator: "\n")
        }
        try rows(0...100).write(to: forces.appendingPathComponent("0/coefficient.dat"), atomically: true, encoding: .utf8)
        try rows(100...200).write(to: forces.appendingPathComponent("0.1/coefficient.dat"), atomically: true, encoding: .utf8)

        let result = ForceCoeffsReader().readLatest(
            from: temporary.path, settings: CFDAnalysisSettings.standard.asSimulationSettings(), boundingBox: nil
        )
        guard case .success(let coefficients) = result else { return XCTFail("Expected coefficients") }
        XCTAssertEqual(coefficients.history.count, 201, "segments are joined without the duplicated restart sample")
        XCTAssertEqual(coefficients.history.last?.time ?? 0, 0.2, accuracy: 1e-9)

        XCTAssertNil(OpenFOAMSolverPipeline.latestResultTime(casePath: temporary.path))
        for time in ["0.05", "0.1"] {
            let folder = temporary.appendingPathComponent(time, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try "U".write(to: folder.appendingPathComponent("U"), atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(OpenFOAMSolverPipeline.latestResultTime(casePath: temporary.path) ?? 0, 0.1, accuracy: 1e-12)

        try ControlDictPatcher.setStartFrom(casePath: temporary.path, continuing: true)
        let control = try String(contentsOf: system.appendingPathComponent("controlDict"), encoding: .utf8)
        XCTAssertTrue(control.contains("startFrom       latestTime;"), control)

        let command = OpenFOAMSolverPipeline.remoteSolverCommand(
            bootstrap: "true", solver: "pimpleFoam", remoteCase: "/cases/a",
            logFileName: "log.pimpleFoam", pidFileName: ".pid", continuing: true
        )
        XCTAssertTrue(command.contains("decomposePar -latestTime -force"))
        XCTAssertTrue(command.contains("log.pimpleFoam.previous"))

        let progress = OpenFOAMSolverPipeline.stepProgress(latestTime: 0.15, endTime: 0.2, timeStepSeconds: 0.001, startTime: 0.1)
        XCTAssertEqual(progress.fraction, 0.5, accuracy: 1e-9, "progress counts only the continued part")
        XCTAssertTrue(progress.label.contains("150"), progress.label)
    }

    func testTransientStepRecommendationsFollowFlowThroughs() {
        var settings = CFDAnalysisSettings.standard
        settings.solver = .pimpleFoam
        settings.characteristicLengthMetres = 0.285
        settings.inletVelocity = 30
        settings.cellSizeMillimetres = 50
        let steps = CFDStepRecommendation.recommendations(for: settings).map(\.steps)
        // dt = 0.5 * 50 mm / 16 / 30 m/s ≈ 5.2e-5 s → ≈ 182 steps per flow-through.
        XCTAssertEqual(steps, [350, 1100, 2750])
    }

    func testVortexIsoValueScalesWithFreestreamAndCommandMovesSurface() {
        let iso = OpenFOAMVortexPipeline.isoValue(threshold: .medium, inletVelocity: 15, characteristicLengthMetres: 0.15)
        XCTAssertEqual(iso, 25 * 100 * 100, accuracy: 1e-6)
        let command = OpenFOAMVortexPipeline.remoteVortexCommand(
            bootstrap: "true", remoteCase: "/cases/a", isoValue: iso, wallMaskDistance: 0.0075
        )
        XCTAssertTrue(command.contains("foamPostProcess -latestTime -func Q"))
        XCTAssertTrue(command.contains("isoField Q; isoValue 250000;"))
        XCTAssertTrue(command.contains("foamPostProcess -latestTime -dict system/kernfieldVortexDict"))
        XCTAssertTrue(command.contains("find postProcessing/kernfieldVortexLatest -name '*.vtk'"))
        XCTAssertTrue(command.contains("postProcessing/vortexKernfield/vortex.vtk"))
    }

    func testVortexSurfaceMasksTheBoundaryLayerSkin() throws {
        XCTAssertEqual(OpenFOAMVortexPipeline.wallMaskDistance(characteristicLengthMetres: 0.285), 0.01425, accuracy: 1e-12)
        XCTAssertEqual(OpenFOAMVortexPipeline.wallMaskDistance(characteristicLengthMetres: 4), 0.2, accuracy: 1e-12)

        let dict = OpenFOAMVortexPipeline.wallMaskTopoSetDictText(distance: 0.01425)
        XCTAssertTrue(dict.contains("source patchDistanceToCell; patches (\"vehicle.*\"); distance 0.01425;"), dict)
        XCTAssertFalse(dict.contains("\n"), "dictionary is written by a one-line printf")
        XCTAssertFalse(dict.contains("'"), "dictionary is single-quoted in the shell")
        // Near-wall cells are selected, inverted, turned into the zone, then the set is dropped.
        let order = ["action new; source patchDistanceToCell", "action invert", "type cellZoneSet; action new; source setToCellZone", "action remove"]
        let positions = try order.map { try XCTUnwrap(dict.range(of: $0)?.lowerBound, $0) }
        XCTAssertEqual(positions, positions.sorted())

        let functions = OpenFOAMVortexPipeline.latestFunctionsDictText(isoValue: 277008.3)
        XCTAssertTrue(functions.contains("zone kernfieldVortexZone;"), functions)
        XCTAssertFalse(functions.contains("'"))

        let command = OpenFOAMVortexPipeline.remoteVortexCommand(
            bootstrap: "true", remoteCase: "/cases/a", isoValue: 277008.3, wallMaskDistance: 0.01425
        )
        let q = try XCTUnwrap(command.range(of: "-func Q")?.lowerBound)
        let mask = try XCTUnwrap(command.range(of: "topoSet -noFunctionObjects -dict system/topoSetDict.kernfieldVortex")?.lowerBound)
        let iso = try XCTUnwrap(command.range(of: "-dict system/kernfieldVortexDict")?.lowerBound)
        XCTAssertTrue(q < mask && mask < iso, "zone must exist before the iso-surface is cut to it")
        XCTAssertTrue(command.contains("|| echo 'Kernfield: vortex wall mask skipped'"), "a failed mask must not fail the view")
        XCTAssertTrue(command.contains("distance 0.01425;"))

        let solver = OpenFOAMSolverPipeline.remoteSolverCommand(
            bootstrap: "true", solver: "pimpleFoam", remoteCase: "/cases/a",
            logFileName: "log.pimpleFoam", pidFileName: ".pid"
        )
        let solverMask = try XCTUnwrap(solver.range(of: "if [ -f system/topoSetDict.kernfieldVortex ]; then { topoSet")?.lowerBound)
        let decompose = try XCTUnwrap(solver.range(of: "decomposePar -time 0")?.lowerBound)
        XCTAssertTrue(solverMask < decompose, "the zone must be decomposed with the mesh")
    }

    func testPlanformReferenceAreaRescalesCoefficientsButKeepsForces() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldAref-\(UUID().uuidString)", isDirectory: true)
        let post = temporary.appendingPathComponent("postProcessing/forceCoeffs1/0", isDirectory: true)
        try FileManager.default.createDirectory(at: post, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        // Wing like Test-16: span 1.02 m (X), chord 0.285 m (Y, flow), height 0.16 m (Z).
        let box = STLBoundingBox(minX: -510, maxX: 510, minY: -60, maxY: 225, minZ: -80, maxZ: 80)
        let rows = (1...40).map { "\($0) 0 0.47 -2.37" }.joined(separator: "\n")
        try "# magUInf : 3.000000e+01\n# Aref : 1.632000e-01\n\(rows)\n"
            .write(to: post.appendingPathComponent("coefficient.dat"), atomically: true, encoding: .utf8)

        var settings = CFDAnalysisSettings.standard
        settings.flowDirection = .plusY
        settings.inletVelocity = 30
        let frontal = try XCTUnwrap(try? ForceCoeffsReader().readLatest(
            from: temporary.path, settings: settings.asSimulationSettings(), boundingBox: box).get())
        settings.referenceAreaMode = .planform
        let planform = try XCTUnwrap(try? ForceCoeffsReader().readLatest(
            from: temporary.path, settings: settings.asSimulationSettings(), boundingBox: box).get())

        XCTAssertEqual(frontal.referenceArea, 0.1632, accuracy: 1e-9)
        XCTAssertEqual(frontal.cl, -2.37, accuracy: 1e-9)
        XCTAssertEqual(planform.referenceArea, 1.02 * 0.285, accuracy: 1e-9)
        XCTAssertEqual(planform.cl, -2.37 * 0.1632 / (1.02 * 0.285), accuracy: 1e-9)
        XCTAssertEqual(planform.liftForce, frontal.liftForce, accuracy: 1e-9)
        XCTAssertEqual(planform.history.last?.cl ?? 0, planform.cl, accuracy: 1e-9)

        settings.referenceAreaMode = .custom
        settings.customReferenceAreaSquareMetres = 0.5
        XCTAssertEqual(settings.asSimulationSettings().referenceArea(using: box), 0.5, accuracy: 1e-12)
    }

    func testTransientProgressCountsTimeStepsInsteadOfClampingToOne() {
        let dt = 5.20833e-5
        let progress = OpenFOAMSolverPipeline.stepProgress(latestTime: 0.00646, endTime: 1100 * dt, timeStepSeconds: dt)
        XCTAssertEqual(progress.fraction, 0.00646 / (1100 * dt), accuracy: 1e-9)
        XCTAssertTrue(progress.label.contains("124 / 1"), progress.label)
        XCTAssertTrue(progress.label.contains("t = 0.00646 s"), progress.label)

        let steady = OpenFOAMSolverPipeline.stepProgress(latestTime: 250, endTime: 600, timeStepSeconds: nil)
        XCTAssertEqual(steady.fraction, 250.0 / 600, accuracy: 1e-12)
        XCTAssertTrue(steady.label.contains("250 / 600"), steady.label)

        XCTAssertEqual(OpenFOAMSolverPipeline.latestSimulationTime(from: "Time = 5.20833e-05s\n") ?? 0, 5.20833e-5, accuracy: 1e-12)
    }

    func testDivergedRunIsDetectedAndExplainedWithMeshAndGroundContact() throws {
        XCTAssertTrue(OpenFOAMSolverPipeline.divergenceDetected(in: "Courant Number mean: nan max: nan\n"))
        XCTAssertTrue(OpenFOAMSolverPipeline.divergenceDetected(in: "GAMG:  Solving for p, Initial residual = nan, Final residual = nan, No Iterations 1000\n"))
        XCTAssertFalse(OpenFOAMSolverPipeline.divergenceDetected(in: "Courant Number mean: 0.03 max: 6.8\nSelecting finite volume scheme\n"))

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldDiverged-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("system"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try " ***Max skewness = 7.50663, 624 highly skew faces detected which may impair the quality of the results\nFailed 1 mesh checks.\n"
            .write(to: folder.appendingPathComponent("log.checkMesh"), atomically: true, encoding: .utf8)
        try "Bounding Box : (-40 -100 -30) (40 100 30)\n"
            .write(to: folder.appendingPathComponent("log.surfaceFeatures"), atomically: true, encoding: .utf8)
        try "vertices\n(\n    (-280 -1700 -30)\n    (280 -1700 -30)\n    (280 700 270)\n);\n"
            .write(to: folder.appendingPathComponent("system/blockMeshDict"), atomically: true, encoding: .utf8)

        XCTAssertTrue(OpenFOAMSolverPipeline.bodyRestsOnDomainFloor(caseURL: folder))
        let message = OpenFOAMSolverPipeline.divergenceMessage(solver: "pimpleFoam", step: 4, casePath: folder.path)
        XCTAssertTrue(message.contains("624 highly skew faces"), message)
        XCTAssertTrue(message.contains("ground"), message)
        XCTAssertFalse(message.contains("Courant number of"), message)

        // Test-17 V3: local Courant 7 next to a mean of 0.035 from collapsed layers.
        try "Time = 0\nCourant Number mean: 0.0346097 max: 7.03361\nCourant Number mean: 0.0348 max: 14.9\n"
            .write(to: folder.appendingPathComponent("log.pimpleFoam"), atomically: true, encoding: .utf8)
        let courant = try XCTUnwrap(OpenFOAMSolverPipeline.initialCourant(in: "Courant Number mean: 0.0346097 max: 7.03361"))
        XCTAssertEqual(courant.max, 7.03361, accuracy: 1e-9)
        let thinCells = OpenFOAMSolverPipeline.divergenceMessage(solver: "pimpleFoam", step: 13, casePath: folder.path)
        XCTAssertTrue(thinCells.contains("Courant number of 7.0"), thinCells)
    }
}
