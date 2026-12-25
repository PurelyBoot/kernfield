//
//  STLIntegrity.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// Watertightness check for the body STL before snappyHexMesh.
///
/// A closed body uses every edge exactly twice. Zero-thickness sheets (for
/// example a leftover sketch profile face from a revolve) leave open or
/// non-manifold edges; snappyHexMesh then builds sliver cells around them and
/// transient solves diverge.
struct STLIntegrityReport: Equatable, Sendable {
    var triangleCount: Int
    var openEdges: Int
    var nonManifoldEdges: Int
    /// Coplanar zero-thickness triangles removed by `repairingSheets`.
    var removedSheetTriangles: Int = 0

    var isWatertight: Bool { openEdges == 0 && nonManifoldEdges == 0 }

    var summary: String {
        if removedSheetTriangles > 0 {
            return L("Geometry check: removed a zero-thickness face (\(removedSheetTriangles) triangles, e.g. a leftover sketch profile). The body is now closed.")
        }
        if isWatertight {
            return L("Geometry check: the body is closed (\(triangleCount) triangles).")
        }
        if openEdges == 0 {
            return L("Geometry check: the body has no gaps, but \(nonManifoldEdges) edges are shared by more than two faces (parts or surfaces touching along an edge). snappyHexMesh usually copes; distorted cells there are possible. Let touching parts overlap slightly in CAD to avoid this.")
        }
        return L("Geometry check: the body is not closed (\(openEdges) open and \(nonManifoldEdges) non-manifold edges). Faces without thickness or gaps cause distorted cells and can make the solver diverge; repair the geometry in CAD before meshing.")
    }
}

enum STLIntegrity {
    typealias Triangle = (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)

    /// The solids of an ASCII STL in file order.
    static func readASCIISolids(_ url: URL) throws -> [(name: String, triangles: [Triangle])] {
        let text = try String(contentsOf: url, encoding: .utf8)
        var solids: [(name: String, triangles: [Triangle])] = []
        var corners: [SIMD3<Double>] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let words = line.split(whereSeparator: \.isWhitespace)
            if words.first == "solid" {
                solids.append((words.dropFirst().joined(separator: " "), []))
            } else if words.first == "vertex", words.count >= 4, let x = Double(words[1]), let y = Double(words[2]), let z = Double(words[3]) {
                corners.append(SIMD3(x, y, z))
                if corners.count == 3 {
                    if solids.isEmpty { solids.append(("vehicle", [])) }
                    solids[solids.count - 1].triangles.append((corners[0], corners[1], corners[2]))
                    corners.removeAll(keepingCapacity: true)
                }
            }
        }
        return solids
    }

    static func readASCII(_ url: URL) throws -> [Triangle] {
        let text = try String(contentsOf: url, encoding: .utf8)
        var triangles: [Triangle] = []
        var corners: [SIMD3<Double>] = []
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.first == "vertex", parts.count >= 4,
                  let x = Double(parts[1]), let y = Double(parts[2]), let z = Double(parts[3]) else { continue }
            corners.append(SIMD3(x, y, z))
            if corners.count == 3 {
                triangles.append((corners[0], corners[1], corners[2]))
                corners.removeAll(keepingCapacity: true)
            }
        }
        return triangles
    }

    static func writeASCII(_ triangles: [Triangle], name: String, to url: URL) throws {
        var out = "solid \(name)\n"
        out.reserveCapacity(triangles.count * 260)
        for (a, b, c) in triangles {
            let n = simd_cross(b - a, c - a)
            let unit = simd_length(n) > 0 ? simd_normalize(n) : SIMD3<Double>(0, 0, 1)
            out += "  facet normal \(unit.x) \(unit.y) \(unit.z)\n    outer loop\n"
            for v in [a, b, c] { out += "      vertex \(v.x) \(v.y) \(v.z)\n" }
            out += "    endloop\n  endfacet\n"
        }
        out += "endsolid \(name)\n"
        try out.write(to: url, atomically: true, encoding: .utf8)
    }

    static func check(_ triangles: [Triangle]) -> STLIntegrityReport {
        let edges = edgeUse(triangles, tolerance: weldTolerance(triangles))
        return STLIntegrityReport(
            triangleCount: triangles.count,
            openEdges: edges.values.filter { $0.count == 1 }.count,
            nonManifoldEdges: edges.values.filter { $0.count > 2 }.count
        )
    }

    /// Removes coplanar zero-thickness patches that touch open or non-manifold
    /// edges, but only when the rest is then provably closed. Otherwise the
    /// input is returned unchanged with its original report.
    static func repairingSheets(_ triangles: [Triangle]) -> (triangles: [Triangle], report: STLIntegrityReport) {
        let original = check(triangles)
        guard !original.isWatertight else { return (triangles, original) }
        let tolerance = weldTolerance(triangles)
        let edges = edgeUse(triangles, tolerance: tolerance)

        var neighbours = Array(repeating: [Int](), count: triangles.count)
        var seeds = Set<Int>()
        for owners in edges.values {
            if owners.count == 2 {
                neighbours[owners[0]].append(owners[1])
                neighbours[owners[1]].append(owners[0])
            } else {
                seeds.formUnion(owners)
            }
        }

        var sheet = Set<Int>()
        for seed in seeds where !sheet.contains(seed) {
            guard let plane = plane(of: triangles[seed]) else { continue }
            var stack = [seed]
            var patch = Set([seed])
            while let current = stack.popLast() {
                for next in neighbours[current] where !patch.contains(next) {
                    guard let other = self.plane(of: triangles[next]),
                          abs(simd_dot(other.normal, plane.normal)) > 0.9999,
                          abs(simd_dot(triangles[next].0, plane.normal) - plane.offset) < tolerance * 10 else { continue }
                    patch.insert(next)
                    stack.append(next)
                }
            }
            sheet.formUnion(patch)
        }

        let kept = triangles.enumerated().filter { !sheet.contains($0.offset) }.map(\.element)
        var report = check(kept)
        guard !sheet.isEmpty, report.isWatertight, kept.count > 0 else { return (triangles, original) }
        report.removedSheetTriangles = sheet.count
        return (kept, report)
    }

    struct HoleFillResult {
        var triangles: [Triangle]
        var filledHoles: Int
        var addedTriangles: Int
        /// Filled area relative to the whole surface: how much was invented.
        var filledAreaFraction: Double
        var largestHoleEdges: Int
        var report: STLIntegrityReport
    }

    /// Closes holes bounded by open edges (each used by one triangle only).
    /// Every boundary loop gets a fan around its centroid, oriented like the
    /// surrounding surface. Loops above `maximumLoopEdges` are left open: such a
    /// gap is a missing part, not a hole, and needs the CAD model.
    static func fillingHoles(_ triangles: [Triangle], maximumLoopEdges: Int = 4000) -> HoleFillResult {
        let tolerance = weldTolerance(triangles)
        func key(_ v: SIMD3<Double>) -> SIMD3<Int64> {
            SIMD3(Int64((v.x / tolerance).rounded()), Int64((v.y / tolerance).rounded()), Int64((v.z / tolerance).rounded()))
        }
        // Directed edges; a boundary edge has no partner in the opposite direction.
        var directed: [EdgeKey: Int] = [:]
        var position: [SIMD3<Int64>: SIMD3<Double>] = [:]
        for (a, b, c) in triangles {
            let ka = key(a), kb = key(b), kc = key(c)
            position[ka] = a; position[kb] = b; position[kc] = c
            for (p, q) in [(ka, kb), (kb, kc), (kc, ka)] {
                directed[EdgeKey(a: p, b: q), default: 0] += 1
            }
        }
        // Boundary: a → b exists once and b → a not at all. The hole runs b → a.
        var next: [SIMD3<Int64>: [SIMD3<Int64>]] = [:]
        for (edge, count) in directed where count == 1 && directed[EdgeKey(a: edge.b, b: edge.a)] == nil {
            next[edge.b, default: []].append(edge.a)
        }
        var out = triangles
        var holes = 0, added = 0, largest = 0
        var filledArea = 0.0
        var visited = Set<EdgeKey>()
        for start in next.keys.sorted(by: { ($0.x, $0.y, $0.z) < ($1.x, $1.y, $1.z) }) {
            for first in next[start] ?? [] where !visited.contains(EdgeKey(a: start, b: first)) {
                var loop = [start]
                var current = first
                visited.insert(EdgeKey(a: start, b: first))
                var closed = false
                while loop.count <= maximumLoopEdges {
                    if current == start { closed = true; break }
                    loop.append(current)
                    guard let candidate = (next[current] ?? []).first(where: { !visited.contains(EdgeKey(a: current, b: $0)) }) else { break }
                    visited.insert(EdgeKey(a: current, b: candidate))
                    current = candidate
                }
                guard closed, loop.count >= 3, let points = Optional(loop.compactMap { position[$0] }), points.count == loop.count else { continue }
                largest = max(largest, loop.count)
                if points.count == 3 {
                    out.append((points[0], points[1], points[2]))
                    filledArea += simd_length(simd_cross(points[1] - points[0], points[2] - points[0])) / 2
                    added += 1
                } else {
                    let centre = points.reduce(SIMD3<Double>(repeating: 0), +) / Double(points.count)
                    for i in points.indices {
                        let p = points[i], q = points[(i + 1) % points.count]
                        out.append((p, q, centre))
                        filledArea += simd_length(simd_cross(q - p, centre - p)) / 2
                        added += 1
                    }
                }
                holes += 1
            }
        }
        let total = triangles.reduce(0.0) { $0 + simd_length(simd_cross($1.1 - $1.0, $1.2 - $1.0)) / 2 }
        return HoleFillResult(
            triangles: out, filledHoles: holes, addedTriangles: added,
            filledAreaFraction: total > 0 ? filledArea / total : 0, largestHoleEdges: largest,
            report: check(out)
        )
    }

    /// Scales and shifts `triangles` so their bounding box matches `reference`
    /// (same body in other units, e.g. a STEP in metres against an STL in mm).
    static func scaleFactor(of triangles: [Triangle], toMatch reference: [Triangle]) -> Double? {
        func diagonal(_ t: [Triangle]) -> Double? {
            guard let first = t.first?.0 else { return nil }
            var low = first, high = first
            for (a, b, c) in t {
                low = simd_min(low, simd_min(a, simd_min(b, c)))
                high = simd_max(high, simd_max(a, simd_max(b, c)))
            }
            return simd_length(high - low)
        }
        guard let d = diagonal(triangles), let r = diagonal(reference), d > 0 else { return nil }
        return r / d
    }

    private static func weldTolerance(_ triangles: [Triangle]) -> Double {
        guard let first = triangles.first?.0 else { return 1e-6 }
        var low = first, high = first
        for (a, b, c) in triangles {
            low = simd_min(low, simd_min(a, simd_min(b, c)))
            high = simd_max(high, simd_max(a, simd_max(b, c)))
        }
        return max(simd_length(high - low) * 1e-7, 1e-9)
    }

    private struct EdgeKey: Hashable {
        let a: SIMD3<Int64>
        let b: SIMD3<Int64>
    }

    private static func edgeUse(_ triangles: [Triangle], tolerance: Double) -> [EdgeKey: [Int]] {
        func quantize(_ v: SIMD3<Double>) -> SIMD3<Int64> {
            SIMD3(Int64((v.x / tolerance).rounded()), Int64((v.y / tolerance).rounded()), Int64((v.z / tolerance).rounded()))
        }
        func key(_ p: SIMD3<Int64>, _ q: SIMD3<Int64>) -> EdgeKey {
            (p.x, p.y, p.z) < (q.x, q.y, q.z) ? EdgeKey(a: p, b: q) : EdgeKey(a: q, b: p)
        }
        var edges: [EdgeKey: [Int]] = [:]
        edges.reserveCapacity(triangles.count * 3 / 2)
        for (index, (a, b, c)) in triangles.enumerated() {
            let (qa, qb, qc) = (quantize(a), quantize(b), quantize(c))
            for edge in [key(qa, qb), key(qb, qc), key(qc, qa)] {
                edges[edge, default: []].append(index)
            }
        }
        return edges
    }

    private static func plane(of triangle: Triangle) -> (normal: SIMD3<Double>, offset: Double)? {
        let n = simd_cross(triangle.1 - triangle.0, triangle.2 - triangle.0)
        guard simd_length(n) > 0 else { return nil }
        let unit = simd_normalize(n)
        return (unit, simd_dot(triangle.0, unit))
    }
}
