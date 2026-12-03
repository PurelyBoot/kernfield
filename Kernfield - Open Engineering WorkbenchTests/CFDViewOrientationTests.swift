//
//  CFDViewOrientationTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import SceneKit
import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class CFDViewOrientationTests: XCTestCase {
    private func vector(_ v: SCNVector3) -> SIMD3<Float> { SIMD3(Float(v.x), Float(v.y), Float(v.z)) }

    /// Screen-right of a camera looking from `direction` towards the target.
    private func screenRight(_ aligned: (direction: SCNVector3, up: SCNVector3)) -> SIMD3<Float> {
        simd_normalize(simd_cross(-vector(aligned.direction), vector(aligned.up)))
    }

    func testFlowComesFromTheLeftInSideTopAndIsometricViews() {
        for flow in CFDFlowDirection.allCases {
            let c = flow.unitVector
            let downstream = SIMD3<Float>(Float(c.0), Float(c.1), Float(c.2))
            for view in [PreviewCameraFit.FlowView.side, .top] {
                let right = screenRight(PreviewCameraFit.flowAligned(view, flow: flow))
                XCTAssertEqual(simd_dot(right, downstream), 1, accuracy: 1e-5, "\(flow) \(view)")
            }
            let iso = screenRight(PreviewCameraFit.flowAligned(.isometric, flow: flow))
            XCTAssertGreaterThan(simd_dot(iso, downstream), 0.5, "\(flow) isometric")
            // Vertical stays up in side and isometric views.
            let up = vector(PreviewCameraFit.flowAligned(.side, flow: flow).up)
            XCTAssertEqual(abs(simd_dot(up, downstream)), 0, accuracy: 1e-6)
        }
    }

    func testMidplaneCutIsNormalToTheSpan() {
        let axes = CFDPressureSection.Axes(flowDirection: .minusX)
        let text = OpenFOAMMidplanePipeline.functionsDictText(centre: SIMD3(0.03, 0, 0.024), axes: axes)
        XCTAssertTrue(text.contains("type cutPlane;"))
        XCTAssertTrue(text.contains("normal (0 1 0);"), text)
        XCTAssertTrue(text.contains("interpolate true;"))
        XCTAssertTrue(text.contains("fields (p U);"))
        let command = OpenFOAMMidplanePipeline.remoteCommand(bootstrap: "true", remoteCase: "/case", centre: .zero, axes: axes)
        XCTAssertTrue(command.contains("foamPostProcess -latestTime -dict"))
    }

    /// Two quads in the plane y = 0; the body is the gap between them. Cpt
    /// comes from the solver's p and |U| at the points, and polygons far from
    /// the body are cropped.
    func testMidplaneContourUsesSolverFieldsAndKeepsTheBodyAsAHole() throws {
        let points: [SIMD3<Float>] = [
            SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(1, 0, 1), SIMD3(0, 0, 1),   // left of body
            SIMD3(2, 0, 0), SIMD3(3, 0, 0), SIMD3(3, 0, 1), SIMD3(2, 0, 1),   // right of body
            SIMD3(50, 0, 0), SIMD3(51, 0, 0), SIMD3(51, 0, 1),                // far away
        ]
        let u: Float = 10
        let poly = VTKPolyData(
            points: points, indices: [],
            pointScalars: [
                "p": [Float](repeating: 0, count: points.count),
                "U": [Float](repeating: u, count: points.count),
            ],
            cellScalars: [:],
            polygons: [[0, 1, 2, 3], [4, 5, 6, 7], [8, 9, 10]]
        )
        let axes = CFDPressureSection.Axes(flowDirection: .plusX)
        let mesh = try XCTUnwrap(OpenFOAMMidplanePipeline.contour(
            from: poly, body: (SIMD3(1, -0.5, 0), SIMD3(2, 0.5, 1)), axes: axes, inletVelocity: Double(u)))
        XCTAssertEqual(mesh.indices.count, 12, "two quads, the far triangle cropped")
        XCTAssertEqual(mesh.vertices.count, 8)
        // Freestream: p = 0, |U| = U∞ → Cpt = 1.
        for value in mesh.scalars { XCTAssertEqual(value, 1, accuracy: 1e-6) }
        XCTAssertFalse(mesh.vertices.contains { $0.x > 1.01 && $0.x < 1.99 }, "no fluid inside the body")
    }
}
