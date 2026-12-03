//
//  ProjectExportNamingTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class ProjectExportNamingTests: XCTestCase {
    func testNextVersionIncrements() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-export-naming-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let first = ProjectExportNaming.nextVersionedURL(directory: dir, stem: "crane-topo-opt", ext: "stl")
        XCTAssertEqual(first.lastPathComponent, "crane-topo-opt_v001.stl")
        try Data().write(to: first)

        let second = ProjectExportNaming.nextVersionedURL(directory: dir, stem: "crane-topo-opt", ext: "stl")
        XCTAssertEqual(second.lastPathComponent, "crane-topo-opt_v002.stl")
    }

    func testSanitizeStem() {
        XCTAssertEqual(ProjectExportNaming.sanitizeStem(" My Crane: v1 "), "My-Crane-v1")
    }

    func testFacetedSTEPWriterEmitsHeader() throws {
        let mesh = STLMesh(
            boundingBox: STLBoundingBox(minX: 0, maxX: 1, minY: 0, maxY: 1, minZ: 0, maxZ: 1),
            vertices: [
                0, 0, 0,
                1, 0, 0,
                0, 1, 0
            ],
            indices: [0, 1, 2]
        )
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-facet-\(UUID().uuidString).step")
        defer { try? FileManager.default.removeItem(at: url) }
        try FacetedSTEPWriter.write(mesh: mesh, to: url, name: "unit-tri")
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("ISO-10303-21"))
        XCTAssertTrue(text.contains("TRIANGULATED_FACE"))
        XCTAssertTrue(text.contains("COORDINATES_LIST"))
    }
}
