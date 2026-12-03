//
//  CaseArchiveSafetyTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CaseArchiveSafetyTests: XCTestCase {
    func testUnsafeArchiveLocationsAreRejected() {
        let working = URL(fileURLWithPath: "/Users/someone/Library/Application Support/Kernfield/temp@Kernfield")
        XCTAssertFalse(ManagedCaseWorkspace.isSafeArchive(working, workingRoot: working))
        XCTAssertFalse(ManagedCaseWorkspace.isSafeArchive(working.appendingPathComponent("archive"), workingRoot: working))
        XCTAssertFalse(ManagedCaseWorkspace.isSafeArchive(URL(fileURLWithPath: "/tmp/kernfield-cases"), workingRoot: working))
        XCTAssertFalse(ManagedCaseWorkspace.isSafeArchive(URL(fileURLWithPath: "/private/tmp/kernfield-cases"), workingRoot: working))
        XCTAssertTrue(ManagedCaseWorkspace.isSafeArchive(
            URL(fileURLWithPath: "/Users/someone/Library/Application Support/Kernfield/archive@Kernfield"), workingRoot: working))
        XCTAssertTrue(ManagedCaseWorkspace.isSafeArchive(URL(fileURLWithPath: "/Volumes/External/Kernfield"), workingRoot: working))
    }

    /// Regression: archive == working folder used to compare a case with itself and delete it.
    func testArchivingIntoTheWorkingFolderNeverDeletesTheCase() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldArchiveSafety-\(UUID().uuidString)")
        let working = root.appendingPathComponent("working")
        let fallback = root.appendingPathComponent("fallback-archive")
        defer { try? FileManager.default.removeItem(at: root) }
        let caseURL = working.appendingPathComponent("Wing_V1")
        try FileManager.default.createDirectory(at: caseURL.appendingPathComponent("system"), withIntermediateDirectories: true)
        try "result".write(to: caseURL.appendingPathComponent("system/controlDict"), atomically: true, encoding: .utf8)

        let workspace = ManagedCaseWorkspace(archivePath: working.path, workingRoot: working, defaultArchiveRoot: fallback)
        XCTAssertEqual(workspace.archiveRoot.lastPathComponent, "fallback-archive")
        let archived = try workspace.archiveCase(at: caseURL.path)
        XCTAssertEqual(try String(contentsOf: archived.appendingPathComponent("system/controlDict"), encoding: .utf8), "result")
    }
}
