//
//  ExportFolderTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class ExportFolderTests: XCTestCase {
    func testExportsAreGroupedByModuleAndRun() throws {
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldExports-\(UUID().uuidString).kernfield", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: bundle) }

        let cfd = try ProjectExportNaming.exportsDirectory(projectBundleURL: bundle, category: .cfd, run: "Test-17_Test-17 V2")
        XCTAssertEqual(cfd.pathComponents.suffix(3), ["exports", "CFD", "Test-17_Test-17-V2"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: cfd.path))

        let topo = try ProjectExportNaming.exportsDirectory(projectBundleURL: bundle, category: .topologyOptimization)
        XCTAssertEqual(topo.pathComponents.suffix(2), ["exports", "Topo-Opt"])

        // Versions count per run folder, so each run starts at v001.
        let first = ProjectExportNaming.nextVersionedURL(directory: cfd, stem: "forces", ext: "csv")
        XCTAssertEqual(first.lastPathComponent, "forces_v001.csv")
    }
}
