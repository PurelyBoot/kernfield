//
//  CFDStudyTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class CFDStudyTests: XCTestCase {
    func testValuesParseListsAndRanges() {
        XCTAssertEqual(CFDStudy.parseValues("0, 4, 8, 12"), [0, 4, 8, 12])
        XCTAssertEqual(CFDStudy.parseValues("20;30 40"), [20, 30, 40])
        XCTAssertEqual(CFDStudy.parseValues("0:2:6"), [0, 2, 4, 6])
        XCTAssertEqual(CFDStudy.parseValues("abc"), [])
    }

    func testParameterAndMeshStudiesSetTheRightOverrides() {
        let sweep = CFDStudy.parameter(.inletVelocity, values: [20, 30], name: "v")
        XCTAssertEqual(sweep.jobs.map(\.inletVelocity), [20, 30])
        XCTAssertNil(sweep.jobs[0].angleOfAttackDegrees)

        let mesh = CFDStudy.meshIndependence(baseCellSizeMillimetres: 10, name: "m")
        XCTAssertEqual(mesh.jobs.count, 3)
        XCTAssertEqual(mesh.jobs[0].cellSizeMillimetres ?? 0, 20, accuracy: 1e-9)
        XCTAssertEqual(mesh.jobs[1].cellSizeMillimetres ?? 0, 10 * 2.0.squareRoot(), accuracy: 1e-9)
        XCTAssertEqual(mesh.jobs[2].cellSizeMillimetres ?? 0, 10, accuracy: 1e-9)
        XCTAssertTrue(mesh.csv().hasPrefix("label,value,status,cells,cd,cl,case\n"))
    }

    func testGridConvergenceIndexFollowsRoache() throws {
        // Second-order convergence with r = √2: errors 0.04, 0.02, 0.01 → f∞ = 0.30.
        let study = CFDMeshIndependence(coarse: 0.34, medium: 0.32, fine: 0.31)
        XCTAssertTrue(study.isMonotone)
        XCTAssertEqual(try XCTUnwrap(study.observedOrder), 2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(study.extrapolated), 0.30, accuracy: 1e-9)
        XCTAssertEqual(study.relativeChange, 0.01 / 0.31, accuracy: 1e-12)
        XCTAssertFalse(study.isIndependent, "3 % change is not mesh-independent")

        let settled = CFDMeshIndependence(coarse: 0.3120, medium: 0.3105, fine: 0.3100)
        XCTAssertTrue(settled.isIndependent, settled.verdict)

        let oscillating = CFDMeshIndependence(coarse: 0.30, medium: 0.33, fine: 0.31)
        XCTAssertFalse(oscillating.isMonotone)
        XCTAssertNil(oscillating.gci)
    }

    func testAngleOfAttackPitchesTheLeadingEdgeUp() {
        // Plate along the flow (−Y, like Test-17): leading edge at +y.
        let triangle: STLIntegrity.Triangle = (SIMD3(0, 1, 0), SIMD3(0, -1, 0), SIMD3(1, -1, 0))
        let rotated = CFDStudyGeometry.rotate([triangle], angleOfAttackDegrees: 10, flowDirection: .minusY)[0]
        XCTAssertGreaterThan(rotated.0.z, 0, "the upstream end rises")
        XCTAssertLessThan(rotated.1.z, 0)
        XCTAssertEqual(simd_length(rotated.0 - rotated.1), 2, accuracy: 1e-9, "a rigid rotation")
        XCTAssertEqual(rotated.0.x, 0, accuracy: 1e-12, "the span axis is untouched")
    }

    func testStudyHelpers() {
        XCTAssertEqual(WorkbenchModel.studySlug("Anstellwinkel 4 °"), "Anstellwinkel-4")
        XCTAssertEqual(WorkbenchModel.cellCount(fromCheckMesh: "Mesh stats\n    cells:            4057398\n"), 4057398)
    }
}
