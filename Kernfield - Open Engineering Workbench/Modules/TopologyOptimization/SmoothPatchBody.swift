//
//  SmoothPatchBody.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// A closed body of bicubic patches fitted to a triangle surface.
///
/// 1. Grid lines are cut with the surface; every crossing becomes a four-sided
///    patch between the four grid cells around it (dual contouring). Walls
///    thinner than a cell are kept, bores are filled and cut exactly later.
/// 2. The corners are relaxed on the original surface; flat faces and their
///    outlines keep their planes.
/// 3. The patches are Bezier patches after Loop and Schaefer (2008): smooth
///    where four meet, nearly smooth at other corners, fitted to the surface.
/// 4. Places where patches fold or cut each other are relaxed until none is left.
struct SmoothPatchBody {
    typealias V3 = SIMD3<Double>

    struct Bore { var center: V3; var axis: V3; var radius: Double; var low: Double; var high: Double }
    var surfaces: [ExactSurface] = []
    /// Control vertices.
    var vertices: [V3] = []
    var quads: [SIMD4<Int>] = []
    /// Exact surface of a quad or -1.
    var label: [Int] = []
    var vertexPlanes: [Set<Int>] = []
    /// 16 Bezier points per quad, u along side 0→1, v along 0→3.
    var patches: [[V3]] = []
    var failure = ""
    var creases: [[Int]] = [], corner: [Bool] = []
    var chains: [Chain] = [], faces: [Face] = []
    var plates: [PlateRepair.Outline] = []
    /// Exact faces of the original part; their labels start at `shellBase`.
    var shell: PreservedShell?
    var shellBase = 0
    /// Points on the lines around those faces, which never move.
    var held: [Bool] = [], isRimCorner: [Bool] = []
    var rim: [EdgeKey: RimPiece] = [:]
    var rimPoint: [Int: V3] = [:]
    /// Point at each corner of those lines.
    var rimCorners: [Int: Int] = [:]
}

extension SmoothPatchBody {
    struct Hit { var t: Double; var n: V3; var plane: Int }

    init(points: [V3], triangles: [SIMD3<Int>], surfaces: [ExactSurface], faceOf: [Int], outlines plates: [PlateRepair.Outline], bores: [Bore], cell h: Double, closing: Int = 0, locator: TriangleLocator, shell: PreservedShell? = nil) {
        self.surfaces = surfaces; self.shell = shell; shellBase = surfaces.firstIndex(where: \.isShell) ?? surfaces.count
        var lo = points[0], hi = points[0]; for p in points { lo = simd_min(lo, p); hi = simd_max(hi, p) }
        // The outer faces lie halfway between grid points.
        let n = SIMD3(Int(((hi.x - lo.x) / h).rounded()) + 4, Int(((hi.y - lo.y) / h).rounded()) + 4, Int(((hi.z - lo.z) / h).rounded()) + 4)
        let step = V3((hi.x - lo.x) / Double(n.x - 4), (hi.y - lo.y) / Double(n.y - 4), (hi.z - lo.z) / Double(n.z - 4))
        let base = lo - 1.5 * step
        func grid(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * n.y + y) * n.x + x }
        let total = n.x * n.y * n.z
        func position(_ i: SIMD3<Int>) -> V3 { base + step * V3(Double(i.x), Double(i.y), Double(i.z)) }

        // Crossings of the grid lines with the surface; bores are filled.
        var inside = [Bool](repeating: false, count: total)
        var crossing: [[Int: Hit]] = [[:], [:], [:]]
        // Two rounds: the first finds the material, including walls that fit
        // between two grid points, the second places the surface.
        for round in 0..<2 {
            if round == 1, closing > 0 { inside = Self.closed(inside, n, steps: closing) }
            for a in 0..<3 {
            let b = (a + 1) % 3, c = (a + 2) % 3
            var hits: [Int: [Hit]] = [:]
            for (i, tri) in triangles.enumerated() {
                let p = [points[tri.x], points[tri.y], points[tri.z]]
                let n3 = simd_cross(p[1] - p[0], p[2] - p[0]); let area = n3[a]
                guard abs(area) > 1e-12 else { continue }
                func range(_ k: Int) -> ClosedRange<Int>? {
                    // Shift by a hair, so no line runs through a corner of the mesh.
                    let l = min(p[0][k], p[1][k], p[2][k]), u = max(p[0][k], p[1][k], p[2][k]), s = k == b ? 1.234567e-5 : 2.718281e-5
                    let i0 = Int(((l - base[k] - s) / step[k]).rounded(.up)), i1 = Int(((u - base[k] - s) / step[k]).rounded(.down))
                    return i0 <= i1 ? max(0, i0)...min(n[k] - 1, max(0, i1)) : nil
                }
                guard let rb = range(b), let rc = range(c) else { continue }
                for ib in rb { for ic in rc {
                    let y = base[b] + step[b] * Double(ib) + 1.234567e-5, z = base[c] + step[c] * Double(ic) + 2.718281e-5
                    func side(_ u: V3, _ v: V3) -> Double { (v[b] - u[b]) * (z - u[c]) - (v[c] - u[c]) * (y - u[b]) }
                    let w0 = side(p[1], p[2]), w1 = side(p[2], p[0]), w2 = side(p[0], p[1])
                    guard (w0 >= 0 && w1 >= 0 && w2 >= 0) || (w0 <= 0 && w1 <= 0 && w2 <= 0) else { continue }
                    let s = w0 + w1 + w2; guard s != 0 else { continue }
                    let t = (p[0][a] * w0 + p[1][a] * w1 + p[2][a] * w2) / s
                    hits[ic * n[b] + ib, default: []].append(Hit(t: t, n: simd_normalize(n3), plane: faceOf[i]))
                } }
            }
            for ic in 0..<n[c] { for ib in 0..<n[b] {
                var list = hits[ic * n[b] + ib] ?? []
                list.sort { $0.t < $1.t }
                // Bore fill: intervals of the line inside a slightly larger cylinder.
                var fills: [(Double, Double)] = []
                var o = V3.zero; o[b] = base[b] + step[b] * Double(ib); o[c] = base[c] + step[c] * Double(ic)
                var dir = V3.zero; dir[a] = 1
                for bore in bores {
                    let r = bore.radius + 1.2, w = o - bore.center
                    let da = simd_dot(dir, bore.axis), wa = simd_dot(w, bore.axis)
                    var t0 = -Double.infinity, t1 = Double.infinity
                    if abs(da) > 1e-9 { let x = (bore.low - wa) / da, y = (bore.high - wa) / da; t0 = min(x, y); t1 = max(x, y) } else if wa < bore.low || wa > bore.high { continue }
                    let dp = dir - da * bore.axis, wp = w - wa * bore.axis
                    let A = simd_dot(dp, dp), B = simd_dot(dp, wp), C = simd_dot(wp, wp) - r * r
                    if A > 1e-9 { let D = B * B - A * C; if D <= 0 { continue }; t0 = max(t0, (-B - D.squareRoot()) / A); t1 = min(t1, (-B + D.squareRoot()) / A) } else if C > 0 { continue }
                    if t1 > t0 { fills.append((t0 - 1e-6, t1 + 1e-6)) }
                }
                func winding(_ x: Double) -> Bool {
                    if fills.contains(where: { x > $0.0 && x < $0.1 }) { return true }
                    var w = 0; for hit in list where hit.t < x { w += hit.n[a] < 0 ? 1 : -1 }
                    return w > 0
                }
                var ends = list
                for f in fills { for (x, s) in [(f.0, -1.0), (f.1, 1.0)] { var nn = V3.zero; nn[a] = s; var id = -1
                    for (k, pl) in surfaces.enumerated() where !pl.isRound && abs(abs(pl.normal[a]) - 1) < 1e-6 { var q = o; q[a] = x; if abs(simd_dot(pl.normal, q) - pl.offset) < 1e-3 { id = k; nn = pl.normal } }
                    ends.append(Hit(t: x, n: nn, plane: id)) } }
                ends.sort { $0.t < $1.t }
                var idx = SIMD3(0, 0, 0); idx[b] = ib; idx[c] = ic
                if round == 0 {
                    if a == 0 { for ia in 0..<n[a] { idx[a] = ia; if winding(base[a] + step[a] * Double(ia)) { inside[grid(idx.x, idx.y, idx.z)] = true } } }
                    var depth = 0, entry = 0.0
                    for hit in list {
                        let after = depth + (hit.n[a] < 0 ? 1 : -1)
                        if depth <= 0, after > 0 { entry = hit.t }
                        if depth > 0, after <= 0, hit.t - entry > 0.2 {
                            let low = ((entry - base[a]) / step[a]), high = ((hit.t - base[a]) / step[a])
                            if low.rounded(.down) == high.rounded(.down) {
                                idx[a] = min(n[a] - 3, max(2, Int(((low + high) / 2).rounded())))
                                inside[grid(idx.x, idx.y, idx.z)] = true
                            }
                        }
                        depth = after
                    }
                    continue
                }
                var was = false
                for ia in 0..<n[a] {
                    idx[a] = ia
                    let x = base[a] + step[a] * Double(ia), g = grid(idx.x, idx.y, idx.z)
                    let now = inside[g]
                    if ia > 0, now != was {
                        // The change of state between the two points.
                        let x0 = x - step[a]
                        var best: Hit?
                        for e in ends where e.t >= x0 - 1e-9 && e.t <= x + 1e-9 {
                            let before = winding(e.t - 2e-5), after = winding(e.t + 2e-5)
                            if before == was, after == now { if best == nil || e.plane >= 0 { best = e } }
                        }
                        if best == nil {
                            // The surface of a thin wall lies beyond the edge.
                            for e in list where (e.n[a] < 0) == now && abs(e.t - (x0 + x) / 2) < 1.5 * step[a] {
                                if best == nil || abs(e.t - (x0 + x) / 2) < abs(best!.t - (x0 + x) / 2) { best = e }
                            }
                            best?.plane = -1
                        }
                        var from = idx; from[a] = ia - 1
                        crossing[a][grid(from.x, from.y, from.z)] = best ?? Hit(t: x0 + step[a] / 2, n: { var v = V3.zero; v[a] = was ? 1 : -1; return v }(), plane: -1)
                    }
                    was = now
                }
            } }
        } }

        // Where material touches itself diagonally across a cell face and is
        // joined on both sides, four faces would share an edge. Moving one
        // grid point to the other side of the surface resolves that.
        let stride = [1, n.x, n.x * n.y]
        func joined(_ cell: Int, _ from: Int, _ to: Int) -> Bool {
            var seen: Set<Int> = [from], stack = [from]
            while let q = stack.popLast() {
                if q == to { return true }
                for a in 0..<3 {
                    let bit = ((q - cell) / stride[a]) % (a == 0 ? n.x : a == 1 ? n.y : n.z)
                    let next = bit == 0 ? q + stride[a] : q - stride[a]
                    if inside[next], seen.insert(next).inserted { stack.append(next) }
                }
            }
            return false
        }
        func flip(_ g: Int) {
            inside[g].toggle()
            for a in 0..<3 { for (edge, other, sign) in [(g - stride[a], g - stride[a], -1.0), (g, g + stride[a], 1.0)] {
                if inside[g] == inside[other] { crossing[a][edge] = nil; continue }
                let at = SIMD3(g % n.x, (g / n.x) % n.y, g / (n.x * n.y))
                var m = V3.zero; m[a] = inside[g] ? sign : -sign
                crossing[a][edge] = Hit(t: position(at)[a] + sign * 0.25 * step[a], n: m, plane: -1)
            } }
        }
        func contains(_ p: V3) -> Bool {
            let near = locator.nearest(p, within: 2 * h)
            return near.triangle >= 0 && simd_dot(locator.normals[near.triangle], p - near.point) < 0
        }
        // Corner to corner: one more grid point on each side joins the wall.
        for z in 1..<(n.z - 2) { for y in 1..<(n.y - 2) { for x in 1..<(n.x - 2) {
            let g = grid(x, y, z)
            for c in 0..<4 {
                let p = g + (c & 1) + (c >> 1) * stride[1], q = g + (1 - (c & 1)) + (1 - (c >> 1)) * stride[1] + stride[2]
                guard inside[p], inside[q], (0..<8).filter({ inside[g + ($0 & 1) + (($0 >> 1) & 1) * stride[1] + ($0 >> 2) * stride[2]] }).count == 2,
                      contains(position(SIMD3(x, y, z)) + step / 2) else { continue }
                flip(p + stride[2])
            }
        } } }
        var flips = 0
        for _ in 0..<20 {
            var changed = false
            for z in 1..<(n.z - 2) { for y in 1..<(n.y - 2) { for x in 1..<(n.x - 2) {
                let g = grid(x, y, z)
                for a in 0..<3 {
                    let b = stride[(a + 1) % 3], c = stride[(a + 2) % 3]
                    let q = [g, g + b, g + b + c, g + c]
                    guard inside[q[0]] == inside[q[2]], inside[q[1]] == inside[q[3]], inside[q[0]] != inside[q[1]] else { continue }
                    let solid = inside[q[0]] ? (q[0], q[2]) : (q[1], q[3])
                    let twice = joined(g, solid.0, solid.1) && joined(g - stride[a], solid.0, solid.1)
                    // A slanted thin wall touches the grid only diagonally.
                    var middle = position(SIMD3(x, y, z)); middle[(a + 1) % 3] += step[(a + 1) % 3] / 2; middle[(a + 2) % 3] += step[(a + 2) % 3] / 2
                    guard twice || contains(middle) else { continue }
                    var best = (-1, Double.infinity)
                    for k in q {
                        let at = position(SIMD3(k % n.x, (k / n.x) % n.y, k / (n.x * n.y)))
                        var near = Double.infinity, fixed = false
                        for d in 0..<3 { for e in [k, k - stride[d]] { if let hit = crossing[d][e] { near = min(near, abs(hit.t - at[d])); fixed = fixed || hit.plane >= 0 } } }
                        if fixed { near += 1e6 }
                        // Rather fill than open a thin wall.
                        if inside[k] { near += 1e3 }
                        if near < best.1 { best = (k, near) }
                    }
                    flip(best.0); flips += 1; changed = true
                }
            } } }
            if !changed { break }
        }

        // One vertex per surface sheet in a cell; pieces that only meet
        // diagonally stay separate.
        var vertexOf: [SIMD4<Int>: Int] = [:]   // cell + component → vertex
        var component = [Int: [Int]]()
        let corners = (0..<8).map { SIMD3($0 & 1, ($0 >> 1) & 1, $0 >> 2) }
        func setup(_ cell: SIMD3<Int>) -> [Int] {
            let id = grid(cell.x, cell.y, cell.z)
            if let known = component[id] { return known }
            var comp = [Int](repeating: -1, count: 8)
            let state = corners.map { inside[grid(cell.x + $0.x, cell.y + $0.y, cell.z + $0.z)] }
            for start in 0..<8 where state[start] && comp[start] < 0 {
                var stack = [start]; comp[start] = start
                while let q = stack.popLast() { for bit in [1, 2, 4] where state[q ^ bit] && comp[q ^ bit] < 0 { comp[q ^ bit] = start; stack.append(q ^ bit) } }
            }
            // Outside corners connect across faces; a second outside sheet only exists through a solid diagonal.
            var out = [Int](repeating: -1, count: 8)
            for start in 0..<8 where !state[start] && out[start] < 0 {
                var stack = [start]; out[start] = start
                while let q = stack.popLast() { for bits in [1, 2, 4, 3, 5, 6] where !state[q ^ bits] && out[q ^ bits] < 0 { out[q ^ bits] = start; stack.append(q ^ bits) } }
            }
            let result = (0..<8).map { state[$0] ? comp[$0] : 8 + out[$0] }
            component[id] = result
            return result
        }
        var normals: [[(V3, V3)]] = []
        func vertex(_ cell: SIMD3<Int>, _ inner: SIMD3<Int>, _ outer: SIMD3<Int>) -> Int {
            let comp = setup(cell)
            func local(_ q: SIMD3<Int>) -> Int { (q.x - cell.x) | (q.y - cell.y) << 1 | (q.z - cell.z) << 2 }
            let key = SIMD4(grid(cell.x, cell.y, cell.z), comp[local(inner)], comp[local(outer)], 0)
            if let v = vertexOf[key] { return v }
            vertexOf[key] = vertices.count
            vertices.append(position(cell) + step / 2)
            vertexPlanes.append([]); normals.append([])
            return vertices.count - 1
        }
        for a in 0..<3 {
            let b = (a + 1) % 3, c = (a + 2) % 3
            for (id, hit) in crossing[a].sorted(by: { $0.key < $1.key }) {
                let from = SIMD3(id % n.x, (id / n.x) % n.y, id / (n.x * n.y))
                var to = from; to[a] += 1
                let first = inside[id], inner = first ? from : to, outer = first ? to : from
                var q = position(from); q[a] = hit.t
                var ids: [Int] = []
                for (db, dc) in [(-1, -1), (0, -1), (0, 0), (-1, 0)] {
                    var cell = from; cell[b] += db; cell[c] += dc
                    let v = vertex(cell, inner, outer)
                    ids.append(v); normals[v].append((q, hit.n))
                    if hit.plane >= 0 { vertexPlanes[v].insert(hit.plane) }
                }
                if !first { ids.reverse() }
                quads.append(SIMD4(ids[0], ids[1], ids[2], ids[3])); label.append(hit.plane)
            }
        }
        for v in vertices.indices {
            let list = normals[v]; let mass = list.map(\.0).reduce(V3.zero, +) / Double(list.count)
            var x = mass
            for _ in 0..<60 { var f = V3.zero; for (q, m) in list { f += m * simd_dot(m, q - x) }; x += f / Double(list.count) * 1.4 }
            vertices[v] = simd_clamp(x, mass - 0.8 * step, mass + 0.8 * step)
        }
        self.plates = plates
        dropCrumbs(smallest: pow(2.5 * h, 3))
        dropSmallFlats(keep: bores)
        guard checkManifold() else { return }
        separateFlats()
        held = Array(repeating: false, count: vertices.count); isRimCorner = held
        attachShell(cell: h)
        guard failure.isEmpty else { return }
        snap()
        creases = crease()
        smooth(locator, passes: 16, reach: h)
    }

    /// Round holes between two flat faces, found from their rims.
    static func bores(points: [V3], triangles: [SIMD3<Int>], planes: [(normal: V3, offset: Double)], faceOf: [Int]) -> [Bore] {
        var owner: [EdgeKey: [Int]] = [:]
        for (i, t) in triangles.enumerated() { for k in 0..<3 { owner[EdgeKey(t[k], t[(k + 1) % 3]), default: []].append(faceOf[i]) } }
        var around = [[Int]](repeating: [], count: points.count)
        for (i, t) in triangles.enumerated() { for k in 0..<3 { around[t[k]].append(i) } }
        var rims = [[EdgeKey]](repeating: [], count: planes.count), members = [[Int]](repeating: [], count: planes.count)
        for (e, f) in owner { for k in Set(f) where k >= 0 && f.contains(where: { $0 != k }) { rims[k].append(e) } }
        for (i, f) in faceOf.enumerated() where f >= 0 { members[f] += [triangles[i].x, triangles[i].y, triangles[i].z] }
        var found: [Bore] = []
        for (f, plane) in planes.enumerated() {
            let n = plane.normal
            let a = simd_normalize(simd_cross(n, abs(n.x) < 0.9 ? V3(1, 0, 0) : V3(0, 1, 0))), b = simd_cross(n, a)
            // Rims as connected chains.
            var next: [Int: [Int]] = [:]
            for e in rims[f].sorted(by: { ($0.a, $0.b) < ($1.a, $1.b) }) { next[e.a, default: []].append(e.b); next[e.b, default: []].append(e.a) }
            var seen = Set<Int>()
            for start in next.keys.sorted() where !seen.contains(start) {
                var chain = [start], i = 0; seen.insert(start)
                while i < chain.count { for w in next[chain[i]]! where seen.insert(w).inserted { chain.append(w) }; i += 1 }
                guard chain.count >= 10 else { continue }
                let flat = chain.map { SIMD2(simd_dot(points[$0], a), simd_dot(points[$0], b)) }
                var best: (count: Int, center: SIMD2<Double>, radius: Double) = (0, .zero, 0)
                for t in 0..<min(400, chain.count * 12) {
                    let p = flat[t % flat.count], q = flat[(t * 7 + flat.count / 3) % flat.count], r = flat[(t * 13 + 2 * flat.count / 3) % flat.count]
                    let u = q - p, v = r - p, d = 2 * (u.x * v.y - u.y * v.x)
                    guard abs(d) > 1e-3 else { continue }
                    let uu = simd_length_squared(u), vv = simd_length_squared(v)
                    let c = p + SIMD2(v.y * uu - u.y * vv, u.x * vv - v.x * uu) / d, radius = simd_distance(c, p)
                    guard radius > 0.5, radius < 200 else { continue }
                    let hits = flat.filter { abs(simd_distance($0, c) - radius) < 0.01 + 0.004 * radius }
                    if hits.count > best.count, Set(hits.map { Int((atan2($0.y - c.y, $0.x - c.x) / .pi + 1) * 6) % 12 }).count >= 7 { best = (hits.count, c, radius) }
                }
                guard best.count >= 9 else { continue }
                func tidy(_ x: Double) -> Double { let r = (x * 20).rounded(.toNearestOrAwayFromZero) / 20; return abs(r - x) < 0.015 ? r : x }
                var center: V3 = a * best.center.x; center += b * best.center.y
                // The wall of a hole runs into the material, that of a boss away from it.
                var below = 0, above = 0
                for v in chain { for t in around[v] where faceOf[t] != f {
                    let q = triangles[t], w = (points[q.x] + points[q.y] + points[q.z]) / 3 - center, flatPart = w - n * simd_dot(w, n)
                    guard abs(simd_length(flatPart) - best.radius) < 0.15 * best.radius else { continue }
                    let wall = simd_cross(points[q.y] - points[q.x], points[q.z] - points[q.x])
                    if simd_dot(w, n) < plane.offset, simd_dot(wall, flatPart) < 0 { below += 1 } else { above += 1 }
                } }
                guard below > 2 * above else { continue }
                center = V3(tidy(center.x), tidy(center.y), tidy(center.z))
                let radius = tidy(best.radius)
                var depth = Double.infinity
                for (g, other) in planes.enumerated() where simd_dot(other.normal, n) < -1 + 1e-6 {
                    let distance = plane.offset + other.offset
                    guard distance > 0.2, distance < depth else { continue }
                    let near = members[g].filter { let w = points[$0] - center, l = simd_length(w - n * simd_dot(w, n)); return l > 0.9 * radius && l < radius + 2.5 }
                    let around = Set(near.map { let w = points[$0] - center; return Int((atan2(simd_dot(w, b), simd_dot(w, a)) / .pi + 1) * 4) % 8 })
                    if around.count >= 7 { depth = distance }
                }
                guard depth.isFinite else { continue }
                let bore = Bore(center: center, axis: n, radius: radius, low: plane.offset - depth, high: plane.offset)
                let middle = center + n * (plane.offset - depth / 2)
                if !found.contains(where: { let w = middle - $0.center; return abs(simd_dot($0.axis, n)) > 0.999 && simd_length(w - $0.axis * simd_dot(w, $0.axis)) < 0.5 * radius && simd_dot(w, $0.axis) > $0.low && simd_dot(w, $0.axis) < $0.high }) { found.append(bore) }
            }
        }
        return found
    }

    /// Fills pores and slits narrower than about two cells per step.
    private static func closed(_ inside: [Bool], _ n: SIMD3<Int>, steps: Int) -> [Bool] {
        let stride = [1, n.x, n.x * n.y]
        func spread(_ g: [Bool], _ value: Bool) -> [Bool] {
            var r = g
            for z in 1..<(n.z - 1) { for y in 1..<(n.y - 1) { for x in 1..<(n.x - 1) {
                let i = (z * n.y + y) * n.x + x
                if g[i] != value, stride.contains(where: { g[i - $0] == value || g[i + $0] == value }) { r[i] = value }
            } } }
            return r
        }
        // Not across the outer border of the grid.
        var r = inside; for _ in 0..<steps { r = spread(r, true) }; for _ in 0..<steps { r = spread(r, false) }
        return inside.indices.map { inside[$0] || r[$0] }
    }

    /// Tiny closed pieces: slits and pores that the raster cut off from the outside.
    private mutating func dropCrumbs(smallest: Double) {
        var group = Array(vertices.indices)
        func root(_ v: Int) -> Int { var r = v; while group[r] != r { group[r] = group[group[r]]; r = group[r] }; return r }
        for q in quads { for k in 1..<4 { group[root(q[k])] = root(q[0]) } }
        var volume: [Int: Double] = [:]
        for q in quads { let p = (0..<4).map { vertices[q[$0]] }; volume[root(q[0]), default: 0] += (simd_dot(p[0], simd_cross(p[1], p[2])) + simd_dot(p[0], simd_cross(p[2], p[3]))) / 6 }
        let keep = quads.indices.filter { abs(volume[root(quads[$0][0])]!) > smallest }
        guard keep.count < quads.count, !keep.isEmpty else { return }
        let used = Set(keep.flatMap { i in (0..<4).map { quads[i][$0] } }).sorted()
        var number = [Int](repeating: -1, count: vertices.count); for (i, v) in used.enumerated() { number[v] = i }
        label = keep.map { label[$0] }
        quads = keep.map { let q = quads[$0]; return SIMD4(number[q[0]], number[q[1]], number[q[2]], number[q[3]]) }
        vertices = used.map { vertices[$0] }; vertexPlanes = used.map { vertexPlanes[$0] }
    }

    /// Where the shape only grazes a plane it stays curved.
    private mutating func dropSmallFlats(keep bores: [Bore]) {
        var beside: [EdgeKey: [Int]] = [:]
        for (i, q) in quads.enumerated() { for k in 0..<4 { beside[EdgeKey(q[k], q[(k + 1) % 4]), default: []].append(i) } }
        func near(_ i: Int) -> Bool {
            let m = (vertices[quads[i][0]] + vertices[quads[i][2]]) / 2
            return bores.contains { let w = m - $0.center, x = simd_dot(w, $0.axis); return x > $0.low - 2 && x < $0.high + 2 && simd_length(w - x * $0.axis) < 2 * $0.radius }
        }
        for _ in 0..<4 {
            for i in quads.indices where label[i] >= 0 && !near(i) {
                let free = (0..<4).filter { k in beside[EdgeKey(quads[i][k], quads[i][(k + 1) % 4])]!.contains { label[$0] < 0 } }.count
                if free >= 3 { label[i] = -1 }
            }
        }
        var seen = [Bool](repeating: false, count: quads.count)
        for start in quads.indices where label[start] >= 0 && !seen[start] {
            var part = [start], next = 0; seen[start] = true
            while next < part.count {
                let q = quads[part[next]]
                for k in 0..<4 { for j in beside[EdgeKey(q[k], q[(k + 1) % 4])]! where !seen[j] && label[j] == label[start] { seen[j] = true; part.append(j) } }
                next += 1
            }
            if part.count < 4, !part.contains(where: near) { for i in part { label[i] = -1 } }
        }
        vertexPlanes = Array(repeating: [], count: vertices.count)
        for (i, q) in quads.enumerated() where label[i] >= 0 { for k in 0..<4 { vertexPlanes[q[k]].insert(label[i]) } }
    }

    /// Evens out the steps the voxel grid leaves in the triangles.
    static func calm(points: [V3], triangles: [SIMD3<Int>], faceOf: [Int], surfaces: [ExactSurface], passes: Int) -> [V3] {
        var flat = [Set<Int>](repeating: [], count: points.count), around = [Set<Int>](repeating: [], count: points.count), rim = around
        var owner: [EdgeKey: [Int]] = [:]
        for (i, t) in triangles.enumerated() { for k in 0..<3 {
            if faceOf[i] >= 0 { flat[t[k]].insert(faceOf[i]) }
            around[t[k]].formUnion([t[(k + 1) % 3], t[(k + 2) % 3]])
            owner[EdgeKey(t[k], t[(k + 1) % 3]), default: []].append(faceOf[i])
        } }
        for (e, f) in owner where Set(f).count > 1 { rim[e.a].insert(e.b); rim[e.b].insert(e.a) }
        let links: [[Int]] = points.indices.map { v in
            if flat[v].isEmpty { return around[v].sorted() }
            if flat[v].contains(where: { surfaces[$0].isShell }) { return [] }
            return flat[v].count == 1 && rim[v].count == 2 ? rim[v].sorted() : []
        }
        var p = points
        for pass in 0..<(2 * passes) {
            let old = p, w = pass % 2 == 0 ? 0.5 : -0.52
            for v in p.indices where !links[v].isEmpty {
                var sum = V3.zero; for n in links[v] { sum += old[n] }
                p[v] = old[v] + w * (sum / Double(links[v].count) - old[v])
                if let f = flat[v].first { p[v] = surfaces[f].project(p[v]) }
            }
        }
        return p
    }

    private mutating func snap() { for v in vertices.indices { snap(v) } }
    mutating func snap(_ v: Int) {
        guard !vertexPlanes[v].isEmpty, !held[v] else { return }
        vertices[v] = ExactSurface.project(vertices[v], onto: vertexPlanes[v].sorted(), of: surfaces)
    }
    /// The known outline of a plate beside a point of its face.
    func plateOutline(_ p: V3, _ surface: Int) -> V3? {
        for o in plates where o.plane == surface { if let hit = PlateRepair.onOutline(p, o, surfaces: surfaces, within: 1.2) { return hit.point } }
        return nil
    }

    /// A face that meets itself, or two faces that meet, in a single point give way there.
    mutating func separateFlats() {
        var at = [[Int]](repeating: [], count: vertices.count)
        for (i, q) in quads.enumerated() { for k in 0..<4 { at[q[k]].append(i) } }
        for _ in 0..<20 {
            var changed = false
            for v in vertices.indices {
                // Quads around the point, in groups of one label.
                var left = at[v], groups: [[Int]] = []
                while let first = left.popLast() {
                    var group = [first], i = 0
                    while i < group.count {
                        let s = (0..<4).first { quads[group[i]][$0] == v }!, a = quads[group[i]][(s + 1) % 4], b = quads[group[i]][(s + 3) % 4]
                        for j in left where label[j] == label[first] && (0..<4).contains(where: { quads[j][$0] == a || quads[j][$0] == b }) { group.append(j) }
                        left.removeAll { group.contains($0) }; i += 1
                    }
                    groups.append(group)
                }
                let labels = groups.map { label[$0[0]] }
                guard Set(labels).count < labels.count else { continue }
                let flat = groups.indices.filter { labels[$0] >= 0 }, twice = flat.filter { k in labels.filter { $0 == labels[k] }.count > 1 }
                guard let least = (twice.isEmpty ? flat : twice).min(by: { groups[$0].count < groups[$1].count }) else { continue }
                for i in groups[least] { label[i] = -1 }
                changed = true
            }
            if !changed { break }
        }
        vertexPlanes = Array(repeating: [], count: vertices.count)
        for (i, q) in quads.enumerated() where label[i] >= 0 { for k in 0..<4 { vertexPlanes[q[k]].insert(label[i]) } }
    }

    struct EdgeKey: Hashable { var a: Int, b: Int; init(_ x: Int, _ y: Int) { a = min(x, y); b = max(x, y) } }

    private mutating func checkManifold() -> Bool {
        var use: [EdgeKey: Int] = [:]
        for q in quads { for k in 0..<4 { if q[k] == q[(k + 1) % 4] { failure = "degenerate quad"; return false }; use[EdgeKey(q[k], q[(k + 1) % 4]), default: 0] += 1 } }
        let bad = use.values.filter { $0 != 2 }.count
        if bad > 0 { failure = "\(bad) edges without two faces"; return false }
        return true
    }

    /// Crease neighbours of each vertex.
    private func crease() -> [[Int]] {
        var faces: [EdgeKey: [Int]] = [:]
        for (i, q) in quads.enumerated() { for k in 0..<4 { faces[EdgeKey(q[k], q[(k + 1) % 4]), default: []].append(i) } }
        var result = [[Int]](repeating: [], count: vertices.count)
        for (e, f) in faces where label[f[0]] != label[f[1]] { result[e.a].append(e.b); result[e.b].append(e.a) }
        return result.map { $0.sorted() }
    }

    /// Evens out the raster; the points stay on the original and on the exact faces.
    private mutating func smooth(_ locator: TriangleLocator, passes: Int, reach: Double) {
        var ring = [[Int]](repeating: [], count: vertices.count)
        // Neighbours count four times (from both quads), diagonals once.
        for q in quads { for k in 0..<4 { let a = q[(k + 1) % 4], b = q[(k + 3) % 4]; ring[q[k]] += [a, a, b, b, q[(k + 2) % 4]] } }
        for pass in 0..<passes {
            var next = vertices
            for v in vertices.indices {
                if creases[v].count > 2 || vertexPlanes[v].count > 2 || held[v] { continue }
                let target: V3 = creases[v].count == 2 ? (vertices[creases[v][0]] + vertices[creases[v][1]]) / 2 : ring[v].reduce(V3.zero) { $0 + vertices[$1] } / Double(ring[v].count)
                // Outlines of flat faces follow the raster, so they move without coming back.
                next[v] = vertices[v] + (creases[v].count == 2 ? (pass % 2 == 0 ? 0.5 : -0.4) : 0.5) * (target - vertices[v])
            }
            vertices = next
            let facing = vertexNormals(vertices)
            for v in vertices.indices where !held[v] {
                if vertexPlanes[v].isEmpty { let near = locator.nearest(vertices[v], facing: facing[v], within: reach); if near.distance < reach { vertices[v] = near.point } }
                else if vertexPlanes[v].count == 1, creases[v].count == 2, let known = plateOutline(vertices[v], vertexPlanes[v].first!) { vertices[v] = known }
                snap(v)
            }
        }
    }

    /// Bezier points of all patches from the control vertices (after Loop & Schaefer).
    func bezier(_ c: [V3], creases: [[Int]], corner: [Bool]) -> (patches: [[V3]], limit: [V3]) {
        var valence = [Int](repeating: 0, count: c.count)
        for q in quads { for k in 0..<4 { valence[q[k]] += 1 } }
        // Quads between two creases belong together.
        var sector: [Int: Int] = [:]
        var next: [EdgeKey: [Int]] = [:]
        for (i, q) in quads.enumerated() { for k in 0..<4 { next[EdgeKey(q[k], q[(k + 1) % 4]), default: []].append(i) } }
        let creased = Set(creases.enumerated().flatMap { v, l in l.map { EdgeKey(v, $0) } })
        for (i, q) in quads.enumerated() { for k in 0..<4 {
            let v = q[k]
            guard !creases[v].isEmpty else { sector[4 * i + k] = valence[v]; continue }
            var seen: Set<Int> = [i], stack = [i]
            while let f = stack.popLast() {
                let s = (0..<4).first { quads[f][$0] == v }!
                for w in [quads[f][(s + 1) % 4], quads[f][(s + 3) % 4]] where !creased.contains(EdgeKey(v, w)) {
                    for g in next[EdgeKey(v, w)]! where !seen.contains(g) { seen.insert(g); stack.append(g) }
                }
            }
            sector[4 * i + k] = max(4, 2 * seen.count)
        } }
        func inner(_ i: Int, _ k: Int) -> V3 {
            let q = quads[i], m = Double(sector[4 * i + k]!)
            let a: V3 = c[q[k]] * m, b: V3 = 2 * (c[q[(k + 1) % 4]] + c[q[(k + 3) % 4]])
            return (a + b + c[q[(k + 2) % 4]]) / (m + 5)
        }
        var f = [[V3]](repeating: [], count: quads.count)
        for i in quads.indices { f[i] = (0..<4).map { inner(i, $0) } }
        var limit = [V3](repeating: .zero, count: c.count)
        for (i, q) in quads.enumerated() { for k in 0..<4 { limit[q[k]] += f[i][k] / Double(valence[q[k]]) } }
        for v in c.indices {
            if corner[v] { limit[v] = c[v] } else if creases[v].count == 2 { limit[v] = (c[creases[v][0]] + 4 * c[v] + c[creases[v][1]]) / 6 }
        }
        func edge(_ v: Int, _ w: Int) -> V3 {
            let key = EdgeKey(v, w)
            if creased.contains(key) { return (2 * c[v] + c[w]) / 3 }
            let g = next[key]!
            func at(_ i: Int) -> V3 { f[i][(0..<4).first { quads[i][$0] == v }!] }
            return (at(g[0]) + at(g[1])) / 2
        }
        let patches = quads.indices.map { i -> [V3] in
            let q = quads[i]
            return [limit[q[0]], edge(q[0], q[1]), edge(q[1], q[0]), limit[q[1]],
                    edge(q[0], q[3]), f[i][0], f[i][1], edge(q[1], q[2]),
                    edge(q[3], q[0]), f[i][3], f[i][2], edge(q[2], q[1]),
                    limit[q[3]], edge(q[3], q[2]), edge(q[2], q[3]), limit[q[2]]]
        }
        return (patches, limit)
    }

    func vertexNormals(_ p: [V3]) -> [V3] {
        var n = [V3](repeating: .zero, count: p.count)
        for q in quads { let m = simd_cross(p[q[2]] - p[q[0]], p[q[3]] - p[q[1]]); for k in 0..<4 { n[q[k]] += m } }
        return n.map { let l = simd_length($0); return l > 1e-12 ? $0 / l : $0 }
    }
    static func normal(_ b: [V3]) -> V3 {
        let n = simd_cross(b[15] - b[0], b[12] - b[3]), l = simd_length(n)
        return l > 1e-12 ? n / l : n
    }

    static func point(_ b: [V3], _ u: Double, _ v: Double) -> V3 {
        func w(_ t: Double) -> [Double] { let s = 1 - t; return [s * s * s, 3 * s * s * t, 3 * s * t * t, t * t * t] }
        let wu = w(u), wv = w(v); var p = V3.zero
        for j in 0..<4 { for i in 0..<4 { p += b[4 * j + i] * (wu[i] * wv[j]) } }
        return p
    }

    /// Patches that fold over or cut through another one.
    func defects(among chosen: [Int]? = nil) -> (folded: [Int], crossing: [Int]) {
        var corners: [V3] = [], triangles: [SIMD3<Int>] = [], owner: [Int] = [], folded: [Int] = []
        corners.reserveCapacity(patches.count * 10)
        var index: [SIMD3<Int64>: Int] = [:]
        func id(_ p: V3) -> Int { let key = SIMD3<Int64>((p * 1e7).rounded(.toNearestOrAwayFromZero)); if let i = index[key] { return i }; index[key] = corners.count; corners.append(p); return corners.count - 1 }
        for i in chosen ?? Array(patches.indices) {
            let n = 3, b = patches[i]
            var g: [V3] = [], bad = false
            for y in 0...n { for x in 0...n { g.append(Self.point(b, Double(x) / Double(n), Double(y) / Double(n))) } }
            let whole = Self.normal(b), ids = g.map(id)
            for y in 0..<n { for x in 0..<n {
                let a = y * (n + 1) + x, k = [a, a + 1, a + n + 2, a + n + 1]
                let m = simd_cross(g[k[2]] - g[k[0]], g[k[3]] - g[k[1]]), l = simd_length(m)
                if l < 1e-9 || simd_dot(m / l, whole) <= 0.1 { bad = true }
                for t in [SIMD3(ids[k[0]], ids[k[1]], ids[k[2]]), SIMD3(ids[k[0]], ids[k[2]], ids[k[3]])] where t.x != t.y && t.y != t.z && t.x != t.z { triangles.append(t); owner.append(i) }
            } }
            if bad { folded.append(i) }
        }
        let pairs = Self.crossings(corners, triangles)
        return (folded, Set(pairs.flatMap { [owner[Int($0.x)], owner[Int($0.y)]] }).sorted())
    }

    struct Quality { var mean = 0.0, p99 = 0.0, largest = 0.0, folds = 0, crossings = 0, flatCorners = 0, missed = 0.0 }
    /// Compares the patches with the original surface and looks for places a CAD kernel would reject.
    func quality(_ locator: TriangleLocator, bores: [Bore], exactPoints: [Bool] = []) -> Quality {
        var result = Quality(), distance: [Double] = []
        for (i, b) in patches.enumerated() {
            for (x, y) in [(0.0, 0.0), (0.33, 0.33), (0.67, 0.33), (0.33, 0.67), (0.67, 0.67)] {
                let p = Self.point(b, x, y)
                if label[i] < 0 || !bores.contains(where: { let w = p - $0.center, x = simd_dot(w, $0.axis); return x > $0.low - 2 && x < $0.high + 2 && simd_length(w - x * $0.axis) < $0.radius + 1.5 }) { distance.append(locator.nearest(p).distance) }
            }
        }
        distance.sort()
        result.mean = distance.reduce(0, +) / Double(distance.count); result.p99 = distance[distance.count * 99 / 100]; result.largest = distance.last!
        // The other way round: parts of the original without a patch or an exact face nearby.
        var corners: [V3] = [], triangles: [SIMD3<Int>] = []
        for b in patches {
            let first = corners.count
            for y in 0...2 { for x in 0...2 { corners.append(Self.point(b, Double(x) / 2, Double(y) / 2)) } }
            for y in 0..<2 { for x in 0..<2 { let a = first + 3 * y + x; triangles.append(SIMD3(a, a + 1, a + 4)); triangles.append(SIMD3(a, a + 4, a + 3)) } }
        }
        let own = TriangleLocator(corners, triangles, cell: 3), exact = Set(faces.map(\.surface)).map { surfaces[$0] }.filter { !$0.isShell }
        for (i, p) in locator.p.enumerated() where !(i < exactPoints.count && exactPoints[i]) && !exact.contains(where: { simd_distance($0.project(p), p) < 0.3 }) && !bores.contains(where: { let w = p - $0.center, x = simd_dot(w, $0.axis); return x > $0.low - 1 && x < $0.high + 1 && simd_length(w - x * $0.axis) < $0.radius + 2.8 }) { result.missed = max(result.missed, own.nearest(p).distance) }
        result.flatCorners = badCorners().count
        let found = defects()
        result.folds = found.folded.count; result.crossings = found.crossing.count + crossingsWithShell()
        return result
    }

    /// Pairs of triangles that cut through each other without sharing a corner.
    static func crossings(_ p: [V3], _ t: [SIMD3<Int>]) -> [SIMD2<Int32>] {
        var size = 0.0
        for q in t { size += simd_distance(p[q.x], p[q.y]) / Double(t.count) }
        guard size > 1e-9 else { return [] }
        let cell = 2 * size
        var bins: [SIMD3<Int32>: [Int32]] = [:]
        bins.reserveCapacity(t.count)
        func box(_ q: SIMD3<Int>) -> (V3, V3) { (simd_min(p[q.x], simd_min(p[q.y], p[q.z])), simd_max(p[q.x], simd_max(p[q.y], p[q.z]))) }
        func bin(_ v: V3) -> SIMD3<Int32> { SIMD3<Int32>((v / cell).rounded(.down)) }
        for (i, q) in t.enumerated() { let (l, h) = box(q), a = bin(l), b = bin(h); for x in a.x...b.x { for y in a.y...b.y { for z in a.z...b.z { bins[SIMD3(x, y, z), default: []].append(Int32(i)) } } } }
        /// Does the segment run through the inside of the triangle?
        func cuts(_ a: V3, _ b: V3, _ q: SIMD3<Int>) -> Bool {
            let o = p[q.x], e = p[q.y] - o, f = p[q.z] - o, n = simd_cross(e, f), da = simd_dot(n, a - o), db = simd_dot(n, b - o), small = 1e-7 * simd_length(n)
            guard (da > small && db < -small) || (da < -small && db > small) else { return false }
            let x = a + (b - a) * (da / (da - db)) - o, nn = simd_dot(n, n)
            let u = simd_dot(simd_cross(x, f), n) / nn, v = simd_dot(simd_cross(e, x), n) / nn
            return u > 1e-9 && v > 1e-9 && u + v < 1 - 1e-9
        }
        var found = Set<SIMD2<Int32>>()
        for list in bins.values { for i in list.indices { for j in (i + 1)..<max(i + 1, list.count) {
            let a = t[Int(list[i])], b = t[Int(list[j])]
            if (0..<3).contains(where: { k in b[k] == a.x || b[k] == a.y || b[k] == a.z }) { continue }
            let (la, ha) = box(a), (lb, hb) = box(b)
            guard la.x <= hb.x, lb.x <= ha.x, la.y <= hb.y, lb.y <= ha.y, la.z <= hb.z, lb.z <= ha.z else { continue }
            if (0..<3).contains(where: { cuts(p[a[$0]], p[a[($0 + 1) % 3]], b) || cuts(p[b[$0]], p[b[($0 + 1) % 3]], a) }) { found.insert(SIMD2(min(list[i], list[j]), max(list[i], list[j]))) }
        } } }
        return found.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
    }
}
