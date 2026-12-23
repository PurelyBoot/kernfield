//
//  CADReferenceCaseTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  CAD studio reference cases (docs/VALIDATION.md): solids built through the
//  OpenCASCADE bridge compared with closed-form volumes. Volumes come from the
//  tessellated preview, so curved faces carry a small faceting error.
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class CADReferenceCaseTests: XCTestCase {
    private func volume(_ body: CADBRepPreview.Body) -> Double {
        var total = 0.0
        for i in stride(from: 0, to: body.positions.count, by: 3) {
            let a = SIMD3<Double>(body.positions[i]), b = SIMD3<Double>(body.positions[i + 1]), c = SIMD3<Double>(body.positions[i + 2])
            total += simd_dot(a, simd_cross(b, c)) / 6
        }
        return total
    }

    private func volume(of features: [CADFeature]) throws -> Double {
        var document = CADPartDocument.standard
        document.features = features
        let preview = try OpenCASCADEBRepService.evaluatePreview(document: document)
        XCTAssertEqual(preview.bodies.count, 1)
        return try volume(XCTUnwrap(preview.bodies.last))
    }

    private func assertRelative(_ value: Double, _ expected: Double, _ tolerance: Double, _ name: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertLessThanOrEqual(abs(value - expected) / expected, tolerance,
                                 "\(name): \(value), expected \(expected) ±\(tolerance * 100) %", file: file, line: line)
    }

    /// Ring profile 40 × 40 mm square minus Ø 20 mm, extruded 10 mm: V = (a² − πd²/4)·h. Tolerance 0.5 %.
    func testExtrudedRingVolume() throws {
        try requireGmsh()
        let square = CADFeature(name: "r", kind: .sketchRectangle, parameters: ["x": 0, "y": 0, "width": 40, "height": 40, "angle": 0], sketchPlane: .xy)
        let hole = CADFeature(name: "c", kind: .sketchCircle, parameters: ["x": 0, "y": 0, "diameter": 20], sketchPlane: .xy)
        var extrude = CADFeature.primitive(.sketchExtrude)
        extrude.sketchPlane = .xy
        extrude.profileSeeds = [CADPoint2D(15, 15)]
        extrude.parameters = ["length": 10]
        assertRelative(try volume(of: [square, hole, extrude]), (1600 - .pi * 100) * 10, 0.005, "extruded ring")
    }

    /// 10 × 10 mm square at radius 20…30 mm revolved 360° and 180°: Pappus, V = θ·r̄·A. Tolerance 1 %.
    func testRevolvedRingFollowsPappus() throws {
        try requireGmsh()
        let profile = CADFeature(name: "r", kind: .sketchRectangle, parameters: ["x": 25, "y": 0, "width": 10, "height": 10, "angle": 0], sketchPlane: .xz)
        for angle in [360.0, 180.0] {
            var revolve = CADFeature.primitive(.revolve)
            revolve.sketchPlane = .xz
            revolve.profileSeeds = [CADPoint2D(25, 0)]
            revolve.parameters = ["angle": angle, "axis": 3, "operation": 0]
            assertRelative(try volume(of: [profile, revolve]), angle * .pi / 180 * 25 * 100, 0.01, "revolve \(angle)°")
        }
    }

    private func topLongEdge(_ box: CADFeature) throws -> CADEdgeReference {
        var document = CADPartDocument.standard
        document.features = [box]
        let preview = try OpenCASCADEBRepService.evaluatePreview(document: document)
        let edge = preview.edges.first {
            abs($0.boundingBox[2] - 20) < 0.01 && abs($0.boundingBox[5] - 20) < 0.01 && $0.boundingBox[3] - $0.boundingBox[0] > 50
        }
        return try XCTUnwrap(edge).reference
    }

    /// Fillet r = 5 mm on a 100 mm edge removes (1 − π/4)·r²·L. Tolerance 5 % of the removed volume (faceting of the preview: +3 %).
    func testFilletRemovesCircularSpandrel() throws {
        try requireGmsh()
        let box = CADFeature.primitive(.box)
        var fillet = CADFeature.primitive(.fillet)
        fillet.sourceFeatureID = box.id
        fillet.parameters["radius"] = 5
        fillet.edgeReferences = [try topLongEdge(box)]
        let removed = 100 * 50 * 20 - (try volume(of: [box, fillet]))
        assertRelative(removed, (1 - .pi / 4) * 25 * 100, 0.05, "fillet")
    }

    /// Two-distance chamfer 4 × 6 mm on a 100 mm edge removes ½·d₁·d₂·L. Tolerance 0.5 %.
    func testTwoDistanceChamferRemovesTriangularPrism() throws {
        try requireGmsh()
        let box = CADFeature.primitive(.box)
        var chamfer = CADFeature.primitive(.chamfer)
        chamfer.sourceFeatureID = box.id
        chamfer.parameters["chamferMode"] = Double(CADChamferMode.twoDistances.rawValue)
        chamfer.parameters["distance"] = 4
        chamfer.parameters["distance2"] = 6
        chamfer.edgeReferences = [try topLongEdge(box)]
        let removed = 100 * 50 * 20 - (try volume(of: [box, chamfer]))
        assertRelative(removed, 0.5 * 4 * 6 * 100, 0.005, "chamfer")
    }
}
