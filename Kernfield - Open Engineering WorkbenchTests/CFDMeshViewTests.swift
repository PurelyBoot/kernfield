//
//  CFDMeshViewTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDMeshViewTests: XCTestCase {
    /// A 20 mm quad next to two 10 mm quads: levels 0 and 1, one edge loop per cell.
    func testSectionShowsCellsWithEdgesAndLevels() throws {
        let vtk = """
        # vtk DataFile Version 2.0
        cut
        ASCII
        DATASET POLYDATA
        POINTS 10 float
        0 0 0  0.02 0 0  0.02 0.02 0  0 0.02 0
        0.02 0 0  0.03 0 0  0.03 0.01 0  0.02 0.01 0
        0.03 0.02 0  0.02 0.02 0
        POLYGONS 3 15
        4 0 1 2 3
        4 4 5 6 7
        4 7 6 8 9
        """
        let poly = try VTKLegacyPolyDataReader(keepsPolygons: true).parse(vtk)
        XCTAssertEqual(poly.polygons.count, 3)
        XCTAssertTrue(try VTKLegacyPolyDataReader().parse(vtk).polygons.isEmpty, "polygons are kept only on request")

        let section = try XCTUnwrap(OpenFOAMMeshViewPipeline.section(from: poly))
        XCTAssertEqual(section.cellCount, 3)
        XCTAssertEqual(section.largestCellMillimetres, 20, accuracy: 1e-3)
        XCTAssertEqual(section.smallestCellMillimetres, 10, accuracy: 1e-3)
        XCTAssertEqual(section.mesh.edgeIndices?.count, 3 * 4 * 2)
        XCTAssertEqual(section.mesh.triangleCount, 6)
        XCTAssertEqual(section.mesh.scalars.first ?? -1, 0, accuracy: 1e-6)
        XCTAssertEqual(section.mesh.scalars.last ?? -1, 1, accuracy: 1e-6, "half the size = one refinement level")
    }

    func testCutPlanesFollowTheFlowAxes() {
        let axes = CFDPressureSection.Axes(flowDirection: .minusY)
        XCTAssertEqual(CFDMeshSection.side.normalAxis(axes), 0, "flow along Y, vertical Z → side view looks along X")
        XCTAssertEqual(CFDMeshSection.top.normalAxis(axes), 2)
        XCTAssertEqual(CFDMeshSection.front.normalAxis(axes), 1)
        let dict = OpenFOAMMeshViewPipeline.functionsDictText(centre: SIMD3(0.1, 0, 0.05), axes: axes)
        XCTAssertTrue(dict.contains("side { type cutPlane; planeType pointAndNormal; point (0.1 0 0.05); normal (1 0 0); interpolate false; }"), dict)
        XCTAssertTrue(dict.contains("front { type cutPlane;") && dict.contains("normal (0 1 0)"))
        let command = OpenFOAMMeshViewPipeline.remoteCommand(bootstrap: "true", remoteCase: "/c", centre: .zero, axes: axes)
        XCTAssertTrue(command.contains("foamPostProcess -time 0 -dict system/kernfieldMeshCutsDict"))
        XCTAssertTrue(command.contains("postProcessing/kernfieldMeshView/body.vtk"))
        XCTAssertTrue(command.contains("-excludePatches \"($ex)\""), "OF13 foamToVTK has no -patches")
        XCTAssertFalse(command.contains("-patches '"))
    }
}
