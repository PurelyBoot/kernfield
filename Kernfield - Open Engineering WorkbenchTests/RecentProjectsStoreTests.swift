//
//  RecentProjectsStoreTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class RecentProjectsStoreTests: XCTestCase {
    private let key = "kernfield.recentProjects"

    override func setUp() {
        super.setUp()
        UserDefaults.standard.removeObject(forKey: key)
    }

    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: key)
        super.tearDown()
    }

    func testRecordAndLoadFiltersMissing() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-recent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let bundle = dir.appendingPathComponent("Demo.kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)

        RecentProjectsStore.record(name: "Demo", bundleURL: bundle)
        let loaded = RecentProjectsStore.load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.name, "Demo")

        try FileManager.default.removeItem(at: bundle)
        XCTAssertTrue(RecentProjectsStore.load().isEmpty)
    }

    func testKeepsOnlyThreeNewestProjects() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-recent-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        for number in 1...4 {
            let bundle = root.appendingPathComponent("Project-\(number).kernfield", isDirectory: true)
            try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
            RecentProjectsStore.record(name: "Project \(number)", bundleURL: bundle)
        }

        XCTAssertEqual(RecentProjectsStore.load().map(\.name), ["Project 4", "Project 3", "Project 2"])
    }
}
