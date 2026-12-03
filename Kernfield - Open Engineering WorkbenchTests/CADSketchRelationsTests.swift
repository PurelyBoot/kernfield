import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CADSketchRelationsTests: XCTestCase {
    private func line(_ x: Double, _ y: Double, _ dx: Double, _ dy: Double) -> CADFeature {
        CADFeature(name: "Line", kind: .sketchLine, parameters: ["x1":x,"y1":y,"x2":x+dx,"y2":y+dy], sketchPlane: .xy)
    }
    func testParallelPersistsAfterReferenceChangesAndRoundTrip() throws {
        var doc = CADPartDocument.standard
        doc.features = [line(0,0,10,0),line(0,5,4,3)]
        doc.relations = [CADSketchRelationRecord(kind: "parallel", entityIDs: Set(doc.features.map(\.id)), value: 0)]
        try CADSketchRelations.solve(&doc)
        assertParallel(doc.features[0], doc.features[1])
        doc = try JSONDecoder().decode(CADPartDocument.self, from: JSONEncoder().encode(doc))
        doc.features[0].parameters["x2"] = 0
        doc.features[0].parameters["y2"] = 10
        try CADSketchRelations.solve(&doc)
        assertParallel(doc.features[0], doc.features[1])
    }
    func testConflictsDoNotPartiallyCommit() throws {
        var doc = CADPartDocument.standard
        doc.features = [line(0,0,10,0),line(0,5,4,3)]
        let ids = Set(doc.features.map(\.id))
        doc.relations = [CADSketchRelationRecord(kind:"parallel",entityIDs:ids,value:0),CADSketchRelationRecord(kind:"perpendicular",entityIDs:ids,value:0)]
        let original = doc
        XCTAssertThrowsError(try CADSketchRelations.solve(&doc))
        XCTAssertEqual(doc,original)
    }
    func testDistanceAndAngle() throws {
        var doc = CADPartDocument.standard
        doc.features = [line(0,0,10,0),line(2,3,5,0)]
        let ids = Set(doc.features.map(\.id))
        try CADSketchRelations.apply("distance",selected:ids,value:8,document:&doc)
        XCTAssertEqual(doc.features[1].parameters["y1"]!,8,accuracy:1e-8)
        try CADSketchRelations.apply("angle",selected:ids,value:90,document:&doc)
        XCTAssertEqual(doc.features[1].parameters["x2"]!,2,accuracy:1e-8)
        XCTAssertEqual(doc.features[1].parameters["y2"]!,13,accuracy:1e-8)
    }
    func testDeletedReferenceRemovesRelation() throws {
        var doc = CADPartDocument.standard
        doc.features = [line(0,0,10,0),line(0,5,4,3)]
        doc.relations = [CADSketchRelationRecord(kind:"equal",entityIDs:Set(doc.features.map(\.id)),value:0)]
        doc.features.removeFirst()
        try CADSketchRelations.solve(&doc)
        XCTAssertTrue(doc.relations.isEmpty)
    }
    func testConcentricAndEqualCircles() throws {
        var doc = CADPartDocument.standard
        doc.features = [CADFeature(name:"A",kind:.sketchCircle,parameters:["x":2,"y":3,"diameter":12]), CADFeature(name:"B",kind:.sketchCircle,parameters:["x":9,"y":8,"diameter":4])]
        let ids = Set(doc.features.map(\.id))
        doc.relations = [CADSketchRelationRecord(kind:"concentric",entityIDs:ids,value:0),CADSketchRelationRecord(kind:"equal",entityIDs:ids,value:0)]
        try CADSketchRelations.solve(&doc)
        XCTAssertEqual(doc.features[0].parameters,doc.features[1].parameters)
    }
    func testCoincidentUsesStableEndpoints() throws {
        var doc = CADPartDocument.standard
        doc.features = [line(0,0,10,0),line(12,1,3,4)]
        let ids = Set(doc.features.map(\.id))
        let points = CADSketchRelations.nearestEndpoints(selected: ids, document: doc)!
        XCTAssertEqual(points.0,2); XCTAssertEqual(points.1,1)
        doc.relations = [CADSketchRelationRecord(kind:"coincident",entityIDs:ids,value:0,firstPoint:points.0,secondPoint:points.1)]
        try CADSketchRelations.solve(&doc)
        doc.features[0].parameters["x2"] = 30
        try CADSketchRelations.solve(&doc)
        XCTAssertEqual(doc.features[0].parameters["x2"]!, doc.features[1].parameters["x1"]!, accuracy: 1e-8)
        XCTAssertEqual(doc.features[0].parameters["y2"]!, doc.features[1].parameters["y1"]!, accuracy: 1e-8)
    }
    func testCollinearAndEqual() throws {
        var doc = CADPartDocument.standard
        doc.features = [line(1,2,10,0),line(4,9,3,4)]
        let ids = Set(doc.features.map(\.id))
        doc.relations = [CADSketchRelationRecord(kind:"collinear",entityIDs:ids,value:0),CADSketchRelationRecord(kind:"equal",entityIDs:ids,value:0)]
        try CADSketchRelations.solve(&doc)
        let first = doc.features[0], second = doc.features[1]
        let dx = (first.parameters["x2"] ?? 0) - (first.parameters["x1"] ?? 0)
        let dy = (first.parameters["y2"] ?? 0) - (first.parameters["y1"] ?? 0)
        let ox = (second.parameters["x1"] ?? 0) - (first.parameters["x1"] ?? 0)
        let oy = (second.parameters["y1"] ?? 0) - (first.parameters["y1"] ?? 0)
        XCTAssertEqual(dx * oy - dy * ox, 0, accuracy: 1e-7)
        XCTAssertEqual(hypot(dx, dy), hypot((second.parameters["x2"] ?? 0)-(second.parameters["x1"] ?? 0), (second.parameters["y2"] ?? 0)-(second.parameters["y1"] ?? 0)), accuracy: 1e-7)
    }
    func testInvalidLengthIsAtomic() throws {
        var doc = CADPartDocument.standard
        doc.features = [line(0,0,10,0)]
        let before = doc
        XCTAssertThrowsError(try CADSketchRelations.apply("length",selected:Set(doc.features.map(\.id)),value:-3,document:&doc))
        XCTAssertEqual(doc,before)
    }
    func testRectangleDimensionsPersistIndependently() throws {
        var doc = CADPartDocument.standard
        let rectangle = CADFeature(name:"Rectangle",kind:.sketchRectangle,parameters:["x":17,"y":-9,"angle":37,"width":80,"height":45],sketchPlane:.xy)
        doc.features = [rectangle]
        doc.relations = [CADSketchRelationRecord(kind:"rectangleWidth",entityIDs:[rectangle.id],value:120),CADSketchRelationRecord(kind:"rectangleHeight",entityIDs:[rectangle.id],value:30)]
        try CADSketchRelations.solve(&doc)
        doc = try JSONDecoder().decode(CADPartDocument.self,from:JSONEncoder().encode(doc))
        doc.features[0].parameters["width"] = 1
        try CADSketchRelations.solve(&doc)
        XCTAssertEqual(doc.features[0].parameters["width"],120)
        XCTAssertEqual(doc.features[0].parameters["height"],30)
        XCTAssertEqual(doc.features[0].parameters["angle"],37)
        XCTAssertEqual(doc.features[0].parameters["x"],17)
        XCTAssertEqual(doc.features[0].parameters["y"],-9)
        for edge in 0..<4 {
            let (a,b) = CADSketchRectangleGeometry.edge(edge,of:doc.features[0])
            XCTAssertEqual(hypot(b.x-a.x,b.y-a.y),edge%2 == 0 ? 120 : 30,accuracy:1e-8)
            XCTAssertEqual(CADSketchRectangleGeometry.distance((a+b)/2,to:(a,b)),0,accuracy:1e-8)
        }
    }
    func testInvalidRectangleDimensionsDoNotMutateGeometry() throws {
        var doc = CADPartDocument.standard
        let rectangle = CADFeature(name:"Rectangle",kind:.sketchRectangle,parameters:["width":80,"height":45])
        doc.features = [rectangle]
        for value in [0.0,-1.0,Double.infinity,Double.nan] {
            XCTAssertThrowsError(try CADSketchRelations.apply("rectangleWidth",selected:[rectangle.id],value:value,document:&doc))
            XCTAssertEqual(doc.features[0],rectangle)
        }
    }
    func testSketchPlanesAndLinkedProjection() throws {
        for plane in CADSketchPlane.allCases {
            let local = SIMD3<Double>(12,34,0)
            XCTAssertEqual(CADSketchProjection.project(CADSketchProjection.world(local,plane:plane),plane:plane),SIMD2(12,34))
        }
        var doc = CADPartDocument.standard
        var box = CADFeature.primitive(.box)
        box.parameters["length"] = 100
        var projected = CADFeature(name:"Projection",kind:.sketchLine,parameters:["projectedEdge":0],sketchPlane:.xy)
        projected.sourceFeatureID = box.id
        doc.features = [box,projected]
        doc.hiddenFeatureIDs = [box.id]
        CADSketchProjection.refresh(&doc)
        XCTAssertEqual(doc.features[1].parameters["x1"],-50)
        doc.features[0].parameters["length"] = 200
        CADSketchProjection.refresh(&doc)
        XCTAssertEqual(doc.features[1].parameters["x1"],-100)
        let decoded = try JSONDecoder().decode(CADPartDocument.self,from:JSONEncoder().encode(doc))
        XCTAssertEqual(decoded.hiddenFeatureIDs,[box.id])
        XCTAssertTrue(decoded.features[0].isEnabled)
    }

    func testPositionConstraintsKeepLineAndRectangleAtDrivingCoordinates() throws {
        var line = self.line(2, 3, 10, 0)
        var rectangle = CADFeature(name: "Rectangle", kind: .sketchRectangle, parameters: ["x": 5, "y": 7, "width": 30, "height": 12, "angle": 0])
        var document = CADPartDocument.standard
        document.features = [line, rectangle]
        document.relations = [
            CADSketchRelationRecord(kind: "positionX", entityIDs: [line.id], value: 20),
            CADSketchRelationRecord(kind: "positionY", entityIDs: [line.id], value: -5),
            CADSketchRelationRecord(kind: "positionX", entityIDs: [rectangle.id], value: 40),
            CADSketchRelationRecord(kind: "positionY", entityIDs: [rectangle.id], value: -12)
        ]
        try CADSketchRelations.solve(&document)
        XCTAssertEqual(document.features[0].parameters["x1"], 20)
        XCTAssertEqual(document.features[0].parameters["y1"], -5)
        XCTAssertEqual(document.features[0].parameters["x2"], 30)
        XCTAssertEqual(document.features[1].parameters["x"], 40)
        XCTAssertEqual(document.features[1].parameters["y"], -12)
        line = document.features[0]
        rectangle = document.features[1]
        line.parameters["x1"] = 999
        rectangle.parameters["y"] = 999
        document.features = [line, rectangle]
        try CADSketchRelations.solve(&document)
        XCTAssertEqual(document.features[0].parameters["x1"], 20)
        XCTAssertEqual(document.features[1].parameters["y"], -12)
    }

    func testFixRestoresEveryFeatureParameter() throws {
        var rectangle = CADFeature(name: "Rectangle", kind: .sketchRectangle, parameters: ["x": 4, "y": -2, "width": 50, "height": 20, "angle": 35])
        var document = CADPartDocument.standard
        document.features = [rectangle]
        document.relations = [CADSketchRelationRecord(kind: "fix", entityIDs: [rectangle.id], value: 0, lockedParameters: rectangle.parameters)]
        XCTAssertTrue(CADSketchRelations.isFixed(rectangle.id, in: document))
        rectangle.parameters = ["x": 999, "y": 999, "width": 1, "height": 1, "angle": 0]
        document.features = [rectangle]
        try CADSketchRelations.solve(&document)
        XCTAssertEqual(document.features[0].parameters, ["x": 4, "y": -2, "width": 50, "height": 20, "angle": 35])
    }

    func testConstraintEngineProvidesBackendReport() throws {
        var document = CADPartDocument.standard
        let first = line(0, 0, 20, 0)
        let second = line(0, 8, 7, 5)
        document.features = [first, second]
        document.relations = [CADSketchRelationRecord(kind: "parallel", entityIDs: [first.id, second.id], value: 0)]

        let report = try CADConstraintEngine.solve(&document)

        XCTAssertEqual(report.solverIdentifier, "planegcs.numeric-v1")
        XCTAssertEqual(report.relationCount, 1)
        XCTAssertEqual(report.constrainedEntityCount, 2)
        XCTAssertLessThan(report.remainingDegreesOfFreedom, 8)
        assertParallel(document.features[0], document.features[1])
    }

    private func assertParallel(_ first: CADFeature, _ second: CADFeature, file: StaticString = #filePath, line: UInt = #line) {
        let ax = (first.parameters["x2"] ?? 0) - (first.parameters["x1"] ?? 0)
        let ay = (first.parameters["y2"] ?? 0) - (first.parameters["y1"] ?? 0)
        let bx = (second.parameters["x2"] ?? 0) - (second.parameters["x1"] ?? 0)
        let by = (second.parameters["y2"] ?? 0) - (second.parameters["y1"] ?? 0)
        XCTAssertEqual(ax * by - ay * bx, 0, accuracy: 1e-7, file: file, line: line)
    }
}
