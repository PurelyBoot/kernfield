//
//  GenerativeDesignTestSupport.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Box design spaces with face regions for generative design tests.
//

import Foundation
import simd
@testable import Kernfield___Open_Engineering_Workbench

enum GenerativeTestBox {
    enum Face: Int { case minX, maxX, minY, maxY, minZ, maxZ }

    /// Axis-aligned box [0, size] (mm) as 12 triangles, two per face in `Face` order.
    static func mesh(size: SIMD3<Double>) -> STLMesh {
        let s = SIMD3<Float>(size)
        let corners: [SIMD3<Float>] = [
            [0, 0, 0], [s.x, 0, 0], [s.x, s.y, 0], [0, s.y, 0],
            [0, 0, s.z], [s.x, 0, s.z], [s.x, s.y, s.z], [0, s.y, s.z],
        ]
        let quads: [[UInt32]] = [[0, 4, 7, 3], [1, 2, 6, 5], [0, 1, 5, 4], [3, 7, 6, 2], [0, 3, 2, 1], [4, 5, 6, 7]]
        var indices: [UInt32] = []
        for q in quads { indices += [q[0], q[1], q[2], q[0], q[2], q[3]] }
        return STLMesh(boundingBox: .init(minX: 0, maxX: size.x, minY: 0, maxY: size.y, minZ: 0, maxZ: size.z),
                       vertices: corners.flatMap { [$0.x, $0.y, $0.z] }, indices: indices)
    }

    static func region(_ face: Face, size: SIMD3<Double>) -> FEMFaceRegion {
        let axis = face.rawValue / 2
        let high = face.rawValue % 2 == 1
        var normal = SIMD3<Double>(0, 0, 0)
        normal[axis] = high ? 1 : -1
        var centroid = size / 2
        centroid[axis] = high ? size[axis] : 0
        let others = [0, 1, 2].filter { $0 != axis }
        return FEMFaceRegion(triangleIndices: [face.rawValue * 2, face.rawValue * 2 + 1], normalX: normal.x, normalY: normal.y, normalZ: normal.z,
                             centroidX: centroid.x, centroidY: centroid.y, centroidZ: centroid.z, area: size[others[0]] * size[others[1]])
    }

    static func solid(size: SIMD3<Double>, cell: Double) -> VoxelSolid {
        let n = SIMD3<Int>((size / cell).rounded(.toNearestOrAwayFromZero))
        return VoxelSolid(nx: n.x, ny: n.y, nz: n.z, minX: 0, minY: 0, minZ: 0, dx: cell, dy: cell, dz: cell,
                          solid: [Bool](repeating: true, count: n.x * n.y * n.z))
    }

    /// Cantilever: clamped at x = 0, total force `force` (N) on the x = L face.
    static func cantilever(size: SIMD3<Double>, cell: Double, force: SIMD3<Double> = [0, 0, -1000]) -> GenerativeDesignInput {
        var input = GenerativeDesignInput(designSpace: solid(size: size, cell: cell), stlMesh: mesh(size: size),
                                          youngsModulusPa: 70e9, poissonsRatio: 0.33, densityKgM3: 2700, yieldStrengthPa: 250e6)
        input.supports = [.init(name: "Clamp", region: region(.minX, size: size), normalOnly: false)]
        input.loads = [.init(name: "Tip load", region: region(.maxX, size: size), force: force, radiusMillimetres: nil)]
        return input
    }
}
