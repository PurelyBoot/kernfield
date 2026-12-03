//
//  STLIntegrityTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class STLIntegrityTests: XCTestCase {
    private func cube() -> [STLIntegrity.Triangle] {
        let v: [SIMD3<Double>] = [[0,0,0],[10,0,0],[10,10,0],[0,10,0],[0,0,10],[10,0,10],[10,10,10],[0,10,10]]
        let faces = [[0,2,1],[0,3,2],[4,5,6],[4,6,7],[0,1,5],[0,5,4],[1,2,6],[1,6,5],[2,3,7],[2,7,6],[3,0,4],[3,4,7]]
        return faces.map { (v[$0[0]], v[$0[1]], v[$0[2]]) }
    }

    func testClosedCubeIsWatertight() {
        XCTAssertTrue(STLIntegrity.check(cube()).isWatertight)
    }

    func testLeftoverProfileFaceIsRemovedOnlyWhenBodyEndsUpClosed() {
        // A flat 2-triangle sheet sticking out of the cube in z = 5 (like a revolve's profile face).
        let sheet: [STLIntegrity.Triangle] = [
            ([10, 2, 5], [20, 2, 5], [20, 8, 5]),
            ([10, 2, 5], [20, 8, 5], [10, 8, 5])
        ]
        let broken = cube() + sheet
        XCTAssertFalse(STLIntegrity.check(broken).isWatertight)

        let repaired = STLIntegrity.repairingSheets(broken)
        XCTAssertEqual(repaired.report.removedSheetTriangles, 2)
        XCTAssertTrue(repaired.report.isWatertight)
        XCTAssertEqual(repaired.triangles.count, 12)

        // A genuine hole is not "repaired" by deleting faces.
        let holed = Array(cube().dropLast())
        let untouched = STLIntegrity.repairingSheets(holed)
        XCTAssertEqual(untouched.triangles.count, 11)
        XCTAssertEqual(untouched.report.removedSheetTriangles, 0)
        XCTAssertFalse(untouched.report.isWatertight)
    }

    /// Run with TEST_RUNNER_KERNFIELD_STL_CHECK=/path/to/file.stl to check a real export.
    func testOptionalRealFile() throws {
        guard let path = ProcessInfo.processInfo.environment["KERNFIELD_STL_CHECK"] else { return }
        let triangles = try STLIntegrity.readASCII(URL(fileURLWithPath: path))
        let before = STLIntegrity.check(triangles)
        let repaired = STLIntegrity.repairingSheets(triangles)
        print("KERNFIELD_STL_CHECK before: \(before) after: \(repaired.report)")
        XCTAssertTrue(repaired.report.isWatertight)
    }
}
