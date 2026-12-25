//
//  FEMLoadDirectionTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class FEMLoadDirectionTests: XCTestCase {
    private func region(_ n: SIMD3<Double>, area: Double = 100) -> FEMFaceRegion {
        FEMFaceRegion(triangleIndices: [0], normalX: n.x, normalY: n.y, normalZ: n.z, centroidX: 0, centroidY: 0, centroidZ: 0, area: area)
    }

    private func assertEqual(_ f: (Double, Double, Double), _ e: SIMD3<Double>, line: UInt = #line) {
        XCTAssertEqual(f.0, e.x, accuracy: 1e-9, line: line)
        XCTAssertEqual(f.1, e.y, accuracy: 1e-9, line: line)
        XCTAssertEqual(f.2, e.z, accuracy: 1e-9, line: line)
    }

    func testComponentsAreTheForce() {
        var load = FEMSurfaceLoad(region: region(SIMD3(0, 0, 1)))
        load.changeDirection(to: .components)
        load.components = SIMD3(3, -4, 12)
        XCTAssertEqual(load.magnitude, 13, accuracy: 1e-12)
        assertEqual(load.forceVectorNewtons(), SIMD3(3, -4, 12))
        // Clearing a load and typing one component again.
        load.components = .zero
        assertEqual(load.forceVectorNewtons(), .zero)
        load.components = SIMD3(0, 7, 0)
        assertEqual(load.forceVectorNewtons(), SIMD3(0, 7, 0))
    }

    func testComponentsOfAPressureActOnTheArea() {
        var load = FEMSurfaceLoad(region: region(SIMD3(0, 0, 1), area: 100))
        load.changeDirection(to: .components)
        load.magnitudeKind = .pressurePascals
        load.components = SIMD3(1e6, 0, 0)
        assertEqual(load.forceVectorNewtons(), SIMD3(100, 0, 0)) // 1 MPa · 100 mm²
    }

    func testAngleToTheFace() {
        var load = FEMSurfaceLoad(region: region(SIMD3(0, 0, 1)))
        load.changeDirection(to: .faceAngle)
        load.magnitude = 10
        load.faceAngle = FEMFaceAngle(elevationDegrees: 90, turnDegrees: 35)
        assertEqual(load.forceVectorNewtons(), SIMD3(0, 0, -10))
        load.faceAngle = FEMFaceAngle(elevationDegrees: 0, turnDegrees: 0)
        assertEqual(load.forceVectorNewtons(), SIMD3(10, 0, 0))
        load.faceAngle = FEMFaceAngle(elevationDegrees: 0, turnDegrees: 90)
        assertEqual(load.forceVectorNewtons(), SIMD3(0, 10, 0))
        load.faceAngle = FEMFaceAngle(elevationDegrees: 30, turnDegrees: 180)
        assertEqual(load.forceVectorNewtons(), SIMD3(-10 * cos(.pi / 6), 0, -5))
        load.faceAngle = FEMFaceAngle(elevationDegrees: -90, turnDegrees: 0)
        assertEqual(load.forceVectorNewtons(), SIMD3(0, 0, 10))
    }

    func testAngleIsMeasuredToEveryFace() {
        for n in [SIMD3(1.0, 0, 0), SIMD3(-1, 0, 0), SIMD3(0, 1, 0), simd_normalize(SIMD3(1.0, 2, -3))] {
            for elevation in [-60.0, 0, 25, 90] {
                let d = FEMFaceAngle(elevationDegrees: elevation, turnDegrees: 77).direction(normal: n)
                XCTAssertEqual(simd_length(d), 1, accuracy: 1e-12)
                XCTAssertEqual(asin(-simd_dot(d, n)) * 180 / .pi, elevation, accuracy: 1e-6)
            }
        }
        XCTAssertEqual(FEMFaceAngle.reference(normal: SIMD3(1, 0, 0)).axisName, "+Y")
        XCTAssertEqual(FEMFaceAngle.reference(normal: SIMD3(0, 0, 1)).axisName, "+X")
    }

    func testChangingToComponentsKeepsTheLoad() {
        var load = FEMSurfaceLoad(region: region(SIMD3(0, 1, 0)))
        load.direction = .normalInward
        load.magnitude = 250
        load.changeDirection(to: .components)
        assertEqual(load.forceVectorNewtons(), SIMD3(0, -250, 0))
        load.changeDirection(to: .faceAngle)
        load.faceAngle = FEMFaceAngle(elevationDegrees: 45, turnDegrees: 10)
        let before = load.forceVectorNewtons()
        load.changeDirection(to: .components)
        assertEqual(load.forceVectorNewtons(), SIMD3(before.0, before.1, before.2))
    }

    func testDirectionsSurviveSavingAndOldFilesLoad() throws {
        var load = FEMSurfaceLoad(region: region(SIMD3(0, 0, 1)))
        load.changeDirection(to: .components)
        load.components = SIMD3(1, 2, 3)
        load.faceAngle = FEMFaceAngle(elevationDegrees: 12, turnDegrees: -40)
        XCTAssertEqual(try JSONDecoder().decode(FEMSurfaceLoad.self, from: JSONEncoder().encode(load)), load)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(FEMSurfaceLoad(region: region(SIMD3(0, 0, 1))))) as? [String: Any])
        old.removeValue(forKey: "worldDirection")
        old.removeValue(forKey: "faceAngle")
        let decoded = try JSONDecoder().decode(FEMSurfaceLoad.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertNil(decoded.worldDirection)
        XCTAssertNil(decoded.faceAngle)
    }
}
