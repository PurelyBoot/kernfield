import XCTest
import simd
import SceneKit
@testable import Kernfield___Open_Engineering_Workbench

final class CADSketchViewportTests: XCTestCase {

    func testZoomClampExtendsBeyondFormerLimits() {
        XCTAssertEqual(CADSketchViewport.clampZoom(0.01), CADSketchViewport.minZoom)
        XCTAssertEqual(CADSketchViewport.clampZoom(100), CADSketchViewport.maxZoom)
        XCTAssertEqual(CADSketchViewport.clampZoom(1), 1)
        // Former 0.25…8 clamp no longer blocks large parts or fine detail.
        XCTAssertEqual(CADSketchViewport.clampZoom(0.1), 0.1)
        XCTAssertEqual(CADSketchViewport.clampZoom(16), 16)
    }

    func testCanvasAndModelRoundTripWithPan() {
        let size = CGSize(width: 800, height: 600)
        let zoom: CGFloat = 2
        let pan = CGSize(width: 40, height: -25)
        let sketch = (x: 12.5, y: -8.0)
        let canvas = CADSketchViewport.canvasPoint(x: sketch.x, y: sketch.y, size: size, zoom: zoom, pan: pan)
        let back = CADSketchViewport.modelPoint(canvas, size: size, zoom: zoom, pan: pan)
        XCTAssertEqual(back.x, sketch.x, accuracy: 1e-9)
        XCTAssertEqual(back.y, sketch.y, accuracy: 1e-9)
    }

    func testOriginStaysAtPanAdjustedCentre() {
        let size = CGSize(width: 400, height: 400)
        let pan = CGSize(width: 30, height: 50)
        let origin = CADSketchViewport.canvasPoint(x: 0, y: 0, size: size, zoom: 1, pan: pan)
        XCTAssertEqual(origin.x, 200 + 30, accuracy: 1e-9)
        XCTAssertEqual(origin.y, 200 + 50, accuracy: 1e-9)
    }

    func testFitRecentresAsymmetricSketch() {
        let size = CGSize(width: 600, height: 400)
        let bounds = (minX: 0.0, maxX: 200.0, minY: 0.0, maxY: 50.0)
        let fitted = CADSketchViewport.fit(bounds: bounds, size: size)
        let mid = CADSketchViewport.canvasPoint(x: 100, y: 25, size: size, zoom: fitted.zoom, pan: fitted.pan)
        XCTAssertEqual(mid.x, size.width / 2, accuracy: 1e-6)
        XCTAssertEqual(mid.y, size.height / 2, accuracy: 1e-6)
        XCTAssertGreaterThan(fitted.zoom, 1)
    }

    func testOriginSnapRadiusExceedsGeometrySnap() {
        XCTAssertGreaterThan(CADSketchViewport.originSnapPixels, CADSketchViewport.geometrySnapPixels)
    }

    func testPlaneBasisMatchesWorldMappingForAsymmetricPoint() {
        // Asymmetric local point: different u and v, plus normal offset w.
        let local = SIMD3<Double>(12, -7, 3)
        for plane in CADSketchPlane.allCases {
            let b = CADSketchProjection.basis(plane: plane)
            let viaBasis = b.u * local.x + b.v * local.y + b.n * local.z
            let viaWorld = CADSketchProjection.world(local, plane: plane)
            XCTAssertEqual(viaBasis.x, viaWorld.x, accuracy: 1e-12, "\(plane) x")
            XCTAssertEqual(viaBasis.y, viaWorld.y, accuracy: 1e-12, "\(plane) y")
            XCTAssertEqual(viaBasis.z, viaWorld.z, accuracy: 1e-12, "\(plane) z")
            // Projecting the world point recovers the sketch UV (ignoring normal).
            let uv = CADSketchProjection.project(viaWorld, plane: plane)
            XCTAssertEqual(uv.x, local.x, accuracy: 1e-12, "\(plane) u")
            XCTAssertEqual(uv.y, local.y, accuracy: 1e-12, "\(plane) v")
        }
    }

    func testSceneKitSketchTransformMatchesWorldForAllPlanes() {
        let local = SIMD3<Double>(12, -7, 3)
        for plane in CADSketchPlane.allCases {
            let node = SCNNode()
            node.transform = CADSceneView.sketchTransform(for: plane)
            let actual = node.convertPosition(SCNVector3(local.x, local.y, local.z), to: nil)
            let expected = CADSketchProjection.world(local, plane: plane)
            XCTAssertEqual(Double(actual.x), expected.x, accuracy: 1e-9, "\(plane) x")
            XCTAssertEqual(Double(actual.y), expected.y, accuracy: 1e-9, "\(plane) y")
            XCTAssertEqual(Double(actual.z), expected.z, accuracy: 1e-9, "\(plane) z")
        }
    }

    func testSceneKitSketchTransformIncludesWorkplaneOffset() {
        let local = SIMD3<Double>(12, -7, 3)
        for plane in CADSketchPlane.allCases {
            let node = SCNNode()
            node.transform = CADSceneView.sketchTransform(for: plane, offset: 6)
            let actual = node.convertPosition(SCNVector3(local.x, local.y, local.z), to: nil)
            let expected = CADSketchProjection.world(local + SIMD3(0, 0, 6), plane: plane)
            XCTAssertEqual(Double(actual.x), expected.x, accuracy: 1e-9, "\(plane) x")
            XCTAssertEqual(Double(actual.y), expected.y, accuracy: 1e-9, "\(plane) y")
            XCTAssertEqual(Double(actual.z), expected.z, accuracy: 1e-9, "\(plane) z")
        }
    }

    func testExtrudedRectangleEdgesIncludeWorkplaneOffsetOnAllPlanes() {
        for plane in CADSketchPlane.allCases {
            var profile = CADFeature(name: "offset rectangle", kind: .sketchRectangle,
                                     parameters: ["x": 12, "y": -7, "width": 20, "height": 10],
                                     sketchPlane: plane)
            profile.sketchOffset = 6
            let extrusion = CADFeature(name: "extrusion", kind: .sketchExtrude,
                                       parameters: ["length": 8], profileFeatureID: profile.id)
            var document = CADPartDocument.standard
            document.features = [profile, extrusion]
            let edges = CADSketchProjection.edges(of: extrusion, document: document)
            XCTAssertEqual(edges.count, 12)
            let localCorner = CADSketchRectangleGeometry.edge(0, of: profile).0
            let expectedBase = CADSketchProjection.world(SIMD3(localCorner.x, localCorner.y, 6), plane: plane)
            let expectedTop = CADSketchProjection.world(SIMD3(localCorner.x, localCorner.y, 14), plane: plane)
            for (actual, expected) in [(edges[0].0, expectedBase), (edges[4].0, expectedTop)] {
                XCTAssertEqual(actual.x, expected.x, accuracy: 1e-9)
                XCTAssertEqual(actual.y, expected.y, accuracy: 1e-9)
                XCTAssertEqual(actual.z, expected.z, accuracy: 1e-9)
            }
        }
    }

    func testViewCanFitSketchWiderThanFiveHundredMillimetres() {
        let size = CGSize(width: 800, height: 600)
        let fitted = CADSketchViewport.fit(bounds: (0, 1200, -20, 80), size: size)
        let left = CADSketchViewport.canvasPoint(x: 0, y: 30, size: size, zoom: fitted.zoom, pan: fitted.pan)
        let right = CADSketchViewport.canvasPoint(x: 1200, y: 30, size: size, zoom: fitted.zoom, pan: fitted.pan)
        XCTAssertGreaterThanOrEqual(left.x, 0)
        XCTAssertLessThanOrEqual(right.x, size.width)
        XCTAssertGreaterThan(right.x - left.x, size.width * 0.5)
    }

    func testYZBasisIsNotMirroredRelativeToOCCSketchPoint() {
        // OpenCASCADE sketchPoint(yz): (0, u, v). Basis must map (u,v,0) → (0,u,v).
        let b = CADSketchProjection.basis(plane: .yz)
        let p = b.u * 4 + b.v * 9
        XCTAssertEqual(p.x, 0, accuracy: 1e-12)
        XCTAssertEqual(p.y, 4, accuracy: 1e-12)
        XCTAssertEqual(p.z, 9, accuracy: 1e-12)
        XCTAssertEqual(b.n, SIMD3(1, 0, 0))
    }

    func testSketchBoundsIncludeLineAndFallback() {
        var line = CADFeature(name: "L", kind: .sketchLine, parameters: ["x1": 0, "y1": 0, "x2": 80, "y2": 20], sketchPlane: .xy)
        line.sketchPlane = .xy
        let bounds = CADSketchViewport.sketchBounds(features: [line], plane: .xy, offset: 0)
        XCTAssertEqual(bounds.minX, -5, accuracy: 1e-9) // 5 mm pad minimum
        XCTAssertGreaterThan(bounds.maxX, 80)
        let empty = CADSketchViewport.sketchBounds(features: [], plane: .xy, offset: 0)
        XCTAssertEqual(empty.minX, -50)
        XCTAssertEqual(empty.maxX, 50)
    }
}
