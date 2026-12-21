//
//  STEPPartDisplayMesh.swift
//  Kernfield - Open Engineering Workbench
//
//  Display mesh of one STEP part for the import viewer: the part's
//  OpenCASCADE triangles welded into an indexed mesh with smooth normals
//  that stay sharp at creases. Curved CAD faces then look like the CAD
//  model instead of a faceted STL, edges between faces stay crisp.
//

import Foundation
import simd

struct STEPPartDisplayMesh: Sendable {
    var positions: [SIMD3<Float>]
    var normals: [SIMD3<Float>]
    var indices: [UInt32]
    var boundsMin: SIMD3<Float>
    var boundsMax: SIMD3<Float>

    var triangleCount: Int { indices.count / 3 }
    var isEmpty: Bool { indices.isEmpty }

    /// Normals of neighbouring triangles within this angle are averaged.
    static let creaseAngleDegrees: Float = 35

    /// Builds the mesh from binary-STL triangles (50 bytes each) in `range`.
    static func build(
        stlTriangles data: Data,
        range: Range<Int>,
        creaseAngleDegrees: Float = creaseAngleDegrees
    ) -> STEPPartDisplayMesh {
        let available = data.count / 50
        let triangles = range.clamped(to: 0..<available)
        var corners: [SIMD3<Float>] = []
        corners.reserveCapacity(triangles.count * 3)
        data.withUnsafeBytes { raw in
            for triangle in triangles {
                let base = triangle * 50 + 12
                for vertex in 0..<3 {
                    var p = SIMD3<Float>()
                    for axis in 0..<3 {
                        let bits = UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: base + (vertex * 3 + axis) * 4, as: UInt32.self))
                        p[axis] = Float(bitPattern: bits)
                    }
                    corners.append(p)
                }
            }
        }
        return build(corners: corners, creaseAngleDegrees: creaseAngleDegrees)
    }

    /// Builds the mesh from triangle corners (three per triangle).
    static func build(corners: [SIMD3<Float>], creaseAngleDegrees: Float = creaseAngleDegrees) -> STEPPartDisplayMesh {
        let triangleCount = corners.count / 3
        guard triangleCount > 0 else {
            return STEPPartDisplayMesh(positions: [], normals: [], indices: [], boundsMin: .zero, boundsMax: .zero)
        }
        // Weld equal positions (BRepMesh writes shared nodes bit-identical).
        var vertexOf: [SIMD3<Float>: UInt32] = [:]
        vertexOf.reserveCapacity(triangleCount)
        var welded: [SIMD3<Float>] = []
        var cornerVertex = [UInt32](repeating: 0, count: triangleCount * 3)
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for (c, p) in corners.prefix(triangleCount * 3).enumerated() {
            if let index = vertexOf[p] {
                cornerVertex[c] = index
            } else {
                let index = UInt32(welded.count)
                vertexOf[p] = index
                welded.append(p)
                cornerVertex[c] = index
                lo = simd_min(lo, p)
                hi = simd_max(hi, p)
            }
        }
        // Face normals (area-weighted vectors, unit copies for the angle test).
        var faceVector = [SIMD3<Float>](repeating: .zero, count: triangleCount)
        var faceUnit = [SIMD3<Float>](repeating: .zero, count: triangleCount)
        for t in 0..<triangleCount {
            let a = welded[Int(cornerVertex[t * 3])]
            let b = welded[Int(cornerVertex[t * 3 + 1])]
            let c = welded[Int(cornerVertex[t * 3 + 2])]
            let n = simd_cross(b - a, c - a)
            faceVector[t] = n
            let length = simd_length(n)
            faceUnit[t] = length > 0 ? n / length : .zero
        }
        // Triangles around each welded vertex (CSR).
        var start = [Int](repeating: 0, count: welded.count + 1)
        for v in cornerVertex { start[Int(v) + 1] += 1 }
        for i in 0..<welded.count { start[i + 1] += start[i] }
        var fill = start
        var incident = [Int32](repeating: 0, count: cornerVertex.count)
        for (c, v) in cornerVertex.enumerated() {
            incident[fill[Int(v)]] = Int32(c / 3)
            fill[Int(v)] += 1
        }
        // Per vertex: cluster incident triangles by normal; one output vertex per cluster.
        let cosine = cos(creaseAngleDegrees * .pi / 180)
        var positions: [SIMD3<Float>] = []
        var normals: [SIMD3<Float>] = []
        positions.reserveCapacity(welded.count + welded.count / 2)
        normals.reserveCapacity(welded.count + welded.count / 2)
        // Output vertex for (welded vertex, incident slot).
        var slotOutput = [UInt32](repeating: 0, count: incident.count)
        var seeds: [SIMD3<Float>] = []
        var sums: [SIMD3<Float>] = []
        var outputIndex: [UInt32] = []
        for v in 0..<welded.count {
            seeds.removeAll(keepingCapacity: true)
            sums.removeAll(keepingCapacity: true)
            outputIndex.removeAll(keepingCapacity: true)
            for slot in start[v]..<start[v + 1] {
                let t = Int(incident[slot])
                let unit = faceUnit[t]
                var cluster = -1
                for (k, seed) in seeds.enumerated() where simd_dot(seed, unit) >= cosine {
                    cluster = k
                    break
                }
                if cluster < 0 {
                    cluster = seeds.count
                    seeds.append(unit)
                    sums.append(.zero)
                    outputIndex.append(UInt32(positions.count + cluster))
                }
                sums[cluster] += faceVector[t]
                slotOutput[slot] = outputIndex[cluster]
            }
            for (k, sum) in sums.enumerated() {
                let length = simd_length(sum)
                positions.append(welded[v])
                normals.append(length > 0 ? sum / length : (seeds[k] == .zero ? SIMD3<Float>(0, 0, 1) : seeds[k]))
            }
        }
        // Each corner's output vertex: find the corner's slot at its vertex.
        var indices = [UInt32](repeating: 0, count: cornerVertex.count)
        var cursor = start
        for (c, v) in cornerVertex.enumerated() {
            // Slots were filled in corner order, so the k-th visit is the k-th slot.
            indices[c] = slotOutput[cursor[Int(v)]]
            cursor[Int(v)] += 1
        }
        return STEPPartDisplayMesh(positions: positions, normals: normals, indices: indices, boundsMin: lo, boundsMax: hi)
    }
}
