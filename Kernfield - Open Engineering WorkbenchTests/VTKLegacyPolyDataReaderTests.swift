//
//  VTKLegacyPolyDataReaderTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class VTKLegacyPolyDataReaderTests: XCTestCase {
    func testParseASCIIPolyDataWithScalarsAndVectors() throws {
        let poly = try VTKLegacyPolyDataReader().parse(sampleVTK)
        XCTAssertEqual(poly.points.count, 3)
        XCTAssertEqual(poly.indices.count, 3)
        XCTAssertEqual(poly.pointScalars["p"]?.count, 3)
        XCTAssertEqual(poly.pointScalars["p"]?[0] ?? -1, 10, accuracy: 1e-5)
        XCTAssertEqual(poly.pointScalars["U"]?.count, 3)
        // |U| for (3,4,0) = 5
        XCTAssertEqual(poly.pointScalars["U"]?[0] ?? -1, 5, accuracy: 1e-5)

        let pressureMesh = poly.meshData(preferredScalar: .pressure, inletVelocityForCp: 10)
        XCTAssertEqual(pressureMesh.scalarLabel, ResultsColorQuantity.pressure.title)
        // p=10,30 with U=10 → Cp = p/(0.5*100) = p/50 → 0.2 … 0.6; half-range = 0.6
        XCTAssertEqual(pressureMesh.maxScalar, 0.6, accuracy: 1e-5)
        XCTAssertEqual(pressureMesh.minScalar, -0.6, accuracy: 1e-5)
        XCTAssertEqual(pressureMesh.colormapStyle, .diverging)

        let velocityMesh = poly.meshData(preferredScalar: .velocityMagnitude)
        XCTAssertEqual(velocityMesh.scalarLabel, ResultsColorQuantity.velocityMagnitude.title)
        XCTAssertEqual(velocityMesh.maxScalar, 5, accuracy: 1e-5)
    }

    /// foamToVTK packs several polygons onto one line and writes FIELD attribute blocks.
    func testParseFoamToVTKPackedPolygonsAndFieldAttributes() throws {
        let poly = try VTKLegacyPolyDataReader().parse(foamToVTKSample)
        XCTAssertEqual(poly.points.count, 4)
        // Two quads → 4 triangles → 12 indices
        XCTAssertEqual(poly.indices.count, 12)
        XCTAssertEqual(poly.pointScalars["p"]?.count, 4)
        XCTAssertEqual(poly.pointScalars["p"]?[0] ?? -1, 1.5, accuracy: 1e-5)
        XCTAssertEqual(poly.pointScalars["p"]?[3] ?? -1, 4.5, accuracy: 1e-5)
        XCTAssertEqual(poly.pointScalars["U"]?.count, 4)
        // |U| for (3,4,0) = 5
        XCTAssertEqual(poly.pointScalars["U"]?[0] ?? -1, 5, accuracy: 1e-5)

        let mesh = poly.meshData(preferredScalar: .pressure, inletVelocityForCp: 1)
        XCTAssertEqual(mesh.scalarLabel, ResultsColorQuantity.pressure.title)
    }

    func testParseStreamlineLinesVTK() throws {
        let poly = try VTKLegacyPolyDataReader().parse(streamlineVTK)
        XCTAssertEqual(poly.points.count, 4)
        XCTAssertEqual(poly.polylines.count, 2)
        XCTAssertEqual(poly.polylines[0], [0, 1])
        XCTAssertEqual(poly.polylines[1], [2, 3])
        let set = try XCTUnwrap(poly.streamlineSet())
        XCTAssertEqual(set.lines.count, 2)
        XCTAssertEqual(set.scalars[0], 5, accuracy: 1e-5)
    }

    func testFindPreferredSurfaceVTK() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldVTK-\(UUID().uuidString)", isDirectory: true)
        let folder = temporary.appendingPathComponent("VTK/case_100", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        try "x".write(to: folder.appendingPathComponent("case_100.vtk"), atomically: true, encoding: .utf8)
        try sampleVTK.write(to: folder.appendingPathComponent("case_100_inlet.vtk"), atomically: true, encoding: .utf8)
        try sampleVTK.write(to: folder.appendingPathComponent("case_100_vehicle.vtk"), atomically: true, encoding: .utf8)

        let found = OpenFOAMSurfacePreviewPipeline.findPreferredSurfaceVTK(in: temporary.path)
        XCTAssertEqual(found?.lastPathComponent, "case_100_vehicle.vtk")
    }

    func testRemoteFoamToVTKCommand() {
        let command = OpenFOAMSurfacePreviewPipeline.remoteFoamToVTKCommand(
            bootstrap: "source /opt/openfoam/etc/bashrc",
            remoteCase: "/home/ubuntu/Kernfield-mac/case"
        )
        XCTAssertTrue(command.contains("foamToVTK -latestTime -ascii"))
        XCTAssertTrue(command.contains("-noInternal"))
        XCTAssertTrue(command.contains("-fields '(p U wallShearStress)'"))
        XCTAssertTrue(command.contains("-excludePatches"))
        XCTAssertTrue(command.contains("command -v foamToVTK"))
        XCTAssertFalse(command.contains("| tee"))
    }

    func testVolumeFoamToVTKCommandKeepsInternalMesh() {
        let command = OpenFOAMSurfacePreviewPipeline.remoteVolumeFoamToVTKCommand(
            bootstrap: "source /opt/openfoam/etc/bashrc",
            remoteCase: "/home/ubuntu/Kernfield-mac/case"
        )
        XCTAssertFalse(command.contains("-noInternal"))
        XCTAssertTrue(command.contains("-fields '(p U wallShearStress)'"))
        XCTAssertTrue(command.contains("log.foamToVTK.volume"))
    }

    func testSurfaceFinderNeverMistakesRootVolumeForPatch() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldVTKVolume-\(UUID().uuidString)", isDirectory: true)
        let vtk = temporary.appendingPathComponent("VTK", isDirectory: true)
        try FileManager.default.createDirectory(at: vtk, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        try sampleVTK.write(
            to: vtk.appendingPathComponent("case_with_underscores_10.vtk"),
            atomically: true,
            encoding: .utf8
        )

        XCTAssertNil(OpenFOAMSurfacePreviewPipeline.findPreferredSurfaceVTK(in: temporary.path))
    }

    /// Integration check against a real foamToVTK vehicle patch when present locally.
    func testParseRealVehicleVTKIfPresent() throws {
        let url = URL(fileURLWithPath: "/Users/example/Kernfield/Test-07_3dbenchy/VTK/vehicle/vehicle_10.vtk")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path))

        let poly = try VTKLegacyPolyDataReader().read(from: url)
        XCTAssertEqual(poly.points.count, 1514)
        XCTAssertGreaterThan(poly.indices.count, 1000)
        XCTAssertEqual(poly.pointScalars["p"]?.count, 1514)
        let p = try XCTUnwrap(poly.pointScalars["p"])
        XCTAssertNotEqual(p.min(), p.max())

        // Wall no-slip |U| is flat — meshData should fall back to pressure → Cp.
        let mesh = poly.meshData(preferredScalar: .velocityMagnitude, inletVelocityForCp: 30)
        XCTAssertEqual(mesh.scalarLabel, ResultsColorQuantity.pressure.title)
        XCTAssertEqual(mesh.colormapStyle, .diverging)
        XCTAssertNotEqual(mesh.minScalar, mesh.maxScalar)
        XCTAssertEqual(mesh.maxScalar, -mesh.minScalar, accuracy: 1e-4)

        let xs = poly.points.map(\.x)
        let ys = poly.points.map(\.y)
        let zs = poly.points.map(\.z)
        let dx = (xs.max() ?? 0) - (xs.min() ?? 0)
        let dy = (ys.max() ?? 0) - (ys.min() ?? 0)
        let dz = (zs.max() ?? 0) - (zs.min() ?? 0)
        // Benchy-scale hull in metres (~0.06 m long), not a collapsed spike soup.
        XCTAssertGreaterThan(dx, 0.03)
        XCTAssertGreaterThan(dy, 0.01)
        XCTAssertGreaterThan(dz, 0.01)
    }

    private var sampleVTK: String {
        """
        # vtk DataFile Version 2.0
        sample
        ASCII
        DATASET POLYDATA
        POINTS 3 float
        0 0 0
        1 0 0
        0 1 0
        POLYGONS 1 4
        3 0 1 2
        POINT_DATA 3
        SCALARS p float 1
        LOOKUP_TABLE default
        10
        20
        30
        VECTORS U float
        3 4 0
        0 0 0
        0 0 0
        """
    }

    private var foamToVTKSample: String {
        """
        # vtk DataFile Version 2.0
        foamToVTK style
        ASCII
        DATASET POLYDATA
        POINTS 4 float
        0 0 0
        1 0 0
        1 1 0
        0 1 0
        POLYGONS 2 10
        4 0 1 2 3 4 0 1 2 3
        POINT_DATA 4
        FIELD attributes 2
        p 1 4 float
        1.5 2.5 3.5 4.5
        U 3 4 float
        3 4 0
        0 0 0
        0 0 0
        0 0 0
        """
    }

    private var streamlineVTK: String {
        """
        # vtk DataFile Version 2.0
        streamlines
        ASCII
        DATASET POLYDATA
        POINTS 4 float
        0 0 0
        1 0 0
        0 1 0
        1 1 0
        LINES 2 6
        2 0 1 2 2 3
        POINT_DATA 4
        VECTORS U float
        3 4 0
        0 0 0
        0 0 0
        0 0 0
        """
    }
}
