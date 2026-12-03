//
//  AeroVariantGeometryTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Variant STL via voxel mask on the reference body of docs/AERO_VARIANTS.md §5:
//  base 100×100×20 mm, remove cylinder Ø20×10, add cube 10³ outside the base.
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class AeroVariantGeometryTests: XCTestCase {
    /// Closed box STL [0,a]×[0,b]×[0,c] with outward normals (12 triangles).
    private func boxMesh(_ a: Float, _ b: Float, _ c: Float) -> STLMesh {
        let v: [Float] = [0, 0, 0, a, 0, 0, a, b, 0, 0, b, 0,
                          0, 0, c, a, 0, c, a, b, c, 0, b, c]
        let i: [UInt32] = [0, 2, 1, 0, 3, 2,  4, 5, 6, 4, 6, 7,
                           0, 1, 5, 0, 5, 4,  3, 7, 6, 3, 6, 2,
                           0, 4, 7, 0, 7, 3,  1, 2, 6, 1, 6, 5]
        return STLMesh(boundingBox: STLBoundingBox(minX: 0, maxX: Double(a), minY: 0, maxY: Double(b), minZ: 0, maxZ: Double(c)),
                       vertices: v, indices: i)
    }

    private func referenceStudy() -> (AeroVariantStudy, AeroDesignVariant) {
        let pocket = AeroMaterialEdit(name: "Pocket", kind: .remove,
                                      shape: .cylinder(axis: .z, radiusMm: 10, lengthMm: 10),
                                      centerMm: AeroVec3(x: 50, y: 50, z: 15))
        let fin = AeroMaterialEdit(name: "Fin", kind: .add,
                                   shape: .box(sizeMm: AeroVec3(x: 10, y: 10, z: 10)),
                                   centerMm: AeroVec3(x: 105, y: 50, z: 10))
        let variant = AeroDesignVariant(name: "Pocket + fin", edits: [pocket, fin])
        let study = AeroVariantStudy(
            name: "Plate", baseGeometryFingerprint: "",
            baseBounds: AeroBox(min: AeroVec3(x: 0, y: 0, z: 0), max: AeroVec3(x: 100, y: 100, z: 20)),
            baseVolumeMm3: 200_000, densityKgM3: 2_700, variants: [variant])
        return (study, variant)
    }

    func testBaseVoxelizationIsExactForAGridAlignedBox() throws {
        let base = try AeroVariantGeometry.baseSolid(mesh: boxMesh(100, 100, 20), cellSizeMillimetres: 1)
        let cells = base.solid.reduce(0) { $1 ? $0 + 1 : $0 }
        XCTAssertEqual(Double(cells) * base.dx * base.dy * base.dz, 200_000, accuracy: 1e-6)
        let empty = try AeroVariantGeometry.build(AeroDesignVariant(name: "Base"), base: base)
        XCTAssertEqual(AeroVariantGeometry.enclosedVolume(empty.mesh), 200_000, accuracy: 1)
    }

    func testVariantSTLMatchesModelVolumeAndIsClosed() throws {
        let (study, variant) = referenceStudy()
        XCTAssertFalse(AeroVariantModel.validate(variant, study: study).contains { $0.severity == .error })
        let base = try AeroVariantGeometry.baseSolid(mesh: boxMesh(100, 100, 20), cellSizeMillimetres: 1)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("variant.stl")
        let (result, sha) = try AeroVariantGeometry.writeSTL(variant, base: base, to: url)

        // Analytic model: 200000 − 1000π + 1000 = 197858.41 mm³. The voxel
        // cylinder is stair-stepped at 1 mm → 0.1 % tolerance on the total.
        let expected = AeroVariantModel.evaluate(variant, study: study).volumeMm3
        XCTAssertEqual(expected, 197_858.4073, accuracy: 1e-3)
        XCTAssertEqual(result.volumeMm3, expected, accuracy: 0.001 * expected)
        // The cube is grid aligned and lies outside the base: exactly 1000 mm³.
        let cubeCells = (100..<110).reduce(0) { sum, x in
            sum + (45..<55).reduce(0) { s2, y in
                s2 + (5..<15).reduce(0) { s3, z in
                    let ix = Int(((Double(x) + 0.5) - result.solid.minX) / result.solid.dx)
                    let iy = Int(((Double(y) + 0.5) - result.solid.minY) / result.solid.dy)
                    let iz = Int(((Double(z) + 0.5) - result.solid.minZ) / result.solid.dz)
                    return s3 + (result.solid.solid[result.solid.index(ix, iy, iz)] ? 1 : 0)
                }
            }
        }
        XCTAssertEqual(cubeCells, 1_000)

        // Written file: read back, bounds grew to the fin, surface is closed
        // and outward oriented (divergence volume = voxel volume).
        let read = try STLAnalyzer().parseSTL(at: url.path)
        XCTAssertEqual(read.boundingBox.maxX, 110, accuracy: 1e-4)
        XCTAssertEqual(read.boundingBox.minX, 0, accuracy: 1e-4)
        XCTAssertEqual(read.boundingBox.maxZ, 20, accuracy: 1e-4)
        XCTAssertEqual(AeroVariantGeometry.enclosedVolume(read), result.volumeMm3, accuracy: 1e-3 * result.volumeMm3)
        var edges: [String: Int] = [:]
        for t in 0..<read.triangleCount {
            let p = (0..<3).map { k -> String in
                let o = Int(read.indices[t * 3 + k]) * 3
                return "\(read.vertices[o]),\(read.vertices[o + 1]),\(read.vertices[o + 2])"
            }
            for (a, b) in [(p[0], p[1]), (p[1], p[2]), (p[2], p[0])] {
                edges[a < b ? a + "|" + b : b + "|" + a, default: 0] += 1
            }
        }
        XCTAssertTrue(edges.values.allSatisfy { $0 % 2 == 0 }, "open edges in variant STL")

        // Deterministic fingerprint; a different variant gives a different file.
        XCTAssertEqual(sha.count, 64)
        let url2 = dir.appendingPathComponent("variant-again.stl")
        XCTAssertEqual(try AeroVariantGeometry.writeSTL(variant, base: base, to: url2).sha256, sha)
        var other = variant
        other.edits.removeLast()
        let url3 = dir.appendingPathComponent("other.stl")
        XCTAssertNotEqual(try AeroVariantGeometry.writeSTL(other, base: base, to: url3).sha256, sha)
    }

    func testGuardsForBadInput() throws {
        XCTAssertThrowsError(try AeroVariantGeometry.baseSolid(mesh: boxMesh(10, 10, 10), cellSizeMillimetres: 0))
        let base = try AeroVariantGeometry.baseSolid(mesh: boxMesh(10, 10, 10), cellSizeMillimetres: 1)
        let wipe = AeroDesignVariant(name: "Wipe", edits: [
            AeroMaterialEdit(name: "All", kind: .remove, shape: .box(sizeMm: AeroVec3(x: 20, y: 20, z: 20)),
                             centerMm: AeroVec3(x: 5, y: 5, z: 5))])
        XCTAssertThrowsError(try AeroVariantGeometry.build(wipe, base: base)) {
            XCTAssertEqual($0 as? AeroVariantGeometryError, .emptyVariant)
        }
        let huge = AeroDesignVariant(name: "Huge", edits: [
            AeroMaterialEdit(name: "Far", kind: .add, shape: .box(sizeMm: AeroVec3(x: 1, y: 1, z: 1)),
                             centerMm: AeroVec3(x: 1e5, y: 1e5, z: 1e5))])
        XCTAssertThrowsError(try AeroVariantGeometry.apply(huge, to: base))
    }
}
