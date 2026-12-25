//
//  CFDMeshQualityTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDMeshQualityTests: XCTestCase {
    /// Two unit cubes side by side, the second one stretched and sheared.
    private func writeCase(length: Double, shear: Double) throws -> String {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("quality-\(UUID().uuidString)")
        let folder = root.appendingPathComponent("constant/polyMesh")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        func write(_ name: String, _ body: String) throws {
            try "/* banner */\nFoamFile\n{\n    format      ascii;\n    class       x;\n}\n// * * * //\n\n\(body)\n".write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        var points: [String] = []
        for (x, dy) in [(0.0, 0.0), (1, 0), (1 + length, shear)] { for (y, z) in [(0.0, 0.0), (1, 0), (1, 1), (0, 1)] { points.append("(\(x) \(y + dy) \(z))") } }
        try write("points", "12\n(\n\(points.joined(separator: "\n"))\n)")
        let faces = [[4, 5, 6, 7], [0, 3, 2, 1], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7], [8, 9, 10, 11], [4, 5, 9, 8], [5, 6, 10, 9], [6, 7, 11, 10], [7, 4, 8, 11]]
        // Points run so that every normal leaves the owner.
        try write("faces", "11\n(\n" + faces.map { "4(" + $0.map(String.init).joined(separator: " ") + ")" }.joined(separator: "\n") + "\n)")
        try write("owner", "11(0 0 0 0 0 0 1 1 1 1 1)")
        try write("neighbour", "1{1}")
        try write("boundary", "2\n(\n    vehicle_a\n    {\n        type wall;\n        nFaces 5;\n        startFace 1;\n    }\n    xmax\n    {\n        type patch;\n        nFaces 5;\n        startFace 6;\n    }\n)")
        return root.path
    }

    func testQualityOfTwoCells() throws {
        let good = try OpenFOAMPolyMesh.read(casePath: writeCase(length: 1, shear: 0))
        XCTAssertEqual(good.patches.map(\.name), ["vehicle_a", "xmax"])
        let q = good.quality()
        XCTAssertEqual(q.nonOrthogonality[0], 0, accuracy: 1e-9); XCTAssertEqual(q.skewness[0], 0, accuracy: 1e-9)
        XCTAssertEqual(q.aspectRatio[1], 1, accuracy: 1e-9); XCTAssertEqual(q.volumeRatio[0], 1, accuracy: 1e-9)
        XCTAssertTrue(OpenFOAMMeshQualityPipeline.evaluate(q).report.isClean)

        // Centres (0.5, 0.5) and (1.05, 0.5 + s/2): the angle is known.
        let sheared = try OpenFOAMPolyMesh.read(casePath: writeCase(length: 0.1, shear: 2)).quality()
        XCTAssertEqual(sheared.nonOrthogonality[1], atan(1 / 0.55) * 180 / .pi, accuracy: 1e-6)
        XCTAssertEqual(sheared.volumeRatio[0], 0.1, accuracy: 1e-9)

        let (report, preview) = try OpenFOAMMeshQualityPipeline.run(casePath: writeCase(length: 0.004, shear: 0))
        XCTAssertEqual(report.counts, [0, 0, 1, 2])
        XCTAssertEqual(report.totalBadCells, 2)
        XCTAssertTrue(report.summary.contains("2"))
        XCTAssertEqual(preview?.indices.count, 5 * 6)
        XCTAssertEqual(preview?.overlayMeshes.first?.indices.count, 10 * 6)
        XCTAssertThrowsError(try OpenFOAMMeshQualityPipeline.run(casePath: "/nowhere"))
    }
}

final class CFDPressureSectionTests: XCTestCase {
    /// A flat plate in the x–y plane (span along y), flow +X, Cp = x on top
    /// (normal +Z) and −x below.
    func testSectionSplitsUpperAndLowerAndNormalisesChord() throws {
        var vertices: [SIMD3<Float>] = []
        var scalars: [Float] = []
        var indices: [UInt32] = []
        for (z, sign, flip) in [(Float(0.01), Float(1), false), (Float(-0.01), Float(-1), true)] {
            let base = UInt32(vertices.count)
            for (x, y) in [(Float(0), Float(0)), (2, 0), (2, 1), (0, 1)] {
                vertices.append(SIMD3(x, y, z))
                scalars.append(sign * x / 2)
            }
            let quads: [UInt32] = flip ? [0, 2, 1, 0, 3, 2] : [0, 1, 2, 0, 2, 3]
            indices += quads.map { $0 + base }
        }
        let mesh = ResultsMeshData(
            vertices: vertices, displacements: nil, scalars: scalars, indices: indices,
            scalarLabel: "Cp", scalarUnit: "", minScalar: -1, maxScalar: 1
        )
        let section = try XCTUnwrap(CFDPressureSection.compute(mesh: mesh, flowDirection: .plusX, spanFraction: 0.5))
        XCTAssertEqual(section.chordMetres, 2, accuracy: 1e-6)
        XCTAssertEqual(section.spanPosition, 0.5, accuracy: 1e-6)
        let upper = section.points.filter(\.isUpper)
        let lower = section.points.filter { !$0.isUpper }
        XCTAssertFalse(upper.isEmpty)
        XCTAssertFalse(lower.isEmpty)
        for point in upper { XCTAssertEqual(point.cp, point.chordFraction, accuracy: 1e-6) }
        for point in lower { XCTAssertEqual(point.cp, -point.chordFraction, accuracy: 1e-6) }

        // Flow −X puts the leading edge at the large-x end.
        let reversed = try XCTUnwrap(CFDPressureSection.compute(mesh: mesh, flowDirection: .minusX, spanFraction: 0.5))
        for point in reversed.points where point.isUpper {
            XCTAssertEqual(point.cp, 1 - point.chordFraction, accuracy: 1e-6)
        }
    }
}
