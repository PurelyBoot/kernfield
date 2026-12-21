//
//  GeometryImportSyncTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class GeometryImportSyncTests: XCTestCase {
    func testSmoothedTopologyResultActivatesInProjectAfterExport() async throws {
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldTopoFEM-\(UUID().uuidString).kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }

        let model = WorkbenchModel()
        model.projectBundleURL = bundle
        model.project = .blank(named: "Topology")
        let solid = VoxelSolid(nx: 4, ny: 4, nz: 4,
                               minX: 0, minY: 0, minZ: 0,
                               dx: 1, dy: 1, dz: 1,
                               solid: Array(repeating: true, count: 64))
        model.cachedImportedVoxelSolid = solid
        model.topoDensityField = Array(repeating: 1, count: 64)

        await model.sendTopologyResultToFEM()

        XCTAssertFalse(model.isComputeBusy)
        XCTAssertEqual(model.project.geometryReferences.count, 1, model.statusMessage)
        XCTAssertEqual(model.project.geometryReferences.first?.relativePath,
                       "geometry/Topology-topo-opt_v001.stl")
        XCTAssertEqual(model.project.activeGeometryID, model.project.geometryReferences.first?.id)
        XCTAssertEqual(model.selection, .module("fem.calculix"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: model.importedGeometryPath))
        let saved = try ProjectStore().load(from: bundle)
        XCTAssertEqual(saved.activeGeometryID, model.project.activeGeometryID)
    }

    func testSplitAndRemoveObjectInProject() async throws {
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldSplitModel-\(UUID().uuidString).kernfield", isDirectory: true)
        let geometry = try ProjectExportNaming.geometryDirectory(projectBundleURL: bundle)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let source = geometry.appendingPathComponent("two.stl")
        try """
        solid a
          facet normal 0 0 1
            outer loop
              vertex 0 0 0
              vertex 1 0 0
              vertex 0 1 0
            endloop
          endfacet
          facet normal 0 0 1
            outer loop
              vertex 10 0 0
              vertex 11 0 0
              vertex 10 1 0
            endloop
          endfacet
        endsolid a
        """.write(to: source, atomically: true, encoding: .utf8)
        let model = WorkbenchModel()
        model.projectBundleURL = bundle
        model.project = .blank(named: "Split")
        let mesh = try STLAnalyzer().parseSTL(at: source.path)
        model.applyImportedGeometry(
            .init(sourceURL: source, storedURL: source, relativePath: "geometry/two.stl", formatHint: "stl", boundingBox: mesh.boundingBox, triangleCount: mesh.triangleCount),
            projectBundleURL: bundle
        )
        let reference = try XCTUnwrap(model.project.geometryReferences.first)
        model.separateGeometryObjects(reference)
        for _ in 0..<100 where model.isGeometrySplitBusy {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertFalse(model.isGeometrySplitBusy)
        XCTAssertEqual(model.project.geometryReferences.count, 2, model.statusMessage)
        XCTAssertNotNil(model.project.activeGeometryID)
        let first = try XCTUnwrap(model.project.geometryReferences.first)
        model.disposeGeometryFile = { try FileManager.default.removeItem(at: $0) }
        let removedFile = bundle.appendingPathComponent(first.relativePath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: removedFile.path))
        model.removeGeometryReference(first)
        XCTAssertEqual(model.project.geometryReferences.count, 1, model.statusMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: removedFile.path))
        let other = try XCTUnwrap(model.project.geometryReferences.first)
        XCTAssertTrue(FileManager.default.fileExists(atPath: bundle.appendingPathComponent(other.relativePath).path))
    }

    func testSeparatingImportedSTLCreatesIndependentRemovableReferences() throws {
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldSplit-\(UUID().uuidString).kernfield", isDirectory: true)
        let geometry = try ProjectExportNaming.geometryDirectory(projectBundleURL: bundle)
        defer { try? FileManager.default.removeItem(at: bundle) }
        let source = geometry.appendingPathComponent("two-parts.stl")
        try """
        solid a
          facet normal 0 0 1
            outer loop
              vertex 0 0 0
              vertex 1 0 0
              vertex 0 1 0
            endloop
          endfacet
          facet normal 0 0 1
            outer loop
              vertex 10 0 0
              vertex 11 0 0
              vertex 10 1 0
            endloop
          endfacet
        endsolid a
        """.write(to: source, atomically: true, encoding: .utf8)
        let reference = GeometryReference(displayName: "two-parts.stl", relativePath: "geometry/two-parts.stl", formatHint: "stl")

        let parts = try GeometryImportService().separateObjects(in: reference, bundleURL: bundle)
        XCTAssertEqual(parts.count, 2)
        XCTAssertNotEqual(parts[0].id, parts[1].id)
        XCTAssertEqual(parts.map(\.formatHint), ["stl", "stl"])
        for part in parts {
            let file = bundle.appendingPathComponent(part.relativePath)
            XCTAssertEqual(try STLAnalyzer().parseSTL(at: file.path).triangleCount, 1)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))

        let stepReference = GeometryReference(
            displayName: "assembly.step", relativePath: "geometry/two-parts.stl",
            formatHint: "step", masterRelativePath: "geometry/assembly.step"
        )
        let stepParts = try GeometryImportService().separateObjects(in: stepReference, bundleURL: bundle)
        XCTAssertEqual(stepParts.count, 2)
        XCTAssertTrue(stepParts.allSatisfy { $0.masterRelativePath == nil })
    }

    func testApplyImportedGeometryUpdatesProjectCount() throws {
        let model = WorkbenchModel()
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldGeom-\(UUID().uuidString).kernfield", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }

        model.projectBundleURL = bundle
        model.project = EngineeringProject.blank(named: "Sync")

        let stlURL = bundle.appendingPathComponent("geometry/part.stl")
        try FileManager.default.createDirectory(at: stlURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try """
        solid t
          facet normal 0 0 0
            outer loop
              vertex 0 0 0
              vertex 1 0 0
              vertex 0 1 0
            endloop
          endfacet
        endsolid t
        """.write(to: stlURL, atomically: true, encoding: .utf8)

        let box = try STLAnalyzer().analyzeSTL(at: stlURL.path)
        let imported = ImportedGeometry(
            sourceURL: stlURL,
            storedURL: stlURL,
            relativePath: "geometry/part.stl",
            formatHint: "stl",
            boundingBox: box,
            triangleCount: 1
        )

        model.applyImportedGeometry(imported, projectBundleURL: bundle)

        XCTAssertEqual(model.project.geometryReferences.count, 1)
        XCTAssertEqual(model.project.geometryReferences.first?.displayName, "part.stl")
        XCTAssertFalse(model.importedGeometryPath.isEmpty)
    }
}
