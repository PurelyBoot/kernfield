import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class STEPFaceCatalogTests: XCTestCase {
    func testSTEPFacesRemainSelectableAfterSTLTriangleReordering() throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/STEPFaceCatalog")
        let stl = directory.appendingPathComponent("box.stl")
        let msh = directory.appendingPathComponent("box.msh")
        let mesh = try STLAnalyzer().parseSTL(at: stl.path)
        let catalog = try STEPFaceCatalog.build(mshText: String(contentsOf: msh, encoding: .utf8),
                                                stlMesh: mesh, meshSHA256: GeometryFingerprint.sha256(at: stl))
        XCTAssertEqual(catalog.faces.count, 6)
        XCTAssertEqual(Set(catalog.faces.flatMap(\.triangleIndices)).count, mesh.triangleCount)
        XCTAssertTrue(catalog.faces.allSatisfy { !$0.triangleIndices.isEmpty })
        let first = try XCTUnwrap(catalog.faces.first)
        XCTAssertEqual(catalog.face(containing: first.triangleIndices[0])?.surfaceTag, first.surfaceTag)
        XCTAssertNotNil(STLFaceClusterer.region(from: mesh, triangleIndices: first.triangleIndices,
                                                cadFaceReference: first.reference)?.cadFaceReference)
        let reversedIndices = stride(from: mesh.indices.count - 3, through: 0, by: -3)
            .flatMap { Array(mesh.indices[$0..<($0 + 3)]) }
        let reordered = STLMesh(boundingBox: mesh.boundingBox, vertices: mesh.vertices, indices: reversedIndices)
        let rebuilt = try STEPFaceCatalog.build(mshText: String(contentsOf: msh, encoding: .utf8),
                                                stlMesh: reordered, meshSHA256: "reordered")
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: catalog.faces.map { ($0.surfaceTag, $0.reference) }),
                       Dictionary(uniqueKeysWithValues: rebuilt.faces.map { ($0.surfaceTag, $0.reference) }))
    }

    func testCatalogRejectsChangedWorkMesh() throws {
        let fixture = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/STEPFaceCatalog")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-catalog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stl = directory.appendingPathComponent("box.stl")
        try FileManager.default.copyItem(at: fixture.appendingPathComponent("box.stl"), to: stl)
        let mesh = try STLAnalyzer().parseSTL(at: stl.path)
        let catalog = try STEPFaceCatalog.build(
            mshText: String(contentsOf: fixture.appendingPathComponent("box.msh"), encoding: .utf8),
            stlMesh: mesh, meshSHA256: GeometryFingerprint.sha256(at: stl)
        )
        try JSONEncoder().encode(catalog).write(to: STEPFaceCatalog.sidecarURL(forSTL: stl))
        XCTAssertNotNil(try STEPFaceCatalog.load(forSTL: stl))
        try Data("changed".utf8).write(to: stl)
        XCTAssertNil(try STEPFaceCatalog.load(forSTL: stl))
    }
}
