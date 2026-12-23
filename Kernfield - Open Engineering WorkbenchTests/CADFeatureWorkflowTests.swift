import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

/// Face-based features, workplanes on faces and sketch dimensions for circles.
final class CADFeatureWorkflowTests: XCTestCase {
    private func volume(_ body: CADBRepPreview.Body) -> Double {
        var total = 0.0
        for i in stride(from: 0, to: body.positions.count, by: 3) {
            let a = SIMD3<Double>(body.positions[i]), b = SIMD3<Double>(body.positions[i + 1]), c = SIMD3<Double>(body.positions[i + 2])
            total += simd_dot(a, simd_cross(b, c)) / 6
        }
        return total
    }

    private func preview(_ features: [CADFeature]) throws -> CADBRepPreview {
        var document = CADPartDocument.standard
        document.features = features
        return try OpenCASCADEBRepService.evaluatePreview(document: document)
    }

    private func topFace(of box: CADFeature) throws -> CADBRepPreview.Face {
        try XCTUnwrap(try preview([box]).faces.first { $0.isPlanar && $0.normal.z > 0.99 })
    }

    func testPreviewFacesAreIdentifiedAndPlanar() throws {
        try requireGmsh()
        let faces = try preview([CADFeature.primitive(.box)]).faces
        XCTAssertEqual(faces.count, 6)
        XCTAssertTrue(faces.allSatisfy(\.isPlanar))
        let top = try XCTUnwrap(faces.first { $0.normal.z > 0.99 })
        let workplane = try XCTUnwrap(top.reference.workplane)
        XCTAssertEqual(workplane.plane, .xy)
        XCTAssertEqual(workplane.offset, 20, accuracy: 1e-6)
    }

    func testPressPullJoinsAndCuts() throws {
        try requireGmsh()
        let box = CADFeature.primitive(.box)
        let top = try topFace(of: box)
        var pull = CADFeature.primitive(.sketchExtrude)
        pull.sourceFeatureID = box.id
        pull.faceReferences = [top.reference]
        pull.parameters = ["length": 10, "operation": Double(CADExtrudeOperation.join.rawValue)]
        let joined = try preview([box, pull])
        XCTAssertEqual(joined.bodies.count, 1)
        XCTAssertEqual(volume(joined.bodies[0]), 150_000, accuracy: 1)
        pull.parameters = ["length": 5, "operation": Double(CADExtrudeOperation.cut.rawValue)]
        XCTAssertEqual(volume(try preview([box, pull]).bodies[0]), 75_000, accuracy: 1)
    }

    func testShellRemovesSelectedFace() throws {
        try requireGmsh()
        let box = CADFeature.primitive(.box)
        var shell = CADFeature.primitive(.shell)
        shell.sourceFeatureID = box.id
        shell.faceReferences = [try topFace(of: box).reference]
        shell.parameters = ["thickness": 2]
        // 100 × 50 × 20 minus the inner 96 × 46 × 18 pocket.
        XCTAssertEqual(volume(try preview([box, shell]).bodies[0]), 100_000 - 96 * 46 * 18, accuracy: 1)
    }

    func testSketchOnFaceExtrudesFromThatFace() throws {
        try requireGmsh()
        let box = CADFeature.primitive(.box)
        var circle = CADFeature(name: "c", kind: .sketchCircle, parameters: ["x": 0, "y": 0, "diameter": 20], sketchPlane: .xy)
        circle.sketchOffset = 20
        var boss = CADFeature.primitive(.sketchExtrude)
        boss.sketchPlane = .xy
        boss.sketchOffset = 20
        boss.profileSeeds = [CADPoint2D(0, 0)]
        boss.parameters = ["length": 10, "operation": Double(CADExtrudeOperation.join.rawValue)]
        let joined = try preview([box, circle, boss])
        XCTAssertEqual(joined.bodies.count, 1)
        XCTAssertEqual(Double(joined.bodies[0].positions.map(\.z).max()!), 30, accuracy: 1e-4)
        XCTAssertEqual(volume(joined.bodies[0]), 100_000 + .pi * 100 * 10, accuracy: 40)
        // The profile is found on its own workplane only.
        var document = CADPartDocument.standard
        document.features = [circle]
        XCTAssertEqual(CADSketchProfiles.regions(in: document, plane: .xy, offset: 20).count, 1)
        XCTAssertTrue(CADSketchProfiles.regions(in: document, plane: .xy).isEmpty)
    }

    func testExtrudeStartOffsetAndSymmetric() throws {
        try requireGmsh()
        let circle = CADFeature(name: "c", kind: .sketchCircle, parameters: ["x": 0, "y": 0, "diameter": 10], sketchPlane: .xy)
        var extrude = CADFeature.primitive(.sketchExtrude)
        extrude.sketchPlane = .xy
        extrude.profileSeeds = [CADPoint2D(0, 0)]
        extrude.parameters = ["length": 10, "startOffset": 5]
        let zs = try preview([circle, extrude]).bodies[0].positions.map(\.z)
        XCTAssertEqual(Double(zs.min()!), 5, accuracy: 1e-4)
        XCTAssertEqual(Double(zs.max()!), 15, accuracy: 1e-4)
        extrude.parameters = ["length": 10, "direction": Double(CADExtrudeDirection.symmetric.rawValue)]
        let symmetric = try preview([circle, extrude]).bodies[0].positions.map(\.z)
        XCTAssertEqual(Double(symmetric.min()!), -5, accuracy: 1e-4)
        XCTAssertEqual(Double(symmetric.max()!), 5, accuracy: 1e-4)
    }

    func testMirrorPlaneAndPatternDirections() throws {
        try requireGmsh()
        let box = CADFeature.primitive(.box)
        var mirror = CADFeature.primitive(.mirror)
        mirror.sourceFeatureID = box.id
        mirror.parameters = ["mirrorPlane": 2]
        let mirrored = try preview([box, mirror])
        XCTAssertEqual(Double(mirrored.bodies.flatMap(\.positions).map(\.z).min()!), -20, accuracy: 1e-4)

        var pattern = CADFeature.primitive(.pattern)
        pattern.sourceFeatureID = box.id
        pattern.parameters = ["count": 3, "spacing": 60, "direction": 2]
        let copies = try preview([box, pattern])
        XCTAssertEqual(Double(copies.bodies.flatMap(\.positions).map(\.y).max()!), 25 + 120, accuracy: 1e-4)

        var circular = CADFeature.primitive(.pattern)
        circular.sourceFeatureID = box.id
        circular.parameters = ["count": 4, "circular": 1, "axis": 3, "angle": 360]
        XCTAssertEqual(try preview([box, circular]).bodies.count, 4)
    }

    func testCircleDimensionsAndTangency() throws {
        var document = CADPartDocument.standard
        let circle = CADFeature(name: "c", kind: .sketchCircle, parameters: ["x": 0, "y": 0, "diameter": 20], sketchPlane: .xy)
        let line = CADFeature(name: "l", kind: .sketchLine, parameters: ["x1": -20, "y1": 14, "x2": 20, "y2": 13], sketchPlane: .xy)
        document.features = [circle]
        document.relations = [CADSketchRelationRecord(kind: "radius", entityIDs: [circle.id], value: 12)]
        try CADSketchRelations.solve(&document)
        XCTAssertEqual(document.features[0].parameters["diameter"]!, 24, accuracy: 1e-9)

        document.features = [circle, line]
        document.relations = [
            CADSketchRelationRecord(kind: "tangent", entityIDs: [circle.id, line.id], value: 0),
            CADSketchRelationRecord(kind: "diameter", entityIDs: [circle.id], value: 30)
        ]
        _ = try CADConstraintEngine.solve(&document, holding: [circle.id: ["x", "y"]])
        let p = document.features[1].parameters
        let a = SIMD2(p["x1"]!, p["y1"]!), b = SIMD2(p["x2"]!, p["y2"]!)
        let distance = abs((b - a).x * (0 - a.y) - (b - a).y * (0 - a.x)) / simd_length(b - a)
        XCTAssertEqual(document.features[0].parameters["diameter"]!, 30, accuracy: 1e-6)
        XCTAssertEqual(distance, 15, accuracy: 1e-6)

        let other = CADFeature(name: "b", kind: .sketchCircle, parameters: ["x": 25, "y": 3, "diameter": 10], sketchPlane: .xy)
        document.features = [circle, other]
        document.relations = [CADSketchRelationRecord(kind: "tangent", entityIDs: [circle.id, other.id], value: 0)]
        _ = try CADConstraintEngine.solve(&document, holding: [circle.id: ["x", "y"]])
        let q = document.features[1].parameters
        XCTAssertEqual(hypot(q["x"]!, q["y"]!), (document.features[0].parameters["diameter"]! + q["diameter"]!) / 2, accuracy: 1e-6)
    }

    /// A chamfer created before the chamfer types existed changes once its
    /// type is switched to distance and angle and the angle is set.
    func testDistanceAngleChamferChangesTheBody() throws {
        try requireGmsh()
        let box = CADFeature.primitive(.box)
        let edges = try preview([box]).edges
        let edge = try XCTUnwrap(edges.first { (e: CADBRepPreview.Edge) -> Bool in
            abs(e.boundingBox[2] - 20) < 0.01 && abs(e.boundingBox[5] - 20) < 0.01 && abs(e.boundingBox[1] + 25) < 0.01 && abs(e.boundingBox[4] + 25) < 0.01
        })
        var chamfer = CADFeature.primitive(.chamfer)
        chamfer.sourceFeatureID = box.id
        chamfer.edgeReferences = [edge.reference]
        chamfer.parameters = ["distance": 4]
        let equal = volume(try preview([box, chamfer]).bodies[0])
        chamfer.parameters = ["distance": 4, "chamferMode": 2, "angle": 20]
        let angled = volume(try preview([box, chamfer]).bodies[0])
        let second: Double = 4 * tan(20 * Double.pi / 180)
        XCTAssertEqual(equal, 100_000 - 0.5 * 16 * 100, accuracy: 1)
        XCTAssertEqual(angled, 100_000 - 0.5 * 4 * second * 100, accuracy: 1)
        XCTAssertGreaterThan(angled - equal, 100)
    }
}
