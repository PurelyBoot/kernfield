//
//  STLAnalyzerTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class STLAnalyzerTests: XCTestCase {
    func testPreviewColorsSelectedTrianglesWithoutDuplicatingGeometry() {
        let indices = Array(0..<15).map(UInt32.init)
        let partition = GeometryPreviewTrianglePartition.split(
            indices: indices, highlighted: [1, 3, 3, -1, 99]
        )
        XCTAssertEqual(partition.highlighted, [3, 4, 5, 9, 10, 11])
        XCTAssertEqual(partition.normal, [0, 1, 2, 6, 7, 8, 12, 13, 14])
        XCTAssertEqual(partition.normal.count + partition.highlighted.count, indices.count)
    }

    func testParseASCIISTLBoundingBox() throws {
        let stl = """
        solid cube
          facet normal 0 0 0
            outer loop
              vertex 0 0 0
              vertex 10 0 0
              vertex 0 20 0
            endloop
          endfacet
          facet normal 0 0 0
            outer loop
              vertex 0 0 0
              vertex 0 20 0
              vertex 0 0 30
            endloop
          endfacet
        endsolid cube
        """

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-test-\(UUID().uuidString).stl")
        try stl.write(to: url, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: url) }

        let mesh = try STLAnalyzer().parseSTL(at: url.path)
        XCTAssertEqual(mesh.boundingBox.length, 10, accuracy: 1e-9)
        XCTAssertEqual(mesh.boundingBox.width, 20, accuracy: 1e-9)
        XCTAssertEqual(mesh.boundingBox.height, 30, accuracy: 1e-9)
        XCTAssertEqual(mesh.triangleCount, 2)
    }
}
