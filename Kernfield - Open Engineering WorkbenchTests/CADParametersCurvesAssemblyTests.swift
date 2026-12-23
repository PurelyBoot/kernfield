import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

private func bodyVolume(_ body: CADBRepPreview.Body) -> Double {
    var total = 0.0
    for i in stride(from: 0, to: body.positions.count, by: 3) {
        let a = SIMD3<Double>(body.positions[i]), b = SIMD3<Double>(body.positions[i + 1]), c = SIMD3<Double>(body.positions[i + 2])
        total += simd_dot(a, simd_cross(b, c)) / 6
    }
    return total
}

final class CADParameterTests: XCTestCase {
    private func lineLength(_ f: CADFeature) -> Double {
        hypot(f.parameters["x2"]! - f.parameters["x1"]!, f.parameters["y2"]! - f.parameters["y1"]!)
    }

    func testExpressionsFollowPrecedenceAndFunctions() throws {
        XCTAssertEqual(try CADExpression.evaluate("2 + 3 * 4", variables: [:]), 14)
        XCTAssertEqual(try CADExpression.evaluate("(2 + 3) * 4", variables: [:]), 20)
        XCTAssertEqual(try CADExpression.evaluate("2 ^ 3 ^ 2", variables: [:]), 512)
        XCTAssertEqual(try CADExpression.evaluate("-Spannweite / 2", variables: ["Spannweite": 300]), -150)
        XCTAssertEqual(try CADExpression.evaluate("sin(30) * 2", variables: [:]), 1, accuracy: 1e-12)
        XCTAssertEqual(try CADExpression.evaluate("max(3; 7; 5) + min(1, 2)", variables: [:]), 8)
        XCTAssertEqual(try CADExpression.evaluate("sqrt(16) + abs(-2) + pi", variables: [:]), 6 + .pi, accuracy: 1e-12)
        XCTAssertThrowsError(try CADExpression.evaluate("2 +", variables: [:]))
        XCTAssertThrowsError(try CADExpression.evaluate("Breite * 2", variables: [:])) { error in
            XCTAssertEqual(error as? CADExpression.Failure, .unknownName("Breite"))
        }
        XCTAssertEqual(CADExpression.references(in: "Spannweite/2 + sin(Winkel) * pi"), ["Spannweite", "Winkel"])
    }

    func testParametersResolveInDependencyOrderAndDetectCycles() throws {
        let values = try CADParameterResolver.values(of: [
            CADParameter(name: "Halb", expression: "Spannweite/2"),
            CADParameter(name: "Spannweite", expression: "300")
        ])
        XCTAssertEqual(values["Halb"], 150)
        XCTAssertThrowsError(try CADParameterResolver.values(of: [
            CADParameter(name: "A", expression: "B + 1"), CADParameter(name: "B", expression: "A * 2")
        ]))
    }

    func testFeatureValuesAndDimensionsFollowTheTable() throws {
        var document = CADPartDocument.standard
        document.parameters = [CADParameter(name: "Tiefe", expression: "40"), CADParameter(name: "Kante", expression: "Tiefe / 4")]
        var box = CADFeature.primitive(.box)
        box.expressions = ["height": "Tiefe"]
        let line = CADFeature(name: "l", kind: .sketchLine, parameters: ["x1": 0, "y1": 0, "x2": 3, "y2": 0], sketchPlane: .xy)
        document.features = [box, line]
        document.relations = [CADSketchRelationRecord(kind: "length", entityIDs: [line.id], value: 3, expression: "Kante")]
        XCTAssertTrue(try CADParameterResolver.apply(&document))
        XCTAssertEqual(document.features[0].parameters["height"], 40)
        XCTAssertEqual(document.relations[0].value, 10)
        XCTAssertEqual(lineLength(document.features[1]), 10, accuracy: 1e-6)
        // Changing one value rebuilds everything that depends on it.
        document.parameters[0].expression = "60"
        try CADParameterResolver.apply(&document)
        XCTAssertEqual(document.features[0].parameters["height"], 60)
        XCTAssertEqual(lineLength(document.features[1]), 15, accuracy: 1e-6)
    }

    func testParameterTableIsSavedWithTheDocument() throws {
        var document = CADPartDocument.standard
        document.parameters = [CADParameter(name: "Spannweite", expression: "300", unit: "mm", comment: "Flügel")]
        var feature = CADFeature.primitive(.box)
        feature.expressions = ["length": "Spannweite"]
        document.features = [feature]
        let decoded = try JSONDecoder().decode(CADPartDocument.self, from: JSONEncoder().encode(document))
        XCTAssertEqual(decoded.parameters, document.parameters)
        XCTAssertEqual(decoded.features[0].expressions, ["length": "Spannweite"])
    }

    func testParametricExtrudeDepthRebuildsTheSolid() throws {
        try requireGmsh()
        var document = CADPartDocument.standard
        document.parameters = [CADParameter(name: "Hoehe", expression: "12.5 * 2")]
        let circle = CADFeature(name: "c", kind: .sketchCircle, parameters: ["x": 0, "y": 0, "diameter": 20], sketchPlane: .xy)
        var extrude = CADFeature.primitive(.sketchExtrude)
        extrude.sketchPlane = .xy
        extrude.profileSeeds = [CADPoint2D(0, 0)]
        extrude.parameters = ["length": 1]
        extrude.expressions = ["length": "Hoehe"]
        document.features = [circle, extrude]
        let zs = try OpenCASCADEBRepService.evaluatePreview(document: document).bodies[0].positions.map(\.z)
        XCTAssertEqual(Double(zs.max()!), 25, accuracy: 1e-4)
    }
}

final class CADSketchCurveTests: XCTestCase {
    func testArcsFromThreePointsCentreAndTangent() throws {
        let lower = try XCTUnwrap(CADSketchArc.through(SIMD2(-10, 0), SIMD2(0, -10), SIMD2(10, 0)))
        XCTAssertEqual(CADSketchArc.radius(lower), 10, accuracy: 1e-9)
        // The arc passes through the middle point.
        let samples = try XCTUnwrap(CADSketchCurveSampling.polyline(lower)).points
        XCTAssertTrue(samples.contains { simd_distance($0, SIMD2(0, -10)) < 0.1 })
        let centred = try XCTUnwrap(CADSketchArc.centered(SIMD2(0, 0), start: SIMD2(5, 0), end: SIMD2(0, 9)))
        XCTAssertEqual(CADSketchArc.radius(centred), 5, accuracy: 1e-9)
        XCTAssertEqual(simd_distance(CADSketchArc.end(centred), SIMD2(0, 5)), 0, accuracy: 1e-9)
        let tangent = try XCTUnwrap(CADSketchArc.tangent(start: SIMD2(10, 0), tangent: SIMD2(1, 0), end: SIMD2(20, 10)))
        XCTAssertEqual(simd_distance(CADSketchArc.center(tangent), SIMD2(10, 10)), 0, accuracy: 1e-9)
    }

    func testArcAndLineFormAProfile() {
        var top = CADSketchArc.feature(center: .zero, radius: 10, start: 0, end: 180)
        top.sketchPlane = .xy
        let chord = CADFeature(name: "l", kind: .sketchLine, parameters: ["x1": -10, "y1": 0, "x2": 10, "y2": 0], sketchPlane: .xy)
        let regions = CADSketchProfiles.regions(of: [top, chord], plane: .xy)
        XCTAssertEqual(regions.count, 1)
        XCTAssertEqual(regions[0].area, .pi * 50, accuracy: 1e-6)
        var bottom = CADSketchArc.through(SIMD2(-10, 0), SIMD2(0, -10), SIMD2(10, 0))!
        bottom.sketchPlane = .xy
        XCTAssertEqual(CADSketchProfiles.regions(of: [top, bottom], plane: .xy).first?.area ?? 0, .pi * 100, accuracy: 1e-6)
    }

    func testNACAShapeAndArea() throws {
        let shape = try XCTUnwrap(CADNACAProfile.shape(code: 2412))
        XCTAssertEqual(shape.camber, 0.02); XCTAssertEqual(shape.camberPosition, 0.4); XCTAssertEqual(shape.thickness, 0.12)
        XCTAssertNil(CADNACAProfile.shape(code: 2000))
        var profile = CADFeature.primitive(.sketchNACA)
        profile.sketchPlane = .xy
        profile.parameters["code"] = 12
        let regions = CADSketchProfiles.regions(of: [profile], plane: .xy)
        XCTAssertEqual(regions.count, 1)
        // Area of a symmetric NACA 00xx section ≈ 0.685 · t · c².
        XCTAssertEqual(regions[0].area, 0.685 * 0.12 * 100 * 100, accuracy: 15)
        let outline = CADNACAProfile.outline(of: profile)
        XCTAssertEqual(Double(outline.map(\.x).max()!), 100, accuracy: 1e-6)
        XCTAssertEqual(Double(outline.map(\.y).max()!), 6, accuracy: 0.1)
    }

    func testNACAWingIsExtrudedWithSplines() throws {
        try requireGmsh()
        var profile = CADFeature.primitive(.sketchNACA)
        profile.sketchPlane = .xy
        let region = try XCTUnwrap(CADSketchProfiles.regions(of: [profile], plane: .xy).first)
        var extrude = CADFeature.primitive(.sketchExtrude)
        extrude.sketchPlane = .xy
        extrude.profileSeeds = [CADPoint2D(region.labelPoint.x, region.labelPoint.y)]
        extrude.parameters = ["length": 200]
        var document = CADPartDocument.standard
        document.features = [profile, extrude]
        let preview = try OpenCASCADEBRepService.evaluatePreview(document: document)
        XCTAssertEqual(preview.bodies.count, 1)
        XCTAssertEqual(bodyVolume(preview.bodies[0]), region.area * 200, accuracy: region.area * 200 * 0.01)
        // Upper and lower surface splines plus their copies and the two span edges at the trailing edge.
        XCTAssertLessThan(preview.edges.count, 12)
    }

    func testClosedSplineProfile() {
        var spline = CADSketchSpline.feature(points: [SIMD2(0, 0), SIMD2(10, 0), SIMD2(10, 10), SIMD2(0, 10)], closed: true)
        spline.sketchPlane = .xy
        let regions = CADSketchProfiles.regions(of: [spline], plane: .xy)
        XCTAssertEqual(regions.count, 1)
        XCTAssertGreaterThan(regions[0].area, 100)
        XCTAssertLessThan(regions[0].area, 160)
    }

    func testLineTangentToArcAndCoincidentWithItsStart() throws {
        var document = CADPartDocument.standard
        var arc = CADSketchArc.feature(center: .zero, radius: 10, start: 90, end: 180)
        arc.sketchPlane = .xy
        let line = CADFeature(name: "l", kind: .sketchLine, parameters: ["x1": 30, "y1": 12, "x2": 1, "y2": 11], sketchPlane: .xy)
        document.features = [arc, line]
        document.relations = [
            CADSketchRelationRecord(kind: "coincident", entityIDs: [arc.id, line.id], value: 0, firstPoint: 1, secondPoint: 2),
            CADSketchRelationRecord(kind: "tangent", entityIDs: [arc.id, line.id], value: 0)
        ]
        _ = try CADConstraintEngine.solve(&document, holding: [arc.id: ["x", "y"]])
        let solved = document.features[1].parameters
        let p1 = SIMD2(solved["x1"]!, solved["y1"]!), p2 = SIMD2(solved["x2"]!, solved["y2"]!)
        XCTAssertEqual(simd_distance(p2, CADSketchArc.start(document.features[0])), 0, accuracy: 1e-6)
        let distance = abs((p2 - p1).x * (0 - p1.y) - (p2 - p1).y * (0 - p1.x)) / simd_length(p2 - p1)
        XCTAssertEqual(distance, CADSketchArc.radius(document.features[0]), accuracy: 1e-6)
    }
}

final class CADAssemblyAndSTEPTests: XCTestCase {
    private func twoBoxes() -> (CADPartDocument, CADComponent, CADComponent) {
        let first = CADFeature.primitive(.box), second = CADFeature.primitive(.box)
        var document = CADPartDocument.standard
        document.features = [first, second]
        let parent = CADComponent(name: "A", featureIDs: [first.id], isGrounded: true)
        let child = CADComponent(name: "B", featureIDs: [second.id])
        document.components = [parent, child]
        return (document, parent, child)
    }

    func testJointPlacementSteps() throws {
        var (document, parent, child) = twoBoxes()
        document.joints = [CADJoint(name: "R", kind: .revolute, parentID: parent.id, childID: child.id, origin: [0, 0, 0], axis: [0, 0, 1], value: 90)]
        let steps = try XCTUnwrap(try CADAssembly.placements(document)[child.id])
        XCTAssertEqual(simd_distance(steps.reduce(SIMD3(1, 0, 0)) { $1.apply($0) }, SIMD3(0, 1, 0)), 0, accuracy: 1e-12)
        document.joints[0].kind = .slider
        document.joints[0].value = 30
        document.joints[0].maximum = 20
        let slid = try XCTUnwrap(try CADAssembly.placements(document)[child.id])
        XCTAssertEqual(slid.reduce(SIMD3<Double>.zero) { $1.apply($0) }, SIMD3(0, 0, 20))
        document.joints.append(CADJoint(name: "loop", kind: .rigid, parentID: child.id, childID: parent.id))
        document.components[0].isGrounded = false
        XCTAssertThrowsError(try CADAssembly.placements(document))
    }

    func testInterferenceFollowsTheSlider() throws {
        try requireGmsh()
        var (document, parent, child) = twoBoxes()
        document.joints = [CADJoint(name: "S", kind: .slider, parentID: parent.id, childID: child.id, axis: [1, 0, 0], value: 60)]
        let overlap = try OpenCASCADEBRepService.interferences(document: document)
        XCTAssertEqual(overlap.count, 1)
        XCTAssertEqual(overlap.first?.volume ?? 0, 40 * 50 * 20, accuracy: 1)
        document.joints[0].value = 120
        XCTAssertTrue(try OpenCASCADEBRepService.interferences(document: document).isEmpty)
    }

    func testRevolutePlacementMovesTheBody() throws {
        try requireGmsh()
        var (document, parent, child) = twoBoxes()
        document.joints = [CADJoint(name: "R", kind: .revolute, parentID: parent.id, childID: child.id, axis: [0, 0, 1], value: 90)]
        let preview = try OpenCASCADEBRepService.evaluatePreview(document: document)
        let moved = try XCTUnwrap(preview.bodies.first { $0.featureID == child.featureIDs[0] })
        // 100 × 50 box turned by 90°: now 50 wide in x and 100 in y.
        XCTAssertEqual(Double(moved.positions.map(\.x).max()! - moved.positions.map(\.x).min()!), 50, accuracy: 1e-4)
        XCTAssertEqual(Double(moved.positions.map(\.y).max()! - moved.positions.map(\.y).min()!), 100, accuracy: 1e-4)
    }

    func testSTEPExportCarriesTheSchemaAndImportsAsABody() throws {
        try requireGmsh()
        var document = CADPartDocument.standard
        document.features = [CADFeature.primitive(.box)]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldSTEP-\(UUID().uuidString).step")
        defer { try? FileManager.default.removeItem(at: url) }
        for schema in OpenCASCADEBRepService.STEPSchema.allCases {
            try OpenCASCADEBRepService.exportSTEP(document: document, projectBundleURL: nil, to: url, schema: schema)
            XCTAssertTrue(try String(contentsOf: url, encoding: .utf8).contains("FILE_SCHEMA(('\(schema.identifier)'))"))
        }
        var imported = CADFeature.primitive(.importedBody)
        imported.sourcePath = url.path
        var round = CADPartDocument.standard
        round.features = [imported]
        let preview = try OpenCASCADEBRepService.evaluatePreview(document: round)
        XCTAssertEqual(preview.bodies.count, 1)
        XCTAssertEqual(bodyVolume(preview.bodies[0]), 100_000, accuracy: 1)
        XCTAssertEqual(preview.edges.count, 12)
    }
}
