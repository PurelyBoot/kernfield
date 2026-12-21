//
//  GeometryFileCleanupTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class GeometryFileCleanupTests: XCTestCase {
    private var bundle: URL!

    override func setUpWithError() throws {
        bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldCleanup-\(UUID().uuidString).kernfield", isDirectory: true)
        _ = try ProjectExportNaming.geometryDirectory(projectBundleURL: bundle)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: bundle) }

    private func write(_ names: String...) throws {
        for name in names { try Data("x".utf8).write(to: bundle.appendingPathComponent("geometry/" + name)) }
    }

    private func step(_ mesh: String, master: String = "geometry/car.stp") -> GeometryReference {
        GeometryReference(displayName: mesh, relativePath: "geometry/" + mesh, formatHint: "step", masterRelativePath: master)
    }

    private func names(_ reference: GeometryReference, remaining: [GeometryReference] = [], cad: [String] = []) -> [String] {
        GeometryFileCleanup.removableFiles(of: reference, remaining: remaining, cadSourcePaths: cad, bundleURL: bundle)
            .map(\.lastPathComponent).sorted()
    }

    func testMeshMasterVoxelAndFaceCatalogBelongToTheGeometry() throws {
        try write("car_work_v001.stl", "car_work_v001.faces.json", "car.stp", "car.voxels", "car_v001.gcode", "unrelated.stl")
        var reference = step("car_work_v001.stl")
        reference.voxelRelativePath = "geometry/car.voxels"
        reference.toolpathRelativePath = "geometry/car_v001.gcode"
        XCTAssertEqual(names(reference), ["car.stp", "car.voxels", "car_v001.gcode", "car_work_v001.faces.json", "car_work_v001.stl"])
    }

    func testSharedMasterStaysUntilTheLastMeshIsRemoved() throws {
        try write("car_work_v001.stl", "car_work_v002.stl", "car.stp")
        let first = step("car_work_v001.stl"), second = step("car_work_v002.stl", master: "geometry/CAR.stp")
        XCTAssertEqual(names(first, remaining: [second]), ["car_work_v001.stl"])
        XCTAssertEqual(names(first), ["car.stp", "car_work_v001.stl"])
    }

    func testSTEPOfACADBodyStays() throws {
        try write("car_work_v001.stl", "car.stp")
        XCTAssertEqual(names(step("car_work_v001.stl"), cad: ["geometry/car.stp"]), ["car_work_v001.stl"])
    }

    func testFilesOutsideTheGeometryFolderAreNeverTouched() throws {
        let external = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).stl")
        try Data("x".utf8).write(to: external)
        defer { try? FileManager.default.removeItem(at: external) }
        try Data("{}".utf8).write(to: bundle.appendingPathComponent("project.json"))
        XCTAssertEqual(names(GeometryReference(displayName: "a", relativePath: external.path)), [])
        XCTAssertEqual(names(GeometryReference(displayName: "b", relativePath: "geometry/../project.json")), [])
        XCTAssertEqual(names(GeometryReference(displayName: "c", relativePath: "geometry")), [])
        // A link inside geometry/ must not lead to deleting its target.
        try FileManager.default.createSymbolicLink(at: bundle.appendingPathComponent("geometry/link.stl"), withDestinationURL: external)
        XCTAssertEqual(names(GeometryReference(displayName: "d", relativePath: "geometry/link.stl")), [])
    }

    func testFailedDisposalIsReportedAndTheEntryIsStillGone() throws {
        try write("part.stl")
        let model = WorkbenchModel()
        model.projectBundleURL = bundle
        model.project = .blank(named: "Cleanup")
        let reference = GeometryReference(displayName: "Part", relativePath: "geometry/part.stl", formatHint: "stl")
        model.project.geometryReferences = [reference]
        model.disposeGeometryFile = { _ in throw CocoaError(.fileWriteNoPermission) }
        model.removeGeometryReference(reference)
        XCTAssertTrue(model.project.geometryReferences.isEmpty)
        XCTAssertTrue(model.statusMessage.contains("part.stl"), model.statusMessage)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.appendingPathComponent("geometry/part.stl").path))
    }
}
