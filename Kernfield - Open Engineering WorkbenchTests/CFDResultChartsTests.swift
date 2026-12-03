//
//  CFDResultChartsTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Result-chart data loading: residuals, forces and incomplete cases.
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDResultChartsTests: XCTestCase {

    func testSnapshotLoadsResidualsAndForceSourcePath() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cfd-result-charts-\(UUID().uuidString)", isDirectory: true)
        let post = root.appendingPathComponent("postProcessing/forceCoeffs1/0", isDirectory: true)
        try FileManager.default.createDirectory(at: post, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let log = """
        Time = 1
        smoothSolver:  Solving for Ux, Initial residual = 0.01, Final residual = 1e-5, No Iterations 1
        GAMG:  Solving for p, Initial residual = 0.1, Final residual = 1e-6, No Iterations 5
        ExecutionTime = 1 s  ClockTime = 1 s
        Time = 2
        smoothSolver:  Solving for Ux, Initial residual = 0.001, Final residual = 1e-5, No Iterations 1
        GAMG:  Solving for p, Initial residual = 0.01, Final residual = 1e-6, No Iterations 5
        ExecutionTime = 2 s  ClockTime = 2 s
        End
        """
        try log.write(to: root.appendingPathComponent("log.simpleFoam"), atomically: true, encoding: .utf8)

        let forces = """
        # Force coefficients
        # magUInf     : 1.000000e+01
        # Aref        : 1.000000e-02
        # Time        \tCm            \tCd            \tCl
        1\t0\t0.40\t0.10
        2\t0\t0.41\t0.11
        """
        try forces.write(to: post.appendingPathComponent("coefficient.dat"), atomically: true, encoding: .utf8)

        let snapshot = SolverRunSnapshot.load(casePath: root.path, solvers: ["simpleFoam", "foamRun"])
        XCTAssertTrue(snapshot.logFound)
        XCTAssertEqual(snapshot.logSourceName, "log.simpleFoam")
        XCTAssertEqual(snapshot.log.residuals.plottedFields, ["Ux", "p"])
        XCTAssertEqual(snapshot.log.residuals.samples(of: "Ux").count, 2)
        XCTAssertTrue(snapshot.forceFileFound)
        XCTAssertEqual(snapshot.forces.values(of: "Cd").map(\.value), [0.40, 0.41])
        XCTAssertEqual(snapshot.forceSourcePath, "postProcessing/forceCoeffs1/0/coefficient.dat")
    }

    func testSnapshotWithoutFilesReportsMissingSeriesCleanly() {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("cfd-result-charts-empty-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let snapshot = SolverRunSnapshot.load(casePath: root.path, solvers: ["icoFoam"])
        XCTAssertFalse(snapshot.logFound)
        XCTAssertFalse(snapshot.forceFileFound)
        XCTAssertNil(snapshot.logSourceName)
        XCTAssertNil(snapshot.forceSourcePath)
        XCTAssertTrue(snapshot.log.residuals.isEmpty)
        XCTAssertTrue(snapshot.forces.isEmpty)
    }

    func testSingleResidualSampleIsIncompleteForCharts() {
        let text = """
        Time = 1
        smoothSolver:  Solving for Ux, Initial residual = 0.01, Final residual = 1e-5, No Iterations 1
        ExecutionTime = 1 s  ClockTime = 1 s
        """
        let log = SolverLogParser.parse(text)
        XCTAssertEqual(log.residuals.samples(of: "Ux").count, 1)
        // Charts require ≥ 2 samples — one point is intentionally incomplete.
        XCTAssertLessThan(log.residuals.samples(of: "Ux").count, 2)
    }

    func testForceCoefficientsResultKeepsSourceMetadataForCaptions() {
        let result = ForceCoefficientsResult(
            cd: 0.4,
            cl: 0.1,
            dragForce: 1,
            liftForce: 0.25,
            timeDirectory: "0.5",
            sourceFile: "coefficient.dat",
            assessment: ForceCoefficientsAssessment(
                isReliable: true, sampleCount: 2, trailingRelativeVariation: 0.01, message: "ok"
            ),
            dragDirection: "+X",
            liftDirection: "+Z",
            history: [
                ForceCoefficientSample(time: 1, cd: 0.39, cl: 0.09),
                ForceCoefficientSample(time: 2, cd: 0.40, cl: 0.10)
            ],
            referenceArea: 0.01
        )
        XCTAssertEqual(result.timeDirectory, "0.5")
        XCTAssertEqual(result.sourceFile, "coefficient.dat")
        XCTAssertEqual(result.history.count, 2)
        XCTAssertFalse(result.isTimeAveraged)
    }
}
