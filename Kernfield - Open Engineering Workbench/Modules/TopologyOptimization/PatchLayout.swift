//
//  PatchLayout.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// Four-sided layout of a triangle surface that follows its shape and its
/// borders, after "Instant Field-Aligned Meshes" (Jakob et al. 2015): a field
/// of directions and a field of grid points are evened out over the surface,
/// then every group of points around one grid point becomes one corner. Unlike
/// the original, the corners come from edge collapses, so the result has the
/// same topology as the input. Few corners have other than four neighbours,
/// which allows large smooth faces.
struct PatchLayout {
    typealias V3 = SIMD3<Double>
    var points: [V3]
    var normals: [V3]
    /// Corners of the triangles, later of the polygons.
    var faces: [[Int]]
    /// Fixed grid point and direction of border points.
    var fixedPoint: [V3?]
    var fixedDirection: [V3?]
    /// Grid point number along the border; equal numbers belong together.
    var node: [Int]
    let size: Double

    private struct Level { var p: [V3]; var n: [V3]; var links: [[(Int, Double)]]; var weight: [Double]; var up: [Int]; var q: [V3]; var o: [V3]; var fixedQ: [Bool]; var fixedO: [Bool] }

    /// Of four directions each, the two that match best.
    private static func match(_ q0: V3, _ n0: V3, _ q1: V3, _ n1: V3) -> (V3, V3) {
        let a = [q0, simd_cross(n0, q0)], b = [q1, simd_cross(n1, q1)]
        var best = -1.0, r = (q0, q1)
        for x in a { for y in b { let d = simd_dot(x, y); if abs(d) > best { best = abs(d); r = (x, d < 0 ? -y : y) } } }
        return r
    }
    /// Of two grids, the two points that match best between the positions.
    private static func match(_ v0: V3, _ n0: V3, _ q0: V3, _ o0: V3, _ v1: V3, _ n1: V3, _ q1: V3, _ o1: V3, _ s: Double) -> (V3, V3) {
        let t0 = simd_cross(n0, q0), t1 = simd_cross(n1, q1)
        let n01 = simd_dot(n0, n1), f = 1 / (1 - n01 * n01 + 1e-4)
        let a = 2 * (simd_dot(n0, v1 - v0) - n01 * simd_dot(n1, v0 - v1)) * f, b = 2 * (simd_dot(n1, v0 - v1) - n01 * simd_dot(n0, v1 - v0)) * f
        let middle: V3 = 0.5 * (v0 + v1) - 0.25 * (n0 * a + n1 * b)
        func low(_ o: V3, _ q: V3, _ t: V3) -> V3 { let d = middle - o; return o + q * ((simd_dot(q, d) / s).rounded(.down) * s) + t * ((simd_dot(t, d) / s).rounded(.down) * s) }
        let p0 = low(o0, q0, t0), p1 = low(o1, q1, t1)
        var best = Double.infinity, r = (o0, o1)
        for i in 0..<4 {
            let x = p0 + (q0 * Double(i & 1) + t0 * Double(i >> 1)) * s
            for j in 0..<4 { let y = p1 + (q1 * Double(j & 1) + t1 * Double(j >> 1)) * s, d = simd_length_squared(x - y); if d < best { best = d; r = (x, y) } }
        }
        return r
    }
    private static func round(_ o: V3, _ q: V3, _ n: V3, _ v: V3, _ s: Double) -> V3 {
        let t = simd_cross(n, q), d = v - o
        return o + q * ((simd_dot(q, d) / s).rounded() * s) + t * ((simd_dot(t, d) / s).rounded() * s)
    }

    /// Directions and grid points, from coarse to fine.
    private func fields() -> (q: [V3], o: [V3]) {
        var links = [Set<Int>](repeating: [], count: points.count)
        for f in faces { for k in 0..<f.count { links[f[k]].insert(f[(k + 1) % f.count]); links[f[(k + 1) % f.count]].insert(f[k]) } }
        func tangent(_ n: V3) -> V3 { simd_normalize(simd_cross(n, abs(n.x) < 0.9 ? V3(1, 0, 0) : V3(0, 1, 0))) }
        func flat(_ q: V3, _ n: V3) -> V3 { let r = q - n * simd_dot(q, n), l = simd_length(r); return l > 1e-6 ? r / l : tangent(n) }
        var levels = [Level(p: points, n: normals, links: links.map { $0.sorted().map { ($0, 1.0) } }, weight: [Double](repeating: 1, count: points.count), up: [],
                            q: points.indices.map { fixedDirection[$0].map { [n = normals[$0]] q in flat(q, n) } ?? tangent(normals[$0]) }, o: points.indices.map { fixedPoint[$0] ?? points[$0] },
                            fixedQ: fixedDirection.map { $0 != nil }, fixedO: fixedPoint.map { $0 != nil })]
        while levels.last!.p.count > 40, levels.count < 16 {
            var l = levels.last!
            var up = [Int](repeating: -1, count: l.p.count), next = Level(p: [], n: [], links: [], weight: [], up: [], q: [], o: [], fixedQ: [], fixedO: [])
            let order = l.p.indices.sorted { l.links[$0].count == l.links[$1].count ? ($0 &* 7919) % 65537 < ($1 &* 7919) % 65537 : l.links[$0].count < l.links[$1].count }
            for v in order where up[v] < 0 {
                let mate = l.links[v].filter { up[$0.0] < 0 && simd_dot(l.n[v], l.n[$0.0]) > 0.3 }.max { simd_dot(l.n[v], l.n[$0.0]) * $0.1 < simd_dot(l.n[v], l.n[$1.0]) * $1.1 }?.0
                let group = mate.map { [v, $0] } ?? [v]
                for g in group { up[g] = next.p.count }
                let w = group.reduce(0.0) { $0 + l.weight[$1] }
                next.p.append(group.reduce(V3.zero) { $0 + l.p[$1] * l.weight[$1] } / w)
                next.n.append(simd_normalize(group.reduce(V3.zero) { $0 + l.n[$1] * l.weight[$1] }))
                next.weight.append(w)
                let n = next.n.last!, keep = group.first { l.fixedQ[$0] }, stay = group.first { l.fixedO[$0] }
                next.q.append(flat(l.q[keep ?? v], n)); next.o.append(l.o[stay ?? v])
                next.fixedQ.append(keep != nil); next.fixedO.append(stay != nil)
            }
            guard next.p.count < l.p.count * 95 / 100 else { break }
            var sums = [[Int: Double]](repeating: [:], count: next.p.count)
            for v in l.p.indices { for (w, x) in l.links[v] where up[v] != up[w] { sums[up[v]][up[w], default: 0] += x } }
            next.links = sums.map { $0.sorted { $0.key < $1.key }.map { ($0.key, $0.value) } }
            l.up = up; levels[levels.count - 1] = l; levels.append(next)
        }
        for k in levels.indices.reversed() {
            if k + 1 < levels.count { for v in levels[k].p.indices where !levels[k].fixedQ[v] { levels[k].q[v] = flat(levels[k + 1].q[levels[k].up[v]], levels[k].n[v]) } }
            for _ in 0..<12 { for v in levels[k].p.indices where !levels[k].fixedQ[v] {
                let n = levels[k].n[v]; var sum = levels[k].q[v], weight = 0.0
                for (w, x) in levels[k].links[v] {
                    let (a, b) = Self.match(sum, n, levels[k].q[w], levels[k].n[w])
                    sum = flat(a * weight + b * x, n); weight += x
                }
                levels[k].q[v] = sum
            } }
        }
        for k in levels.indices.reversed() {
            if k + 1 < levels.count { for v in levels[k].p.indices where !levels[k].fixedO[v] { let o = levels[k + 1].o[levels[k].up[v]], n = levels[k].n[v]; levels[k].o[v] = o - n * simd_dot(n, o - levels[k].p[v]) } }
            for _ in 0..<12 { for v in levels[k].p.indices where !levels[k].fixedO[v] {
                let n = levels[k].n[v], p = levels[k].p[v], q = levels[k].q[v]; var sum = levels[k].o[v], weight = 0.0
                for (w, x) in levels[k].links[v] {
                    let (a, b) = Self.match(p, n, q, sum, levels[k].p[w], levels[k].n[w], levels[k].q[w], levels[k].o[w], size)
                    sum = (a * weight + b * x) / (weight + x); weight += x
                    sum -= n * simd_dot(n, sum - p)
                }
                levels[k].o[v] = Self.round(sum, q, n, p, size)
            } }
        }
        return (levels[0].q, levels[0].o)
    }

    /// `needsEdge`: the border runs on almost straight here, so a single face would have a flat corner.
    /// Triangles between the grid points, then four-sided faces wherever two of them fit.
    mutating func build(isCorner: [Bool], needsEdge smoothBorder: [Bool]) {
        var o = fields().o
        var weight = [Double](repeating: 1, count: points.count)
        var around = [Set<Int>](repeating: [], count: points.count), alive = [Bool](repeating: true, count: faces.count), isBorder = [Bool](repeating: false, count: points.count)
        for (i, f) in faces.enumerated() { for v in f { around[v].insert(i) } }
        for v in points.indices where node[v] >= 0 { isBorder[v] = true }
        func ring(_ v: Int) -> Set<Int> { var r = Set<Int>(); for f in around[v] { r.formUnion(faces[f]) }; r.remove(v); return r }
        func users(_ a: Int, _ b: Int) -> Set<Int> { around[a].intersection(around[b]) }
        /// Merges b into a if the surface keeps its topology.
        func collapse(_ a: Int, _ b: Int) -> Bool {
            let shared = users(a, b)
            guard !shared.isEmpty else { return false }
            if isBorder[a] && isBorder[b] { guard shared.count == 1, node[a] == node[b] else { return false } } else { guard shared.count == 2 else { return false } }
            let common = ring(a).intersection(ring(b))
            guard common.count == shared.count else { return false }
            for c in common where !(isBorder[c] ? around[c].count > 1 : around[c].count > 3) { return false }
            guard around[a].count + around[b].count - 2 * shared.count >= (isBorder[a] || isBorder[b] ? 1 : 3) else { return false }
            for f in shared { alive[f] = false; for v in faces[f] { around[v].remove(f) } }
            for f in around[b] { faces[f] = faces[f].map { $0 == b ? a : $0 }; around[a].insert(f) }
            around[b] = []
            return true
        }
        func merge(_ x: Int, _ y: Int) -> Bool {
            let (a, b) = isBorder[y] && (!isBorder[x] || isCorner[y]) ? (y, x) : (x, y)
            guard collapse(a, b) else { return false }
            if !isBorder[a] {
                let w = weight[a] + weight[b]
                o[a] = (o[a] * weight[a] + o[b] * weight[b]) / w; normals[a] = simd_normalize(normals[a] * weight[a] + normals[b] * weight[b]); weight[a] = w
            }
            return true
        }
        for limit in [0.2, 0.35, 0.5, 0.6, 0.6, 0.65] {
            for _ in 0..<12 {
                var list: [(Double, Int, Int)] = []
                for (i, f) in faces.enumerated() where alive[i] { for k in 0..<3 { let a = f[k], b = f[(k + 1) % 3], d = simd_distance(o[a], o[b]); if d < limit * size, a < b || users(a, b).count == 1 { list.append((d, a, b)) } } }
                list.sort { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }
                var done = 0
                for (_, a, b) in list where !around[a].isEmpty && !around[b].isEmpty && simd_distance(o[a], o[b]) < limit * size { if merge(a, b) { done += 1 } }
                if done == 0 { break }
            }
            // Edges that are far longer than the diagonal of a grid cell.
            for _ in 0..<6 {
                var flips = 0
                for i in faces.indices where alive[i] { for k in 0..<3 {
                    let f = faces[i], a = f[k], b = f[(k + 1) % 3], c = f[(k + 2) % 3]
                    guard let j = users(a, b).first(where: { $0 != i }), let d = faces[j].first(where: { $0 != a && $0 != b }) else { continue }
                    let old = simd_distance(o[a], o[b]), new = simd_distance(o[c], o[d])
                    // A border point with a single triangle would have no edge into the surface.
                    let lonely = [c, d].contains { isBorder[$0] && around[$0].count == 1 && smoothBorder[$0] }
                    guard (new < 0.85 * old && old > 1.1 * size) || lonely && new < 2.5 * size, users(c, d).isEmpty, c != d else { continue }
                    guard (isBorder[a] ? around[a].count > 2 : around[a].count > 3), (isBorder[b] ? around[b].count > 2 : around[b].count > 3) else { continue }
                    let n = simd_cross(o[b] - o[a], o[c] - o[a]) + simd_cross(o[a] - o[b], o[d] - o[b])
guard lonely || simd_dot(simd_cross(o[d] - o[a], o[c] - o[a]), n) > 0 && simd_dot(simd_cross(o[b] - o[d], o[c] - o[d]), n) > 0 else { continue }
                    faces[i] = [a, d, c]; faces[j] = [d, b, c]
                    around[b].remove(i); around[a].remove(j); around[d].insert(i); around[c].insert(j)
                    flips += 1; break
                } }
                if flips == 0 { break }
            }
        }
        // Two triangles become one face where that gives the best corners.
        var degree = points.indices.map { ring($0).count }
        var partner: [Int: Int] = [:], pairs: [(Double, Int, Int, Int, Int)] = []
        for i in faces.indices where alive[i] { for k in 0..<3 {
            let a = faces[i][k], b = faces[i][(k + 1) % 3], c = faces[i][(k + 2) % 3]
            guard let j = users(a, b).first(where: { $0 != i }), i < j, let d = faces[j].first(where: { $0 != a && $0 != b }) else { continue }
            let p = [a, d, b, c].map { o[$0] }; var worst = 0.0
            for m in 0..<4 { let u = p[(m + 1) % 4] - p[m], w = p[(m + 3) % 4] - p[m]; worst = max(worst, abs(90 - acos(max(-1, min(1, simd_dot(u, w) / max(1e-12, simd_length(u) * simd_length(w))))) * 180 / .pi)) }
            pairs.append((worst, i, j, a, b))
        } }
        pairs.sort { ($0.0, $0.1, $0.2) < ($1.0, $1.1, $1.2) }
        for (score, i, j, a, b) in pairs where score < 62 && partner[i] == nil && partner[j] == nil {
            func spare(_ v: Int) -> Bool { isBorder[v] ? degree[v] > (smoothBorder[v] ? 3 : 2) : degree[v] > 3 }
            guard spare(a), spare(b) else { continue }
            partner[i] = j; partner[j] = i; degree[a] -= 1; degree[b] -= 1
        }
        var polygons: [[Int]] = []
        for i in faces.indices where alive[i] {
            guard let j = partner[i] else { polygons.append(faces[i]); continue }
            guard i < j else { continue }
            let k = (0..<3).first { !faces[j].contains(faces[i][$0]) }!, c = faces[i][k], a = faces[i][(k + 1) % 3], b = faces[i][(k + 2) % 3]
            polygons.append([c, a, faces[j].first { $0 != a && $0 != b }!, b])
        }
        for v in points.indices where !around[v].isEmpty { points[v] = o[v] }
        // A border point that still belongs to a single face gets an edge to a new point inside it.
        var uses = [Int](repeating: 0, count: points.count)
        for f in polygons { for v in f { uses[v] += 1 } }
        faces = []
        for f in polygons {
            guard f.contains(where: { isBorder[$0] && smoothBorder[$0] && uses[$0] == 1 }) else { faces.append(f); continue }
            let middle = points.count
            points.append(f.reduce(V3.zero) { $0 + points[$1] } / Double(f.count))
            for k in f.indices { faces.append([f[k], f[(k + 1) % f.count], middle]) }
        }
    }
}
