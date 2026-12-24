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
}
