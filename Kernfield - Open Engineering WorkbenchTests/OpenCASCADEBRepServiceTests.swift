import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class OpenCASCADEBRepServiceTests: XCTestCase {
    func testBuildsSTEPAndSTLFromBox() throws {
        try requireGmsh()
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldOCC-\(UUID().uuidString).kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }

        var document = CADPartDocument.standard
        document.name = "BRepBox"
        document.features = [CADFeature.primitive(.box)]
        let output = try OpenCASCADEBRepService.evaluate(document: document, projectBundleURL: bundle)

        XCTAssertTrue(FileManager.default.fileExists(atPath: output.stepURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.stlURL.path))
        XCTAssertGreaterThan(output.triangleCount, 0)
        XCTAssertGreaterThan(output.boundingBox.length, 0)
    }

    func testBuildsSTEPAndSTLFromLinearPattern() throws {
        try requireGmsh()
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldOCCPattern-\(UUID().uuidString).kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }

        var box = CADFeature.primitive(.box)
        box.parameters["length"] = 12
        var pattern = CADFeature.primitive(.pattern)
        pattern.sourceFeatureID = box.id
        pattern.parameters = ["count": 3, "spacing": 20]
        var document = CADPartDocument.standard
        document.name = "BRepPattern"
        document.features = [box, pattern]

        let output = try OpenCASCADEBRepService.evaluate(document: document, projectBundleURL: bundle)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.stepURL.path))
        XCTAssertGreaterThan(output.triangleCount, 0)
        XCTAssertGreaterThan(output.boundingBox.length, 45)
    }

    func testBuildsSTEPAndSTLFromRevolve() throws {
        try requireGmsh()
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldOCCRevolve-\(UUID().uuidString).kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }

        var profile = CADFeature.primitive(.sketchCircle)
        profile.parameters = ["x": 30, "y": 0, "diameter": 10]
        var revolve = CADFeature.primitive(.revolve)
        revolve.profileFeatureID = profile.id
        var document = CADPartDocument.standard
        document.name = "BRepRevolve"
        document.features = [profile, revolve]

        let output = try OpenCASCADEBRepService.evaluate(document: document, projectBundleURL: bundle)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.stepURL.path))
        XCTAssertGreaterThan(output.triangleCount, 0)
    }

    func testPartialRectangleRevolveAroundSketchAxis() throws {
        try requireGmsh()
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldPartialRevolve-\(UUID().uuidString).kernfield", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        var profile = CADFeature.primitive(.sketchRectangle)
        profile.parameters = ["x": 30, "y": 0, "width": 10, "height": 8]
        var axis = CADFeature.primitive(.sketchLine)
        axis.parameters = ["x1": 0, "y1": -10, "x2": 0, "y2": 10]
        var revolve = CADFeature.primitive(.revolve)
        revolve.profileFeatureID = profile.id
        revolve.supportFeatureID = axis.id
        revolve.parameters["angle"] = 180
        var document = CADPartDocument.standard
        document.features = [profile, axis, revolve]

        let output = try OpenCASCADEBRepService.evaluate(document: document, projectBundleURL: bundle)
        XCTAssertGreaterThan(output.triangleCount, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.stepURL.path))
    }

    func testRevolveWithSplitStraightEdgeOnAxis() throws {
        try requireGmsh()
        // The vertical axis is split at y=0 by the sketch. OCC rejects that
        // intermediate vertex during a 270° revolve unless it is simplified.
        let segments: [(Double, Double, Double, Double)] = [
            (0, -100, 0, 0), (0, 0, 0, 100),
            (0, -100, -25, -100), (-25, -100, -10, 25),
            (-10, 25, 0, 25), (0, 100, -15, 100),
            (-15, 100, -10, 25)
        ]
        var document = CADPartDocument.standard
        var body = CADFeature.primitive(.box)
        body.parameters = ["length": 80, "width": 200, "height": 60, "x": 0, "y": 0, "z": 0]
        document.features = [body] + segments.map { x1, y1, x2, y2 in
            var line = CADFeature.primitive(.sketchLine)
            line.parameters = ["x1": x1, "y1": y1, "x2": x2, "y2": y2]
            return line
        }
        var revolve = CADFeature.primitive(.revolve)
        revolve.sketchPlane = .xy
        revolve.profileSeeds = [CADPoint2D(-11.75, -87.5), CADPoint2D(-7.25, 92.5)]
        revolve.parameters = ["angle": 270, "axis": 2, "operation": Double(CADExtrudeOperation.cut.rawValue)]
        document.features.append(revolve)

        let preview = try OpenCASCADEBRepService.evaluatePreview(document: document)
        XCTAssertFalse(preview.bodies.flatMap(\.positions).isEmpty)
    }

    func testFilletAndChamferProduceBReps() throws {
        try requireGmsh()
        for kind in [CADFeatureKind.fillet, .chamfer] {
            let bundle = FileManager.default.temporaryDirectory
                .appendingPathComponent("KernfieldEdge-\(UUID().uuidString).kernfield", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: bundle) }
            var box = CADFeature.primitive(.box)
            box.parameters = ["length": 20, "width": 20, "height": 20]
            var edge = CADFeature.primitive(kind)
            edge.sourceFeatureID = box.id
            edge.parameters["edgeIndex"] = 0
            edge.parameters[kind == .fillet ? "radius" : "distance"] = 1
            var document = CADPartDocument.standard
            document.features = [box, edge]

            let output = try OpenCASCADEBRepService.evaluate(document: document, projectBundleURL: bundle)
            XCTAssertGreaterThan(output.triangleCount, 0)
            XCTAssertTrue(FileManager.default.fileExists(atPath: output.stepURL.path))
        }
    }

    func testSweepLoftShellPocketAndCircularPatternProduceBReps() throws {
        try requireGmsh()
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldAdditionalBReps-\(UUID().uuidString).kernfield", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        func check(_ name: String, _ features: [CADFeature]) throws {
            var document = CADPartDocument.standard
            document.name = name
            document.features = features
            let output = try OpenCASCADEBRepService.evaluate(document: document, projectBundleURL: bundle)
            XCTAssertGreaterThan(output.triangleCount, 0, name)
        }

        var circle = CADFeature.primitive(.sketchCircle)
        circle.parameters = ["x": 0, "y": 0, "diameter": 6]
        var path = CADFeature.primitive(.sketchLine)
        path.sketchPlane = .xz
        path.parameters = ["x1": 0, "y1": 0, "x2": 0, "y2": 20]
        var sweep = CADFeature.primitive(.sweep)
        sweep.profileFeatureID = circle.id
        sweep.supportFeatureID = path.id
        try check("Sweep", [circle, path, sweep])

        var end = CADFeature.primitive(.sketchCircle)
        end.parameters = ["x": 0, "y": 0, "diameter": 4]
        var loft = CADFeature.primitive(.loft)
        loft.profileFeatureID = circle.id
        loft.secondaryFeatureID = end.id
        loft.parameters["offset"] = 20
        try check("Loft", [circle, end, loft])

        var box = CADFeature.primitive(.box)
        box.parameters = ["x": -10, "y": -10, "z": 0, "length": 20, "width": 20, "height": 20]
        var shell = CADFeature.primitive(.shell)
        shell.sourceFeatureID = box.id
        shell.parameters = ["thickness": 1, "faceIndex": 1]
        try check("Shell", [box, shell])

        var pocket = CADFeature.primitive(.pocket)
        pocket.sourceFeatureID = box.id
        pocket.profileFeatureID = circle.id
        pocket.parameters["depth"] = 10
        try check("Pocket", [box, circle, pocket])

        var cylinder = CADFeature.primitive(.cylinder)
        cylinder.parameters = ["x": 20, "y": 0, "z": 0, "diameter": 6, "height": 10]
        var pattern = CADFeature.primitive(.pattern)
        pattern.sourceFeatureID = cylinder.id
        pattern.supportFeatureID = path.id
        pattern.parameters = ["count": 4, "angle": 360, "circular": 1]
        try check("CircularPattern", [cylinder, path, pattern])
    }

    func testRemovingLastFeatureLeavesAValidEmptyDocument() {
        let box = CADFeature.primitive(.box)
        var document = CADPartDocument.standard
        document.features = [box]

        let updated = CADDocumentEditing.removingFeature(box.id, from: document)
        XCTAssertTrue(updated.features.isEmpty)
        XCTAssertEqual(updated.name, document.name)
    }

    func testRemovingSourceAlsoRemovesDependentPattern() {
        let box = CADFeature.primitive(.box)
        var pattern = CADFeature.primitive(.pattern)
        pattern.sourceFeatureID = box.id
        var document = CADPartDocument.standard
        document.features = [box, pattern]

        let updated = CADDocumentEditing.removingFeature(box.id, from: document)
        XCTAssertTrue(updated.features.isEmpty)
    }

    func testRemovingExtrudeKeepsItsSketchProfile() {
        var profile = CADFeature.primitive(.sketchRectangle)
        profile.sketchPlane = .xy
        var extrude = CADFeature.primitive(.sketchExtrude)
        extrude.profileFeatureID = profile.id
        var document = CADPartDocument.standard
        document.features = [profile, extrude]

        let updated = CADDocumentEditing.removingFeature(extrude.id, from: document)

        XCTAssertEqual(updated.features, [profile])
    }

    func testRemovingExtrudeRemovesFeaturesDerivedFromIt() {
        var profile = CADFeature.primitive(.sketchRectangle)
        profile.sketchPlane = .xy
        var extrude = CADFeature.primitive(.sketchExtrude)
        extrude.profileFeatureID = profile.id
        var pattern = CADFeature.primitive(.pattern)
        pattern.sourceFeatureID = extrude.id
        var document = CADPartDocument.standard
        document.features = [profile, extrude, pattern]

        let updated = CADDocumentEditing.removingFeature(extrude.id, from: document)

        XCTAssertEqual(updated.features, [profile])
    }

    func testRemovingBooleanToolBodyRemovesBooleanFeature() {
        let first = CADFeature.primitive(.box)
        let second = CADFeature.primitive(.cylinder)
        var boolean = CADFeature.primitive(.boolean)
        boolean.sourceFeatureID = first.id
        boolean.secondaryFeatureID = second.id
        var document = CADPartDocument.standard
        document.features = [first, second, boolean]

        let updated = CADDocumentEditing.removingFeature(second.id, from: document)

        XCTAssertEqual(updated.features, [first])
    }
}
