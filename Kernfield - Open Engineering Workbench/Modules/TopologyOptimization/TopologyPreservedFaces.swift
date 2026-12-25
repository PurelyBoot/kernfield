//
//  TopologyPreservedFaces.swift
//  Kernfield - Open Engineering Workbench
//
//  The exact load, support and preserve faces of the original part. A smoothed
//  proposal is laid onto them, so bolt holes, contact faces and their edges
//  keep their size and position instead of being rounded off with the rest.
//

import Foundation
import simd

struct TopologyPreservedFaces: Sendable {
    /// Three corners per triangle [mm].
    private(set) var triangles: [SIMD3<Double>] = []
    /// Two ends per segment of the outlines (outer edges and hole rims).
    private(set) var outline: [SIMD3<Double>] = []
    /// Sharp corners of the outlines.
    private(set) var corners: [SIMD3<Double>] = []

    /// The original part and its preserved triangles.
    private let source: STLMesh
    private var marked = Set<Int>()

    /// The same faces as planes, cylinders and cones for a CAD file; nil if none has such a shape.
    func shell() -> PreservedShell? {
        let v = source.vertices
        let points = stride(from: 0, to: v.count - 2, by: 3).map { SIMD3(Double(v[$0]), Double(v[$0 + 1]), Double(v[$0 + 2])) }
        let triangles = (0..<source.triangleCount).map { SIMD3(Int(source.indices[3 * $0]), Int(source.indices[3 * $0 + 1]), Int(source.indices[3 * $0 + 2])) }
        return PreservedShell(points: points, triangles: triangles, kept: triangles.indices.map(marked.contains))
    }

    init?(mesh: STLMesh?, regions: [FEMFaceRegion]) {
        guard let mesh else { return nil }
        source = mesh
        func corner(_ index: UInt32) -> SIMD3<Double> {
            let i = Int(index) * 3
            return SIMD3(Double(mesh.vertices[i]), Double(mesh.vertices[i + 1]), Double(mesh.vertices[i + 2]))
        }
        // STL corners are not shared; equal positions stand for one point.
        func key(_ p: SIMD3<Double>) -> SIMD3<Int64> { SIMD3<Int64>((p * 1e4).rounded(.toNearestOrAwayFromZero)) }
        struct Edge: Hashable { var a: SIMD3<Int64>; var b: SIMD3<Int64> }
        for region in regions {
            var edges: [Edge: (count: Int, a: SIMD3<Double>, b: SIMD3<Double>)] = [:]
            for t in region.triangleIndices where t >= 0 && t < mesh.triangleCount {
                marked.insert(t)
                let p = (0..<3).map { corner(mesh.indices[3 * t + $0]) }
                guard simd_length(simd_cross(p[1] - p[0], p[2] - p[0])) > 1e-9 else { continue }
                triangles += p
                for k in 0..<3 {
                    let a = p[k], b = p[(k + 1) % 3], ka = key(a), kb = key(b)
                    guard ka != kb else { continue }
                    let first = (ka.x, ka.y, ka.z) < (kb.x, kb.y, kb.z)
                    let edge = first ? Edge(a: ka, b: kb) : Edge(a: kb, b: ka)
                    edges[edge, default: (0, a, b)].count += 1
                }
            }
            var directions: [SIMD3<Int64>: [SIMD3<Double>]] = [:]
            for edge in edges.values where edge.count == 1 {
                outline += [edge.a, edge.b]
                let direction = simd_normalize(edge.b - edge.a)
                directions[key(edge.a), default: []].append(direction)
                directions[key(edge.b), default: []].append(-direction)
            }
            // Straight on, the two directions away from a point are opposite.
            for (point, d) in directions where d.count == 2 && simd_dot(d[0], d[1]) > -0.85 {
                corners.append(SIMD3<Double>(point) * 1e-4)
            }
        }
        guard !triangles.isEmpty else { return nil }
    }
}

/// Finds the nearest point of the preserved faces within one grid cell.
struct TopologyPreservedFaceLocator {
    struct Hit {
        var point: SIMD3<Double>
        var normal: SIMD3<Double>
    }

    private let faces: TopologyPreservedFaces
    private let cell: Double
    private var triangleCells: [SIMD3<Int32>: [Int32]] = [:]
    private var outlineCells: [SIMD3<Int32>: [Int32]] = [:]

    init(faces: TopologyPreservedFaces, cell: Double) {
        self.faces = faces
        self.cell = cell
        for t in 0..<(faces.triangles.count / 3) {
            let a = faces.triangles[3 * t], b = faces.triangles[3 * t + 1], c = faces.triangles[3 * t + 2]
            Self.forEachCell(simd_min(a, simd_min(b, c)), simd_max(a, simd_max(b, c)), cell) { triangleCells[$0, default: []].append(Int32(t)) }
        }
        for s in 0..<(faces.outline.count / 2) {
            let a = faces.outline[2 * s], b = faces.outline[2 * s + 1]
            Self.forEachCell(simd_min(a, b), simd_max(a, b), cell) { outlineCells[$0, default: []].append(Int32(s)) }
        }
    }

    private static func index(_ p: SIMD3<Double>, _ cell: Double) -> SIMD3<Int32> { SIMD3<Int32>((p / cell).rounded(.down)) }

    private static func forEachCell(_ low: SIMD3<Double>, _ high: SIMD3<Double>, _ cell: Double, _ body: (SIMD3<Int32>) -> Void) {
        let a = index(low, cell), b = index(high, cell)
        for z in a.z...b.z { for y in a.y...b.y { for x in a.x...b.x { body(SIMD3(x, y, z)) } } }
    }

    /// Nearest point of a face that looks the same way as `normal` (nil: any).
    func face(near p: SIMD3<Double>, facing normal: SIMD3<Double>?) -> Hit? {
        var best = cell * cell
        var hit: Hit?
        let reach = SIMD3<Double>(repeating: cell)
        Self.forEachCell(p - reach, p + reach, cell) { key in
            for t in triangleCells[key] ?? [] {
                let a = faces.triangles[3 * Int(t)], b = faces.triangles[3 * Int(t) + 1], c = faces.triangles[3 * Int(t) + 2]
                let n = simd_normalize(simd_cross(b - a, c - a))
                if let normal, simd_dot(n, normal) < 0.5 { continue }
                let q = Self.closest(p, a, b, c)
                let d = simd_length_squared(q - p)
                if d < best { best = d; hit = Hit(point: q, normal: n) }
            }
        }
        return hit
    }

    /// Nearest point of an outer edge or hole rim.
    func outline(near p: SIMD3<Double>) -> SIMD3<Double>? {
        var best = cell * cell
        var point: SIMD3<Double>?
        let reach = SIMD3<Double>(repeating: cell)
        Self.forEachCell(p - reach, p + reach, cell) { key in
            for s in outlineCells[key] ?? [] {
                let a = faces.outline[2 * Int(s)], b = faces.outline[2 * Int(s) + 1]
                let q = a + (b - a) * max(0, min(1, simd_dot(p - a, b - a) / simd_length_squared(b - a)))
                let d = simd_length_squared(q - p)
                if d < best { best = d; point = q }
            }
        }
        return point
    }

    func corner(near p: SIMD3<Double>) -> SIMD3<Double>? {
        faces.corners.filter { simd_distance($0, p) < cell }.min { simd_distance($0, p) < simd_distance($1, p) }
    }

    /// Closest point of a triangle (Ericson, Real-Time Collision Detection, 5.1.5).
    private static func closest(_ p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> SIMD3<Double> {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap)
        if d1 <= 0, d2 <= 0 { return a }
        let bp = p - b
        let d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp)
        if d3 >= 0, d4 <= d3 { return b }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0, d1 >= 0, d3 <= 0 { return a + ab * (d1 / (d1 - d3)) }
        let cp = p - c
        let d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp)
        if d6 >= 0, d5 <= d6 { return c }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0, d2 >= 0, d6 <= 0 { return a + ac * (d2 / (d2 - d6)) }
        let va = d3 * d6 - d5 * d4
        if va <= 0, d4 - d3 >= 0, d5 - d6 >= 0 { return b + (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6))) }
        let sum = va + vb + vc
        return a + ab * (vb / sum) + ac * (vc / sum)
    }
}
