//
//  TriangleLocator.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// Finds the nearest triangle through a grid of boxes.
final class TriangleLocator {
    typealias V3 = SIMD3<Double>
    let normals: [V3]
    let p: [V3], t: [SIMD3<Int>], cell: Double, low: V3, dims: SIMD3<Int>
    var bins: [[Int32]]
    init(_ p: [V3], _ t: [SIMD3<Int>], cell: Double) {
        self.p = p; self.t = t; self.cell = cell
        normals = t.map { let n = simd_cross(p[$0.y] - p[$0.x], p[$0.z] - p[$0.x]), l = simd_length(n); return l > 1e-12 ? n / l : V3.zero }
        var lo = p[0], hi = p[0]; for q in p { lo = simd_min(lo, q); hi = simd_max(hi, q) }
        low = lo - 1e-6
        let s = (hi - lo) / cell
        dims = SIMD3(Int(s.x) + 1, Int(s.y) + 1, Int(s.z) + 1)
        bins = Array(repeating: [], count: dims.x * dims.y * dims.z)
        for (i, tri) in t.enumerated() {
            let a = simd_min(p[tri.x], simd_min(p[tri.y], p[tri.z])), b = simd_max(p[tri.x], simd_max(p[tri.y], p[tri.z]))
            let l = index(a), h = index(b)
            for z in l.z...h.z { for y in l.y...h.y { for x in l.x...h.x { bins[(z * dims.y + y) * dims.x + x].append(Int32(i)) } } }
        }
    }
    func index(_ q: V3) -> SIMD3<Int> {
        let s = (q - low) / cell
        return SIMD3(min(dims.x - 1, max(0, Int(s.x))), min(dims.y - 1, max(0, Int(s.y))), min(dims.z - 1, max(0, Int(s.z))))
    }
    /// Only triangles facing the given way count, so a thin wall is not mistaken for its other side.
    func nearest(_ q: V3, facing: V3? = nil, within reach: Double = .infinity) -> (point: V3, triangle: Int, distance: Double) {
        let c = index(q); var best = (point: q, triangle: -1, distance: Double.infinity)
        for ring in 0..<max(dims.x, max(dims.y, dims.z)) {
            if min(best.distance, reach) < Double(ring - 1) * cell { break }
            for z in max(0, c.z - ring)...min(dims.z - 1, c.z + ring) { for y in max(0, c.y - ring)...min(dims.y - 1, c.y + ring) {
                let shell = abs(z - c.z) == ring || abs(y - c.y) == ring
                var x = max(0, c.x - ring); let xe = min(dims.x - 1, c.x + ring)
                while x <= xe {
                    if shell || abs(x - c.x) == ring {
                        for i in bins[(z * dims.y + y) * dims.x + x] {
                            if let facing, simd_dot(facing, normals[Int(i)]) < 0.3 { continue }
                            let r = Self.closest(q, p[t[Int(i)].x], p[t[Int(i)].y], p[t[Int(i)].z]), d = simd_distance(q, r)
                            if d < best.distance { best = (r, Int(i), d) }
                        }
                    }
                    x += 1
                }
            } }
        }
        return best
    }
    static func closest(_ p: V3, _ a: V3, _ b: V3, _ c: V3) -> V3 {
        let ab = b - a, ac = c - a, ap = p - a
        let d1 = simd_dot(ab, ap), d2 = simd_dot(ac, ap); if d1 <= 0 && d2 <= 0 { return a }
        let bp = p - b, d3 = simd_dot(ab, bp), d4 = simd_dot(ac, bp); if d3 >= 0 && d4 <= d3 { return b }
        let vc = d1 * d4 - d3 * d2; if vc <= 0 && d1 >= 0 && d3 <= 0 { return a + ab * (d1 / max(d1 - d3, 1e-30)) }
        let cp = p - c, d5 = simd_dot(ab, cp), d6 = simd_dot(ac, cp); if d6 >= 0 && d5 <= d6 { return c }
        let vb = d5 * d2 - d1 * d6; if vb <= 0 && d2 >= 0 && d6 <= 0 { return a + ac * (d2 / max(d2 - d6, 1e-30)) }
        let va = d3 * d6 - d5 * d4; if va <= 0 && (d4 - d3) >= 0 && (d5 - d6) >= 0 { return b + (c - b) * ((d4 - d3) / max((d4 - d3) + (d5 - d6), 1e-30)) }
        let s = va + vb + vc; return s > 0 ? a + ab * (vb / s) + ac * (vc / s) : a
    }
}
