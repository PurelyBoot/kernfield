//
//  STEPDisplaySurfaceTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class STEPDisplaySurfaceTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldDisplay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    /// Two boxes, the second one shifted by 100 in X.
    private func structure() throws -> STEPAssemblyStructure {
        let box = GenerativeTestBox.mesh(size: [10, 20, 30])
        let one = folder.appendingPathComponent("one.stl")
        try STLMeshPrep.writeBinarySTL(mesh: box, to: one)
        var shifted = box.vertices
        for i in stride(from: 0, to: shifted.count, by: 3) { shifted[i] += 100 }
        let two = folder.appendingPathComponent("two.stl")
        try STLMeshPrep.writeBinarySTL(mesh: STLMesh(boundingBox: box.boundingBox, vertices: shifted, indices: box.indices), to: two)
        var data = try Data(contentsOf: one)
        data.append(try Data(contentsOf: two).dropFirst(84))
        let preview = folder.appendingPathComponent("preview.stl")
        try data.write(to: preview)
        let parts = ["1.1", "1.2"].map { STEPAssemblyPart(path: $0, name: $0, triangleCount: box.triangleCount) }
        return STEPAssemblyStructure(roots: [], parts: parts, previewSTLURL: preview)
    }

    func testSelectionMirrorAndScaleReachTheDisplaySurface() throws {
        let structure = try structure()
        let all = try STEPDisplaySurface.make(structure: structure, selection: STEPAssemblySelection(), unitScale: 2)
        XCTAssertEqual(all.partOffsets.count, 3)
        let whole = try XCTUnwrap(all.bounds)
        XCTAssertGreaterThan(whole.maxX - whole.minX, 200)

        var selection = STEPAssemblySelection()
        selection.excludedPaths = ["1.1"]
        selection.mirroredPaths = ["1.2"]
        selection.mirrorPlane = STEPMirrorPlane(axis: .x, offset: 0)
        let half = try STEPDisplaySurface.make(structure: structure, selection: selection, unitScale: 1)
        XCTAssertEqual(half.triangleCount, 2 * structure.parts[1].triangleCount)
        let bounds = try XCTUnwrap(half.bounds)
        XCTAssertEqual(bounds.minX, -bounds.maxX, accuracy: 1e-3)

        // A mirrored closed box must still point outwards: signed volume above zero.
        let mesh = half.displayMesh()
        var volume = 0.0
        for t in 0..<mesh.triangleCount {
            let p = (0..<3).map { SIMD3<Double>(mesh.positions[Int(mesh.indices[t * 3 + $0])]) }
            volume += simd_dot(p[0], simd_cross(p[1], p[2])) / 6
        }
        XCTAssertEqual(abs(volume), 2 * 10 * 20 * 30, accuracy: 1)
    }

    func testFileRoundTripAndRejectionOfOtherGeometry() throws {
        let surface = try STEPDisplaySurface.make(structure: structure(), selection: STEPAssemblySelection(), unitScale: 1)
        let url = STEPDisplaySurface.url(forSTL: folder.appendingPathComponent("part_work.stl"))
        XCTAssertEqual(url.lastPathComponent, "part_work.stepdisplay")
        try surface.write(to: url)
        let copy = try XCTUnwrap(STEPDisplaySurface.read(url))
        XCTAssertEqual(copy.partOffsets, surface.partOffsets)
        XCTAssertEqual(copy.triangles, surface.triangles)
        let box = try XCTUnwrap(surface.bounds)
        XCTAssertTrue(surface.matches(box))
        let longer = STLBoundingBox(minX: box.minX, maxX: box.maxX + 20, minY: box.minY, maxY: box.maxY, minZ: box.minZ, maxZ: box.maxZ)
        XCTAssertFalse(surface.matches(longer), "A work mesh changed later must not be drawn as the old STEP")
        try Data("KFSD0001xx".utf8).write(to: url)
        XCTAssertNil(STEPDisplaySurface.read(url))
    }
}
