//
//  GenerativeDesignPipelineTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  End-to-end runs of process-driven generative design on a cantilever
//  plate: every process must deliver a part that passes its own rules.
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class GenerativeDesignPipelineTests: XCTestCase {
    private let size = SIMD3<Double>(60, 30, 10)

    private func settings(_ process: ManufacturingProcess) -> GenerativeDesignSettings {
        var s = GenerativeDesignSettings()
        s.process = process
        s.volumeFraction = 0.4
        s.maxIterations = 24
        s.toolDiameterMillimetres = 4
        s.ballToolDiameterMillimetres = 4
        s.floorThicknessMillimetres = 2
        s.minWallMillimetres = 2
        s.mainAxis = .plusZ
        s.buildDirection = .plusZ
        return s
    }

    private func run(_ process: ManufacturingProcess, configure: (inout GenerativeDesignSettings) -> Void = { _ in }) throws -> GenerativeDesignResult {
        var s = settings(process)
        configure(&s)
        return try GenerativeDesignPipeline.run(input: GenerativeTestBox.cantilever(size: size, cell: 2), settings: s)
    }

    func testEveryProcessDeliversAPartThatPassesItsRules() throws {
        for process in ManufacturingProcess.allCases {
            let result = try run(process)
            for check in result.checks {
                XCTAssertTrue(check.passed, "\(process): \(check.title) – \(check.detail)")
            }
            XCTAssertGreaterThan(result.massReduction, 0.3, "\(process)")
            XCTAssertLessThan(result.massReduction, 0.85, "\(process)")
            XCTAssertGreaterThan(result.relativeStiffness, 0.15, "\(process)")
            XCTAssertLessThanOrEqual(result.relativeStiffness, 1.0 + 1e-9, "\(process)")
            XCTAssertFalse(result.history.isEmpty)
            print(process, "mass", result.massReduction, "stiff", result.relativeStiffness, "it", result.history.count,
                  "c", result.history.first!.compliance, "→", result.history.last!.compliance, "solver it", result.solverIterations)
        }
    }

    func testAutomaticToolAxisIsTheThinnestDirection() throws {
        let result = try run(.milling3Axis)
        XCTAssertEqual(result.settings.toolAxis, .plusZ)
    }
}
