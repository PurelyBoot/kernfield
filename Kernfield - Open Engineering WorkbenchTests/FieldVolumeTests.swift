//
//  FieldVolumeTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class FieldVolumeTests: XCTestCase {
    /// n³ hexahedra over the unit cube; point numbers are shuffled so that no
    /// diagonal choice works by accident.
    static func cube(_ n: Int, shuffled: Bool = true, field: (SIMD3<Float>) -> Float) -> FieldVolume {
        let m = n + 1
        var order = Array(0..<(m * m * m))
        if shuffled {
            var seed: UInt64 = 7
            for i in stride(from: order.count - 1, to: 0, by: -1) {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                order.swapAt(i, Int(seed >> 33) % (i + 1))
            }
        }
        var points = [SIMD3<Float>](repeating: .zero, count: order.count)
        for z in 0..<m { for y in 0..<m { for x in 0..<m { points[order[x + m * (y + m * z)]] = SIMD3(Float(x), Float(y), Float(z)) / Float(n) } } }
        var corners: [Int32] = [], starts: [Int32] = [0]
        for z in 0..<n { for y in 0..<n { for x in 0..<n {
            func id(_ i: Int, _ j: Int, _ k: Int) -> Int32 { Int32(order[x + i + m * (y + j + m * (z + k))]) }
            let hex = [id(0, 0, 0), id(1, 0, 0), id(1, 1, 0), id(0, 1, 0), id(0, 0, 1), id(1, 0, 1), id(1, 1, 1), id(0, 1, 1)]
            if (x + y) % 3 == 0 {
                // Whole columns of wedges, so faces match: neighbours have to agree on the quads.
                corners += [hex[0], hex[1], hex[2], hex[4], hex[5], hex[6]]; starts.append(Int32(corners.count))
                corners += [hex[0], hex[2], hex[3], hex[4], hex[6], hex[7]]; starts.append(Int32(corners.count))
            } else {
                corners += hex; starts.append(Int32(corners.count))
            }
        } } }
        return FieldVolume(points: points, corners: corners, starts: starts,
                           fields: [ResultsField(id: "f", title: "f", unit: "", values: points.map(field))])
    }

    private func area(_ contour: FieldVolume.Contour, _ volume: FieldVolume) -> Float {
        let p = contour.positions(volume.points)
        return stride(from: 0, to: contour.triangles.count, by: 3).reduce(0) { sum, t in
            let (a, b, c) = (p[Int(contour.triangles[t])], p[Int(contour.triangles[t + 1])], p[Int(contour.triangles[t + 2])])
            return sum + simd_length(simd_cross(b - a, c - a)) / 2
        }
    }

    /// Edges used once lie on the rim; a closed surface has none.
    private func openEdges(_ contour: FieldVolume.Contour) -> [(UInt32, UInt32)] {
        var uses: [UInt64: Int] = [:]
        for t in stride(from: 0, to: contour.triangles.count, by: 3) {
            for k in 0..<3 {
                let a = contour.triangles[t + k], b = contour.triangles[t + (k + 1) % 3]
                uses[UInt64(min(a, b)) << 32 | UInt64(max(a, b)), default: 0] += 1
            }
        }
        return uses.filter { $0.value == 1 }.map { (UInt32($0.key >> 32), UInt32($0.key & 0xffff_ffff)) }
    }

    func testFreePlaneCarriesALinearFieldExactly() {
        let volume = Self.cube(6) { 2 * $0.x - $0.y + 3 * $0.z }
        let straight = volume.plane(through: SIMD3(0.41, 0, 0), normal: SIMD3(1, 0, 0))
        XCTAssertEqual(area(straight, volume), 1, accuracy: 1e-4)
        // The diagonal plane x + y + z = 1.5 cuts the cube in a regular hexagon.
        let n = simd_normalize(SIMD3<Float>(1, 1, 1))
        let slice = volume.plane(through: SIMD3(repeating: 0.5), normal: n)
        XCTAssertEqual(area(slice, volume), Float(3 * 3.0.squareRoot() / 4), accuracy: 1e-3)
        let p = slice.positions(volume.points), v = slice.values(volume.fields[0].values)
        for (point, value) in zip(p, v) {
            XCTAssertEqual(simd_dot(point - 0.5, n), 0, accuracy: 1e-5)
            XCTAssertEqual(value, 2 * point.x - point.y + 3 * point.z, accuracy: 1e-4)
        }
    }

    func testIsoSurfaceOfASphereIsClosedAndPointsOutwards() {
        let volume = Self.cube(16) { simd_length($0 - 0.5) }
        let iso = volume.contour(level: volume.fields[0].values.map { $0 - 0.3 })
        XCTAssertTrue(openEdges(iso).isEmpty, "Neighbouring cells left a gap.")
        XCTAssertEqual(area(iso, volume), 4 * .pi * 0.09, accuracy: 0.02)
        let p = iso.positions(volume.points)
        for t in stride(from: 0, to: iso.triangles.count, by: 3) {
            let (a, b, c) = (p[Int(iso.triangles[t])], p[Int(iso.triangles[t + 1])], p[Int(iso.triangles[t + 2])])
            let normal = simd_cross(b - a, c - a)
            if simd_length(normal) > 1e-7 { XCTAssertGreaterThan(simd_dot(normal, (a + b + c) / 3 - 0.5), 0) }
        }
    }

    func testProbesAndPointsOutside() {
        let volume = Self.cube(5) { $0.x + 10 * $0.y - 4 * $0.z }
        let queries: [SIMD3<Float>] = [SIMD3(0.13, 0.77, 0.5), SIMD3(0, 0, 0), SIMD3(1, 1, 1), SIMD3(0.999, 0.001, 0.3), SIMD3(1.4, 0.5, 0.5), SIMD3(-3, 0, 0)]
        let found = volume.locate(queries)
        for k in 0..<4 {
            let q = queries[k]
            XCTAssertEqual(found[k]?.value(volume.fields[0].values) ?? .nan, q.x + 10 * q.y - 4 * q.z, accuracy: 1e-4)
        }
        XCTAssertNil(found[4])
        XCTAssertNil(found[5])
        // One point alone, and points on one line.
        XCTAssertNotNil(volume.locate([SIMD3(0.5, 0.5, 0.5)])[0])
        XCTAssertTrue(volume.locate((0...50).map { SIMD3(Float($0) / 50, 0.5, 0.5) }).allSatisfy { $0 != nil })
    }

    func testReadsAFoamVolume() throws {
        // A hexahedron with a pyramid and a tetrahedron on it.
        let text = """
        # vtk DataFile Version 2.0
        test
        ASCII
        DATASET UNSTRUCTURED_GRID
        POINTS 10 float
        0 0 0 1 0 0 1 1 0 0 1 0 0 0 1 1 0 1 1 1 1 0 1 1 0.5 0.5 2 1.5 0.5 2
        CELLS 3 20
        8 0 1 2 3 4 5 6 7
        5 4 5 6 7 8
        4 5 6 8 9
        CELL_TYPES 3
        12
        14
        10
        POINT_DATA 10
        FIELD attributes 1
        p 1 10 float
        0 0 0 0 1 1 1 1 2 2
        """
        var scanner = VTKLegacyScanner(data: Data(text.utf8))
        let document = VTKLegacyDocument.parse(&scanner, keepsCells: true)
        let volume = try FieldVolume(vtk: document)
        XCTAssertEqual(volume.cellCount, 3)
        XCTAssertEqual(area(volume.plane(through: SIMD3(0, 0, 0.5), normal: SIMD3(0, 0, 1)), volume), 1, accuracy: 1e-5)
        XCTAssertNotNil(volume.locate([SIMD3(0.5, 0.5, 1.5)])[0])
    }

    func testRobustRangeIgnoresOutliersAndCentresSignedFields() {
        let values = (0..<1000).map { Float($0) } + [1e9]
        XCTAssertLessThan(ResultsField.robustRange(values, style: .sequential).upperBound, 1000)
        let signed = ResultsField.robustRange((-20...100).map { Float($0) }, style: .diverging)
        XCTAssertEqual(signed.lowerBound, -signed.upperBound)
        XCTAssertGreaterThan(ResultsField.robustRange([3, 3, 3], style: .sequential).upperBound, 3)
    }
}
