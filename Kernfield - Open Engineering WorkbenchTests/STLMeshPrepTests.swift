//
//  STLMeshPrepTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class STLMeshPrepTests: XCTestCase {
    func testSeparateDisconnectedTriangleShells() {
        let mesh = STLMesh(
            boundingBox: .init(minX: 0, maxX: 11, minY: 0, maxY: 1, minZ: 0, maxZ: 0),
            vertices: [
                0,0,0, 1,0,0, 0,1,0,
                1,0,0, 1,1,0, 0,1,0,
                10,0,0, 11,0,0, 10,1,0
            ],
            indices: Array(0..<9).map(UInt32.init)
        )
        let parts = STLObjectSeparator.separate(mesh)
        XCTAssertEqual(parts.map(\.triangleCount), [2, 1])
        XCTAssertEqual(parts[0].boundingBox.maxX, 1)
        XCTAssertEqual(parts[1].boundingBox.minX, 10)
    }

    func testVoxelShellProducesTrianglesForDenseMesh() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldSTLPrep-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        // Build a synthetic dense box STL (> threshold) as binary.
        let source = temporary.appendingPathComponent("dense.stl")
        try writeBoxSTL(to: source, divisions: 50)

        let mesh = try STLAnalyzer().parseSTL(at: source.path)
        XCTAssertGreaterThanOrEqual(mesh.triangleCount, 25_000)

        let out = temporary.appendingPathComponent("voxel.stl")
        let count = try STLMeshPrep.writeMeshReadyBinarySTL(
            from: source,
            to: out,
            targetEdgeMillimetres: 5,
            denseTriangleThreshold: 25_000
        )
        XCTAssertGreaterThan(count.triangleCount, 0)
        XCTAssertTrue(count.usedVoxelization)
        XCTAssertNotNil(count.voxelSolid)
        XCTAssertLessThan(count.triangleCount, mesh.triangleCount)

        let voxel = try STLAnalyzer().parseSTL(at: out.path)
        XCTAssertEqual(voxel.triangleCount, count.triangleCount)
    }

    func testForceVoxelizationForSparseCAD() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldSTLPrepSparse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        let source = temporary.appendingPathComponent("sparse.stl")
        try writeBoxSTL(to: source, divisions: 2)
        let mesh = try STLAnalyzer().parseSTL(at: source.path)
        XCTAssertLessThan(mesh.triangleCount, 25_000)

        let out = temporary.appendingPathComponent("forced.stl")
        let healedOnly = try STLMeshPrep.writeMeshReadyBinarySTL(
            from: source,
            to: out,
            targetEdgeMillimetres: 2,
            denseTriangleThreshold: 25_000
        )
        XCTAssertFalse(healedOnly.usedVoxelization)

        let forced = try STLMeshPrep.writeMeshReadyBinarySTL(
            from: source,
            to: out,
            targetEdgeMillimetres: 2,
            denseTriangleThreshold: 0
        )
        XCTAssertTrue(forced.usedVoxelization)
        XCTAssertNotNil(forced.voxelSolid)
        XCTAssertGreaterThan(forced.voxelSolid?.solidCellCount ?? 0, 0)
    }

    func testEffectiveCellRespectsAxisCap() {
        let box = STLBoundingBox(minX: 0, maxX: 60, minY: 0, maxY: 30, minZ: 0, maxZ: 48)
        let fine = STLMeshPrep.effectiveCellMillimetres(boundingBox: box, requestedMillimetres: 0.1)
        XCTAssertGreaterThan(fine, 0.15)
        XCTAssertLessThan(fine, 0.3)
        let coarse = STLMeshPrep.effectiveCellMillimetres(boundingBox: box, requestedMillimetres: 4)
        XCTAssertEqual(coarse, 4, accuracy: 0.05)
    }

    /// One huge CAD triangle must paint a continuous strip of voxels (old 7-point sampler left gaps).
    func testLargeTriangleRasterizesContinuously() throws {
        let verts: [Float] = [
            0, 0, 0,
            100, 0, 0,
            0, 40, 0
        ]
        let mesh = STLMesh(
            boundingBox: STLBoundingBox(minX: 0, maxX: 100, minY: 0, maxY: 40, minZ: -1, maxZ: 1),
            vertices: verts,
            indices: [0, 1, 2]
        )
        let solid = try STLMeshPrep.voxelize(mesh: mesh, cellSizeMillimetres: 5, maxCellsPerAxis: 80)
        XCTAssertGreaterThan(solid.solidCellCount, 30)

        // Along the long edge (x), occupancy should be nearly contiguous — no multi-cell gaps.
        var columnsHit = 0
        for x in 0..<solid.nx {
            var any = false
            for y in 0..<solid.ny {
                for z in 0..<solid.nz where solid.solid[solid.index(x, y, z)] {
                    any = true
                }
            }
            if any { columnsHit += 1 }
        }
        XCTAssertGreaterThanOrEqual(columnsHit, solid.nx / 2)
    }

    func testThinBridgeStaysConnected() throws {
        // Two cubes linked by a 1-cell-wide bridge — must remain one component after voxelize of an STL shell.
        // Build as an explicit solid and round-trip via shell STL → voxelize to stress rasterization.
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldBridge-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        // Solid dumbbell: 10×4×4 mm + 10×4×4 mm with 8×2×2 bridge.
        var flags = [Bool](repeating: false, count: 20 * 6 * 6)
        func set(_ x: Int, _ y: Int, _ z: Int) {
            flags[(z * 6 + y) * 20 + x] = true
        }
        for z in 1..<5 {
            for y in 1..<5 {
                for x in 1..<5 { set(x, y, z) }
                for x in 15..<19 { set(x, y, z) }
            }
        }
        for z in 2..<4 {
            for y in 2..<4 {
                for x in 5..<15 { set(x, y, z) }
            }
        }
        let solid = VoxelSolid(
            nx: 20, ny: 6, nz: 6,
            minX: 0, minY: 0, minZ: 0,
            dx: 1, dy: 1, dz: 1,
            solid: flags
        )
        let shellURL = temporary.appendingPathComponent("bridge.stl")
        _ = try STLMeshPrep.writeVoxelShellBinarySTL(
            solid: solid,
            sourceBounds: STLBoundingBox(minX: 0, maxX: 20, minY: 0, maxY: 6, minZ: 0, maxZ: 6),
            to: shellURL
        )
        let mesh = try STLAnalyzer().parseSTL(at: shellURL.path)
        let again = try STLMeshPrep.voxelize(mesh: mesh, cellSizeMillimetres: 1, maxCellsPerAxis: 80)
        XCTAssertEqual(again.keepingLargestConnectedComponent().solidCellCount, again.solidCellCount)
        XCTAssertGreaterThan(again.solidCellCount, 80)
    }

    private func writeBoxSTL(to url: URL, divisions: Int) throws {
        // Unit cube subdivided on each face → 6 * 2 * n * n triangles.
        var triangles: [((Float, Float, Float), (Float, Float, Float), (Float, Float, Float))] = []
        let n = max(divisions, 1)
        let step = Float(1.0 / Double(n))

        func addFace(
            _ origin: (Float, Float, Float),
            _ u: (Float, Float, Float),
            _ v: (Float, Float, Float)
        ) {
            for i in 0..<n {
                for j in 0..<n {
                    let fi = Float(i), fj = Float(j)
                    let p00: (Float, Float, Float) = (
                        origin.0 + u.0 * fi * step + v.0 * fj * step,
                        origin.1 + u.1 * fi * step + v.1 * fj * step,
                        origin.2 + u.2 * fi * step + v.2 * fj * step
                    )
                    let p10: (Float, Float, Float) = (
                        origin.0 + u.0 * (fi + 1) * step + v.0 * fj * step,
                        origin.1 + u.1 * (fi + 1) * step + v.1 * fj * step,
                        origin.2 + u.2 * (fi + 1) * step + v.2 * fj * step
                    )
                    let p01: (Float, Float, Float) = (
                        origin.0 + u.0 * fi * step + v.0 * (fj + 1) * step,
                        origin.1 + u.1 * fi * step + v.1 * (fj + 1) * step,
                        origin.2 + u.2 * fi * step + v.2 * (fj + 1) * step
                    )
                    let p11: (Float, Float, Float) = (
                        origin.0 + u.0 * (fi + 1) * step + v.0 * (fj + 1) * step,
                        origin.1 + u.1 * (fi + 1) * step + v.1 * (fj + 1) * step,
                        origin.2 + u.2 * (fi + 1) * step + v.2 * (fj + 1) * step
                    )
                    triangles.append((p00, p10, p11))
                    triangles.append((p00, p11, p01))
                }
            }
        }

        addFace((0, 0, 0), (1, 0, 0), (0, 1, 0)) // z=0
        addFace((0, 0, 1), (1, 0, 0), (0, 1, 0)) // z=1
        addFace((0, 0, 0), (1, 0, 0), (0, 0, 1)) // y=0
        addFace((0, 1, 0), (1, 0, 0), (0, 0, 1)) // y=1
        addFace((0, 0, 0), (0, 1, 0), (0, 0, 1)) // x=0
        addFace((1, 0, 0), (0, 1, 0), (0, 0, 1)) // x=1

        var vertices: [Float] = []
        var indices: [UInt32] = []
        for tri in triangles {
            let base = UInt32(vertices.count / 3)
            vertices.append(contentsOf: [
                tri.0.0, tri.0.1, tri.0.2,
                tri.1.0, tri.1.1, tri.1.2,
                tri.2.0, tri.2.1, tri.2.2
            ])
            indices.append(contentsOf: [base, base + 1, base + 2])
        }
        let mesh = STLMesh(
            boundingBox: STLBoundingBox(minX: 0, maxX: 1, minY: 0, maxY: 1, minZ: 0, maxZ: 1),
            vertices: vertices,
            indices: indices
        )
        try STLMeshPrep.writeBinarySTL(mesh: mesh, to: url)
    }
}
