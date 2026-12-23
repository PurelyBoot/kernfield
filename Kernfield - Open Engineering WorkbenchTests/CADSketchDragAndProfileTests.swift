import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class CADSketchDragTests: XCTestCase {
    private func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> CADFeature {
        CADFeature(name: "Line", kind: .sketchLine, parameters: ["x1": x1, "y1": y1, "x2": x2, "y2": y2], sketchPlane: .xy)
    }

    private func p(_ f: CADFeature, _ n: String) -> SIMD2<Double> { SIMD2(f.parameters["x" + n]!, f.parameters["y" + n]!) }

    /// Three connected lines (a U shape). Dragging the middle line must move the
    /// connected endpoints in every frame, not only after the mouse is released.
    func testConnectedLinesFollowDuringDrag() {
        var doc = CADPartDocument.standard
        let a = line(0, 0, 10, 0), b = line(10, 0, 10, 10), c = line(10, 10, 0, 10)
        doc.features = [a, b, c]
        doc.relations = [
            CADSketchRelationRecord(kind: "coincident", entityIDs: [a.id, b.id], value: 0, firstPoint: 2, secondPoint: 1),
            CADSketchRelationRecord(kind: "coincident", entityIDs: [b.id, c.id], value: 0, firstPoint: 2, secondPoint: 1),
            CADSketchRelationRecord(kind: "perpendicular", entityIDs: [a.id, b.id], value: 0),
            CADSketchRelationRecord(kind: "parallel", entityIDs: [a.id, c.id], value: 0)
        ]
        let originals = [doc.features[1]]
        for step in 1...6 {
            let delta = SIMD2(Double(step), 0.4 * Double(step))
            let outcome = CADSketchDrag.update(&doc, originals: originals, endpoint: nil, delta: delta)
            XCTAssertEqual(outcome, .followed)
            // The grabbed line stays exactly under the pointer – no jump back.
            XCTAssertEqual(simd_distance(p(doc.features[1], "1"), p(originals[0], "1") + delta), 0, accuracy: 1e-6)
            XCTAssertEqual(simd_distance(p(doc.features[1], "2"), p(originals[0], "2") + delta), 0, accuracy: 1e-6)
            // Connected geometry already satisfies the relations in this frame.
            XCTAssertEqual(simd_distance(p(doc.features[0], "2"), p(doc.features[1], "1")), 0, accuracy: 1e-6)
            XCTAssertEqual(simd_distance(p(doc.features[1], "2"), p(doc.features[2], "1")), 0, accuracy: 1e-6)
            let ua = p(doc.features[0], "2") - p(doc.features[0], "1"), uc = p(doc.features[2], "2") - p(doc.features[2], "1")
            XCTAssertEqual(ua.x * uc.y - ua.y * uc.x, 0, accuracy: 1e-6)
        }
    }

    func testEndpointDragKeepsCoincidentNeighbour() {
        var doc = CADPartDocument.standard
        let a = line(0, 0, 10, 0), b = line(10, 0, 20, 5)
        doc.features = [a, b]
        doc.relations = [CADSketchRelationRecord(kind: "coincident", entityIDs: [a.id, b.id], value: 0, firstPoint: 2, secondPoint: 1)]
        let outcome = CADSketchDrag.update(&doc, originals: [doc.features[0]], endpoint: "2", delta: SIMD2(3, 4))
        XCTAssertEqual(outcome, .followed)
        XCTAssertEqual(simd_distance(p(doc.features[0], "2"), SIMD2(13, 4)), 0, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(p(doc.features[1], "1"), SIMD2(13, 4)), 0, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(p(doc.features[0], "1"), SIMD2(0, 0)), 0, accuracy: 1e-6)
    }

    /// Dragging the end of a dimensioned line keeps the length: the other end follows.
    func testDimensionedLineEndpointDragKeepsLength() {
        var doc = CADPartDocument.standard
        let a = line(0, 0, 10, 0)
        doc.features = [a]
        doc.relations = [CADSketchRelationRecord(kind: "length", entityIDs: [a.id], value: 10)]
        let outcome = CADSketchDrag.update(&doc, originals: [a], endpoint: "2", delta: SIMD2(5, 0))
        XCTAssertEqual(outcome, .followed)
        XCTAssertEqual(simd_distance(p(doc.features[0], "2"), SIMD2(15, 0)), 0, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(p(doc.features[0], "1"), p(doc.features[0], "2")), 10, accuracy: 1e-6)
    }

    /// Holding both ends of a fixed-length line at a longer distance is impossible:
    /// the drag falls back to the nearest valid state instead of breaking the dimension.
    func testImpossibleDragKeepsDimension() {
        var doc = CADPartDocument.standard
        let a = line(0, 0, 10, 0), b = line(10, 0, 10, 10)
        doc.features = [a, b]
        doc.relations = [
            CADSketchRelationRecord(kind: "length", entityIDs: [a.id], value: 10),
            CADSketchRelationRecord(kind: "coincident", entityIDs: [a.id, b.id], value: 0, firstPoint: 2, secondPoint: 1),
            CADSketchRelationRecord(kind: "positionX", entityIDs: [a.id], value: 0),
            CADSketchRelationRecord(kind: "positionY", entityIDs: [a.id], value: 0)
        ]
        let outcome = CADSketchDrag.update(&doc, originals: [doc.features[1]], endpoint: "1", delta: SIMD2(10, 0))
        XCTAssertNotEqual(outcome, .followed)
        XCTAssertEqual(simd_distance(p(doc.features[0], "1"), p(doc.features[0], "2")), 10, accuracy: 1e-5)
    }

    func testUnconstrainedDragMovesOnlyGrabbedLine() {
        var doc = CADPartDocument.standard
        doc.features = [line(0, 0, 10, 0), line(0, 5, 10, 5)]
        let other = doc.features[1]
        XCTAssertEqual(CADSketchDrag.update(&doc, originals: [doc.features[0]], endpoint: nil, delta: SIMD2(2, 2)), .followed)
        XCTAssertEqual(doc.features[0].parameters["x1"]!, 2, accuracy: 1e-12)
        XCTAssertEqual(doc.features[1], other)
    }
}

final class CADSketchProfileTests: XCTestCase {
    private func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> CADFeature {
        CADFeature(name: "l", kind: .sketchLine, parameters: ["x1": x1, "y1": y1, "x2": x2, "y2": y2], sketchPlane: .xy)
    }
    private func rect(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> CADFeature {
        CADFeature(name: "r", kind: .sketchRectangle, parameters: ["x": x, "y": y, "width": w, "height": h, "angle": 0], sketchPlane: .xy)
    }
    private func circle(_ x: Double, _ y: Double, _ d: Double) -> CADFeature {
        CADFeature(name: "c", kind: .sketchCircle, parameters: ["x": x, "y": y, "diameter": d], sketchPlane: .xy)
    }
    private func areas(_ features: [CADFeature]) -> [Double] {
        CADSketchProfiles.regions(of: features, plane: .xy).map(\.area).sorted()
    }

    func testClosedLoopOfLinesIsOneProfile() {
        let result = areas([line(0, 0, 10, 0), line(10, 0, 10, 10), line(10, 10, 0, 10), line(0, 10, 0, 0)])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0], 100, accuracy: 1e-9)
    }

    func testOpenPolylineHasNoProfile() {
        XCTAssertTrue(areas([line(0, 0, 10, 0), line(10, 0, 10, 10)]).isEmpty)
    }

    func testOverlappingRectanglesSplitIntoThreeProfiles() {
        let result = areas([rect(0, 0, 20, 10), rect(10, 0, 20, 10)])
        XCTAssertEqual(result.count, 3)
        result.forEach { XCTAssertEqual($0, 100, accuracy: 1e-9) }
    }

    func testCrossingDiagonalsSplitSquareIntoFour() {
        let result = areas([rect(0, 0, 20, 20), line(-10, -10, 10, 10), line(-10, 10, 10, -10)])
        XCTAssertEqual(result.count, 4)
        result.forEach { XCTAssertEqual($0, 100, accuracy: 1e-9) }
    }

    func testCircleCrossingRectangleEdge() {
        let result = areas([rect(0, 0, 20, 20), circle(10, 0, 10)])
        XCTAssertEqual(result.count, 3)
        XCTAssertEqual(result[0], .pi * 25 / 2, accuracy: 1e-6)
        XCTAssertEqual(result[1], .pi * 25 / 2, accuracy: 1e-6)
        XCTAssertEqual(result[2], 400 - .pi * 25 / 2, accuracy: 1e-6)
    }

    func testNestedCircleBecomesHole() {
        let regions = CADSketchProfiles.regions(of: [rect(0, 0, 40, 40), circle(0, 0, 10)], plane: .xy)
        XCTAssertEqual(regions.count, 2)
        let ring = regions.max { $0.area < $1.area }!
        XCTAssertEqual(ring.holes.count, 1)
        XCTAssertEqual(ring.area, 1600 - .pi * 25, accuracy: 1e-6)
        XCTAssertFalse(ring.contains(SIMD2(0, 0)))
        XCTAssertTrue(ring.contains(SIMD2(15, 15)))
        XCTAssertTrue(ring.contains(ring.labelPoint))
    }

    func testDanglingLineDoesNotBreakProfile() {
        // Starts inside the rectangle and leaves it: no closed split, one profile.
        let result = areas([rect(0, 0, 20, 20), line(0, 0, 30, 0)])
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result[0], 400, accuracy: 1e-9)
        // A line across the whole rectangle splits it into two profiles.
        let split = areas([rect(0, 0, 20, 20), line(-15, 0, 15, 0)])
        XCTAssertEqual(split.count, 2)
        split.forEach { XCTAssertEqual($0, 200, accuracy: 1e-9) }
    }

    func testRegionLookupBySeedSurvivesResize() {
        var doc = CADPartDocument.standard
        doc.features = [rect(0, 0, 40, 40), circle(0, 0, 10)]
        let seed = CADPoint2D(15, 15)
        XCTAssertEqual(CADSketchProfiles.region(containing: seed, in: doc, plane: .xy)?.holes.count, 1)
        doc.features[0].parameters["width"] = 60
        let region = CADSketchProfiles.region(containing: seed, in: doc, plane: .xy)
        XCTAssertEqual(region?.area ?? 0, 2400 - .pi * 25, accuracy: 1e-6)
    }

    func testFeatureWithProfileSeedsRoundTrips() throws {
        var feature = CADFeature.primitive(.sketchExtrude)
        feature.profileSeeds = [CADPoint2D(1, 2)]
        feature.edgeReferences = [CADEdgeReference(boundingBox: [0, 0, 0, 1, 0, 0], midpoint: [0.5, 0, 0])]
        let decoded = try JSONDecoder().decode(CADFeature.self, from: JSONEncoder().encode(feature))
        XCTAssertEqual(decoded, feature)
        // Documents written before these fields existed still decode.
        var legacy = try JSONSerialization.jsonObject(with: JSONEncoder().encode(CADFeature.primitive(.box))) as! [String: Any]
        legacy.removeValue(forKey: "profileSeeds")
        let old = try JSONDecoder().decode(CADFeature.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(old.profileSeeds)
    }
}

/// Uses the local Gmsh/OpenCASCADE bridge like the other B-rep tests.
final class CADBRepPreviewTests: XCTestCase {
    private func volume(_ body: CADBRepPreview.Body) -> Double {
        var total = 0.0
        for i in stride(from: 0, to: body.positions.count, by: 3) {
            let a = SIMD3<Double>(body.positions[i])
            let b = SIMD3<Double>(body.positions[i + 1])
            let c = SIMD3<Double>(body.positions[i + 2])
            total += simd_dot(a, simd_cross(b, c)) / 6
        }
        return total
    }

    private func preview(_ features: [CADFeature]) throws -> CADBRepPreview {
        var document = CADPartDocument.standard
        document.features = features
        return try OpenCASCADEBRepService.evaluatePreview(document: document)
    }

    func testPreviewMapsBodiesAndEdgesToFeatures() throws {
        try requireGmsh()
        let box = CADFeature.primitive(.box)
        let result = try preview([box])
        XCTAssertEqual(result.bodies.count, 1)
        XCTAssertEqual(result.bodies[0].featureID, box.id)
        XCTAssertEqual(volume(result.bodies[0]), 100 * 50 * 20, accuracy: 1)
        XCTAssertEqual(result.edges.count, 12)
        XCTAssertTrue(result.edges.allSatisfy { $0.bodyFeatureID == box.id })
    }

    private func topLongEdge(_ result: CADBRepPreview) -> CADBRepPreview.Edge {
        result.edges.first { abs($0.boundingBox[2] - 20) < 0.01 && abs($0.boundingBox[5] - 20) < 0.01 && $0.boundingBox[3] - $0.boundingBox[0] > 50 }!
    }

    func testFilletOnSelectedEdgeIsRecomputed() throws {
        try requireGmsh()
        let box = CADFeature.primitive(.box)
        let edge = topLongEdge(try preview([box]))
        var fillet = CADFeature.primitive(.fillet)
        fillet.sourceFeatureID = box.id
        fillet.parameters["radius"] = 5
        fillet.edgeReferences = [edge.reference]
        let result = try preview([box, fillet])
        XCTAssertEqual(result.bodies.count, 1)
        XCTAssertEqual(result.bodies[0].featureID, fillet.id)
        // A 100 mm edge loses (r² − πr²/4) of cross-section.
        XCTAssertEqual(volume(result.bodies[0]), 100_000 - 100 * (25 - .pi * 25 / 4), accuracy: 40)
        XCTAssertEqual(result.edges.count, 15)
    }

    func testChamferOnSelectedEdgeIsRecomputed() throws {
        try requireGmsh()
        let box = CADFeature.primitive(.box)
        let edge = topLongEdge(try preview([box]))
        var chamfer = CADFeature.primitive(.chamfer)
        chamfer.sourceFeatureID = box.id
        chamfer.parameters["distance"] = 4
        chamfer.edgeReferences = [edge.reference]
        let result = try preview([box, chamfer])
        XCTAssertEqual(volume(result.bodies[0]), 100_000 - 100 * 8, accuracy: 1)
    }

    func testFilletFollowsModerateParameterChange() throws {
        try requireGmsh()
        var box = CADFeature.primitive(.box)
        let edge = topLongEdge(try preview([box]))
        var fillet = CADFeature.primitive(.fillet)
        fillet.sourceFeatureID = box.id
        fillet.parameters["radius"] = 3
        fillet.edgeReferences = [edge.reference]
        box.parameters["length"] = 110
        let result = try preview([box, fillet])
        XCTAssertEqual(result.edges.count, 15)
    }

    func testMissingEdgesGiveReadableError() throws {
        try requireGmsh()
        let box = CADFeature.primitive(.box)
        var fillet = CADFeature.primitive(.fillet)
        fillet.sourceFeatureID = box.id
        fillet.edgeReferences = [CADEdgeReference(boundingBox: [500, 500, 500, 600, 500, 500], midpoint: [550, 500, 500])]
        XCTAssertThrowsError(try preview([box, fillet])) { error in
            XCTAssertTrue(error.localizedDescription.contains(L("no longer exist")))
        }
    }

    private func sketchRect(_ w: Double, _ h: Double) -> CADFeature {
        CADFeature(name: "r", kind: .sketchRectangle, parameters: ["x": 0, "y": 0, "width": w, "height": h, "angle": 0], sketchPlane: .xy)
    }
    private func sketchCircle(_ d: Double) -> CADFeature {
        CADFeature(name: "c", kind: .sketchCircle, parameters: ["x": 0, "y": 0, "diameter": d], sketchPlane: .xy)
    }

    func testExtrudeSelectedRingProfile() throws {
        try requireGmsh()
        var extrude = CADFeature.primitive(.sketchExtrude)
        extrude.sketchPlane = .xy
        extrude.profileSeeds = [CADPoint2D(15, 15)]
        extrude.parameters = ["length": 10]
        let result = try preview([sketchRect(40, 40), sketchCircle(20), extrude])
        XCTAssertEqual(result.bodies.count, 1)
        XCTAssertEqual(result.bodies[0].featureID, extrude.id)
        XCTAssertEqual(volume(result.bodies[0]), (1600 - .pi * 100) * 10, accuracy: 60)
    }

    func testExtrudeSeveralProfilesBecomesOneBody() throws {
        try requireGmsh()
        var extrude = CADFeature.primitive(.sketchExtrude)
        extrude.sketchPlane = .xy
        extrude.profileSeeds = [CADPoint2D(15, 15), CADPoint2D(0, 0)]
        extrude.parameters = ["length": 10]
        let result = try preview([sketchRect(40, 40), sketchCircle(20), extrude])
        XCTAssertEqual(result.bodies.count, 1)
        XCTAssertEqual(volume(result.bodies[0]), 16_000, accuracy: 1)
    }

    func testCutExtrudeRemovesMaterialFromBody() throws {
        try requireGmsh()
        let box = CADFeature.primitive(.box)
        var cut = CADFeature.primitive(.sketchExtrude)
        cut.sketchPlane = .xy
        cut.profileSeeds = [CADPoint2D(0, 0)]
        cut.parameters = ["length": 30, "operation": Double(CADExtrudeOperation.cut.rawValue)]
        let result = try preview([box, sketchCircle(20), cut])
        XCTAssertEqual(result.bodies.count, 1)
        XCTAssertEqual(result.bodies[0].featureID, cut.id)
        XCTAssertEqual(volume(result.bodies[0]), 100_000 - .pi * 100 * 20, accuracy: 80)
    }

    func testRegionExtrudeExportsSTEP() throws {
        try requireGmsh()
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldRegion-\(UUID().uuidString).kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        var extrude = CADFeature.primitive(.sketchExtrude)
        extrude.sketchPlane = .xz
        extrude.profileSeeds = [CADPoint2D(15, 15)]
        extrude.parameters = ["length": 10, "direction": 0]
        var rect = sketchRect(40, 40); rect.sketchPlane = .xz
        var circle = sketchCircle(20); circle.sketchPlane = .xz
        var document = CADPartDocument.standard
        document.name = "RegionExport"
        document.features = [rect, circle, extrude]
        let output = try OpenCASCADEBRepService.evaluate(document: document, projectBundleURL: bundle)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.stepURL.path))
        // Symmetric on the XZ plane: ±5 mm around y = 0.
        XCTAssertEqual(output.boundingBox.minY, -5, accuracy: 0.05)
        XCTAssertEqual(output.boundingBox.maxY, 5, accuracy: 0.05)
    }
}

final class CADViewCubeTests: XCTestCase {
    func testClicksSnapToFacesEdgesAndCorners() {
        XCTAssertEqual(CADViewCubeView.snappedDirection(SIMD3(0.1, -0.8, 0.05)), SIMD3(0, -1, 0))
        XCTAssertEqual(CADViewCubeView.snappedDirection(SIMD3(0.8, -0.79, 0.1)), SIMD3(1, -1, 0))
        XCTAssertEqual(CADViewCubeView.snappedDirection(SIMD3(0.8, -0.8, 0.79)), SIMD3(1, -1, 1))
    }

    func testTopAndBottomViewsKeepYUp() {
        XCTAssertEqual(CADViewCubeView.upVector(for: SIMD3(0, 0, 1)), SIMD3(0, 1, 0))
        XCTAssertEqual(CADViewCubeView.upVector(for: SIMD3(0, 0, -1)), SIMD3(0, 1, 0))
        XCTAssertEqual(CADViewCubeView.upVector(for: SIMD3(1, -1, 1)), SIMD3(0, 0, 1))
    }
}

final class CADCrossShapeConstraintTests: XCTestCase {
    private func rect() -> CADFeature {
        CADFeature(name: "r", kind: .sketchRectangle, parameters: ["x": 30, "y": 15, "width": 60, "height": 30, "angle": 0], sketchPlane: .xy)
    }
    private func line(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double) -> CADFeature {
        CADFeature(name: "l", kind: .sketchLine, parameters: ["x1": x1, "y1": y1, "x2": x2, "y2": y2], sketchPlane: .xy)
    }
    private func end(_ f: CADFeature, _ n: String) -> SIMD2<Double> { SIMD2(f.parameters["x" + n]!, f.parameters["y" + n]!) }

    /// The case from the screenshot: a slanted line ending near the rectangle's top-right corner.
    func testLineEndCoincidentWithRectangleCornerAndFollowsDrag() throws {
        var doc = CADPartDocument.standard
        let r = rect(), l = line(45, 60, 58, 33)
        doc.features = [r, l]
        let pair = try XCTUnwrap(CADSketchPoints.nearestPair(r, l))
        XCTAssertEqual(pair.0, 3)  // top-right corner
        XCTAssertEqual(pair.1, 2)
        doc.relations = [CADSketchRelationRecord(kind: "coincident", entityIDs: [r.id, l.id], value: 0, firstPoint: pair.0, secondPoint: pair.1)]
        _ = try CADConstraintEngine.solve(&doc, holding: [r.id: ["x", "y"]])
        XCTAssertEqual(simd_distance(end(doc.features[1], "2"), SIMD2(60, 30)), 0, accuracy: 1e-6)
        XCTAssertEqual(doc.features[0].parameters["width"]!, 60, accuracy: 1e-6)

        XCTAssertEqual(CADSketchDrag.update(&doc, originals: [doc.features[0]], endpoint: nil, delta: SIMD2(10, 5)), .followed)
        XCTAssertEqual(simd_distance(end(doc.features[1], "2"), SIMD2(70, 35)), 0, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(end(doc.features[1], "1"), SIMD2(45, 60)), 0, accuracy: 1e-6)
        XCTAssertEqual(doc.features[0].parameters["height"]!, 30, accuracy: 1e-6)
    }

    func testLineStartOnMidpointOfAnotherLine() throws {
        var doc = CADPartDocument.standard
        let a = line(0, 0, 20, 0), b = line(9, 2, 9, 20)
        doc.features = [a, b]
        doc.relations = [CADSketchRelationRecord(kind: "coincident", entityIDs: [a.id, b.id], value: 0, firstPoint: 3, secondPoint: 1)]
        _ = try CADConstraintEngine.solve(&doc, holding: [a.id: ["x1", "y1", "x2", "y2"]])
        XCTAssertEqual(simd_distance(end(doc.features[1], "1"), SIMD2(10, 0)), 0, accuracy: 1e-6)
    }

    func testLineEndOnCircleCentreKeepsDiameter() throws {
        var doc = CADPartDocument.standard
        let c = CADFeature(name: "c", kind: .sketchCircle, parameters: ["x": 5, "y": 5, "diameter": 8], sketchPlane: .xy)
        let l = line(-10, -10, 4, 4)
        doc.features = [c, l]
        doc.relations = [CADSketchRelationRecord(kind: "coincident", entityIDs: [c.id, l.id], value: 0, firstPoint: 1, secondPoint: 2)]
        _ = try CADConstraintEngine.solve(&doc, holding: [c.id: ["x", "y"]])
        XCTAssertEqual(simd_distance(end(doc.features[1], "2"), SIMD2(5, 5)), 0, accuracy: 1e-6)
        XCTAssertEqual(doc.features[0].parameters["diameter"]!, 8, accuracy: 1e-6)
    }

    func testSecondLineEndCanBeFixedAtOrigin() throws {
        var doc = CADPartDocument.standard
        let l = line(10, 10, 0.4, -0.3)
        doc.features = [l]
        doc.relations = [
            CADSketchRelationRecord(kind: "positionX", entityIDs: [l.id], value: 0, firstPoint: 2),
            CADSketchRelationRecord(kind: "positionY", entityIDs: [l.id], value: 0, firstPoint: 2)
        ]
        _ = try CADConstraintEngine.solve(&doc)
        XCTAssertEqual(simd_distance(end(doc.features[0], "2"), .zero), 0, accuracy: 1e-6)
    }

    func testRectangleDimensionsSurviveGeneralModel() throws {
        var doc = CADPartDocument.standard
        let r = rect(), l = line(45, 60, 58, 33)
        doc.features = [r, l]
        doc.relations = [
            CADSketchRelationRecord(kind: "coincident", entityIDs: [r.id, l.id], value: 0, firstPoint: 3, secondPoint: 2),
            CADSketchRelationRecord(kind: "rectangleWidth", entityIDs: [r.id], value: 60),
            CADSketchRelationRecord(kind: "rectangleHeight", entityIDs: [r.id], value: 30),
            CADSketchRelationRecord(kind: "positionX", entityIDs: [r.id], value: 30),
            CADSketchRelationRecord(kind: "positionY", entityIDs: [r.id], value: 15)
        ]
        // Pull the free line end: the fully dimensioned rectangle must stay put.
        XCTAssertNotEqual(CADSketchDrag.update(&doc, originals: [doc.features[1]], endpoint: "2", delta: SIMD2(8, 8)), .rejected)
        XCTAssertEqual(doc.features[0].parameters["x"]!, 30, accuracy: 1e-6)
        XCTAssertEqual(doc.features[0].parameters["width"]!, 60, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(end(doc.features[1], "2"), SIMD2(60, 30)), 0, accuracy: 1e-6)
    }
}

final class CADChamferModeTests: XCTestCase {
    func testChamferDistancesPerMode() throws {
        XCTAssertEqual(try CADChamferGeometry.distances(["distance": 2]).second, 2)
        let two = try CADChamferGeometry.distances(["chamferMode": 1, "distance": 2, "distance2": 6])
        XCTAssertEqual(two.first, 2); XCTAssertEqual(two.second, 6)
        let flipped = try CADChamferGeometry.distances(["chamferMode": 1, "distance": 2, "distance2": 6, "flip": 1])
        XCTAssertEqual(flipped.first, 6); XCTAssertEqual(flipped.second, 2)
        let angled = try CADChamferGeometry.distances(["chamferMode": 2, "distance": 4, "angle": 30])
        XCTAssertEqual(angled.second, 4 * tan(.pi / 6), accuracy: 1e-12)
        XCTAssertThrowsError(try CADChamferGeometry.distances(["chamferMode": 2, "distance": 4, "angle": 90]))
    }

    /// Box edge between the top face (z = 20) and the front face (y = −25).
    func testAsymmetricChamferIsRecomputedAndFlips() throws {
        try requireGmsh()
        let box = CADFeature.primitive(.box)
        var document = CADPartDocument.standard
        document.features = [box]
        let edges = try OpenCASCADEBRepService.evaluatePreview(document: document).edges
        let edge = try XCTUnwrap(edges.first { (e: CADBRepPreview.Edge) -> Bool in
            let box = e.boundingBox
            let onTop = abs(box[2] - 20) < 0.01 && abs(box[5] - 20) < 0.01
            let onFront = abs(box[1] + 25) < 0.01 && abs(box[4] + 25) < 0.01
            return onTop && onFront
        })
        func legs(_ parameters: [String: Double]) throws -> (onTop: Double, onFront: Double, volume: Double) {
            var chamfer = CADFeature.primitive(.chamfer)
            chamfer.sourceFeatureID = box.id
            chamfer.parameters = parameters
            chamfer.edgeReferences = [edge.reference]
            document.features = [box, chamfer]
            let body = try OpenCASCADEBRepService.evaluatePreview(document: document).bodies[0]
            var volume = 0.0
            for i in stride(from: 0, to: body.positions.count, by: 3) {
                let a = SIMD3<Double>(body.positions[i])
                let b = SIMD3<Double>(body.positions[i + 1])
                let c = SIMD3<Double>(body.positions[i + 2])
                volume += simd_dot(a, simd_cross(b, c)) / 6
            }
            let topMinY = body.positions.filter { abs($0.z - 20) < 1e-4 }.map(\.y).min()!
            let frontMaxZ = body.positions.filter { abs($0.y + 25) < 1e-4 }.map(\.z).max()!
            return (Double(topMinY) + 25, 20 - Double(frontMaxZ), volume)
        }
        let two = try legs(["chamferMode": 1, "distance": 2, "distance2": 6])
        let flipped = try legs(["chamferMode": 1, "distance": 2, "distance2": 6, "flip": 1])
        XCTAssertEqual(two.volume, 99_400, accuracy: 1)
        XCTAssertEqual(Set([two.onTop.rounded(), two.onFront.rounded()]), [2, 6])
        XCTAssertEqual(flipped.onTop, two.onFront, accuracy: 1e-3)
        XCTAssertEqual(flipped.onFront, two.onTop, accuracy: 1e-3)
        let angled = try legs(["chamferMode": 2, "distance": 4, "angle": 30])
        let second: Double = 4 * tan(Double.pi / 6)
        let removed: Double = 0.5 * 4 * second * 100
        XCTAssertEqual(angled.volume, 100_000 - removed, accuracy: 1)
    }
}

/// A full revolve leaves its profile face inside the solid; it must not end up
/// in the exported STL, where it creates open edges and breaks meshing (CFD).
final class CADRevolveExportTests: XCTestCase {
    private func openEdgeCount(_ mesh: STLMesh) -> Int {
        func key(_ index: UInt32) -> String {
            let base = Int(index) * 3
            return String(format: "%.4f,%.4f,%.4f", mesh.vertices[base], mesh.vertices[base + 1], mesh.vertices[base + 2])
        }
        var uses: [String: Int] = [:]
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            for k in 0..<3 {
                let a = key(mesh.indices[t + k]), b = key(mesh.indices[t + (k + 1) % 3])
                uses[a < b ? a + "|" + b : b + "|" + a, default: 0] += 1
            }
        }
        return uses.values.filter { $0 != 2 }.count
    }

    func testRevolvedProfilesExportAsClosedSolids() throws {
        try requireGmsh()
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldRevolveClosed-\(UUID().uuidString).kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let profile = CADFeature(name: "r", kind: .sketchRectangle, parameters: ["x": 25, "y": 0, "width": 10, "height": 10, "angle": 0], sketchPlane: .xz)
        let axis = CADFeature(name: "a", kind: .sketchLine, parameters: ["x1": 0, "y1": -10, "x2": 0, "y2": 10], sketchPlane: .xz)

        var region = CADFeature.primitive(.revolve)
        region.sketchPlane = .xz
        region.profileSeeds = [CADPoint2D(25, 0)]
        region.parameters = ["angle": 360, "axis": 3, "operation": 0]
        var legacy = CADFeature.primitive(.revolve)
        legacy.profileFeatureID = profile.id
        legacy.supportFeatureID = axis.id
        legacy.parameters = ["angle": 360]
        var half = region
        half.parameters["angle"] = 180

        for (name, features) in [("Region", [profile, region]), ("Legacy", [profile, axis, legacy]), ("Half", [profile, half])] {
            var document = CADPartDocument.standard
            document.name = "Revolve\(name)"
            document.features = features
            let output = try OpenCASCADEBRepService.evaluate(document: document, projectBundleURL: bundle)
            let mesh = try STLAnalyzer().parseSTL(at: output.stlURL.path)
            XCTAssertGreaterThan(mesh.triangleCount, 0, name)
            XCTAssertEqual(openEdgeCount(mesh), 0, "\(name) revolve exported open edges")
        }
    }
}
