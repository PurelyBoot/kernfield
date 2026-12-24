//
//  CADReadySurface.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// Prepares a smooth triangle mesh for use as a CAD solid. A CAD kernel can
/// only cut a body whose surface never touches or crosses itself, and slows
/// down with every face. So this
/// 1. separates places where the surface touches itself in an edge or a point,
/// 2. collapses edges as long as the surface stays within the tolerance.
/// Flat faces of the part keep their exact planes.
struct CADReadySurface {
    struct Options {
        /// Largest accepted distance to the original surface [mm], less on small parts.
        var tolerance = 0.25
        /// Simplification stops here even if the tolerance allows more.
        var targetTriangles = 6000
        /// Thinner triangles are removed or not created [mm].
        var minimumHeight = 0.02
        /// Gap opened where the surface touches itself [mm].
        var contactGap = 0.05
    }

    private(set) var points: [SIMD3<Double>]
    private(set) var triangles: [SIMD3<Int>]
    private let options: Options

    private struct Plane { var normal: SIMD3<Double>; var offset: Double }
    /// Sum of squared distances to the planes of the merged triangles.
    private struct Quadric {
        var a = simd_double3x3(), b = SIMD3<Double>.zero, c = 0.0
        init() {}
        init(normal n: SIMD3<Double>, offset d: Double) {
            a = simd_double3x3(n * n.x, n * n.y, n * n.z)
            b = -d * n
            c = d * d
        }
        static func + (l: Quadric, r: Quadric) -> Quadric {
            var q = Quadric()
            q.a = l.a + r.a
            q.b = l.b + r.b
            q.c = l.c + r.c
            return q
        }
        func error(_ p: SIMD3<Double>) -> Double { max(0, simd_dot(p, a * p) + 2 * simd_dot(b, p) + c) }
        var minimum: SIMD3<Double>? {
            // Flat neighbourhoods have no unique minimum.
            guard abs(a.determinant) > 1e-3 else { return nil }
            return -(a.inverse * b)
        }
    }

    init(points: [SIMD3<Double>], triangles: [SIMD3<Int>], sides: [[(edge: Int, forward: Bool)]], options: Options = Options()) {
        self.points = points
        self.triangles = triangles
        var low = points.first ?? .zero, high = low
        for p in points { low = simd_min(low, p); high = simd_max(high, p) }
        let size = simd_distance(low, high)
        var scaled = options
        scaled.tolerance = min(options.tolerance, 1e-3 * size)
        scaled.minimumHeight = min(options.minimumHeight, 1e-4 * size)
        scaled.contactGap = min(options.contactGap, 1e-3 * size)
        self.options = scaled
        let planes = flatFaces(sides: sides)
        separateContacts(sides: sides, planes: planes.planes, faceOf: planes.faceOf)
        simplify(planes: planes.planes, faceOf: planes.faceOf)
    }

    private func normal(_ t: SIMD3<Int>) -> SIMD3<Double> { simd_cross(points[t.y] - points[t.x], points[t.z] - points[t.x]) }

    /// Large connected flat areas; `faceOf` holds the plane of each triangle or -1.
    /// The large flat faces of a surface.
    static func flat(points: [SIMD3<Double>], triangles: [SIMD3<Int>], sides: [[(edge: Int, forward: Bool)]]) -> (planes: [(normal: SIMD3<Double>, offset: Double)], faceOf: [Int]) {
        let s = CADReadySurface(raw: points, triangles); let f = s.flatFaces(sides: sides); return (f.planes.map { ($0.normal, $0.offset) }, f.faceOf)
    }
    private init(raw: [SIMD3<Double>], _ t: [SIMD3<Int>]) { points = raw; triangles = t; options = Options() }
    private func flatFaces(sides: [[(edge: Int, forward: Bool)]]) -> (planes: [Plane], faceOf: [Int]) {
        var users: [Int: [Int]] = [:]
        for (t, side) in sides.enumerated() { for s in side { users[s.edge, default: []].append(t) } }
        var low = points[0], high = points[0]
        for p in points { low = simd_min(low, p); high = simd_max(high, p) }
        let normals = triangles.map(normal)
        // A few triangles in one plane also occur on curved surfaces.
        let areas = normals.map { simd_length($0) / 2 }.sorted()
        let limit = max(2e-4 * simd_length_squared(high - low), 12 * areas[areas.count / 2])
        var faceOf = [Int](repeating: -1, count: triangles.count), visited = [Bool](repeating: false, count: triangles.count)
        var planes: [Plane] = []
        let order = triangles.indices.sorted { simd_length_squared(normals[$0]) > simd_length_squared(normals[$1]) }
        for seed in order where !visited[seed] {
            let length = simd_length(normals[seed])
            guard length > 1e-6 else { break }
            let n = normals[seed] / length, d = simd_dot(n, points[triangles[seed].x])
            var region = [seed], next = 0, sum = normals[seed]
            visited[seed] = true
            while next < region.count {
                for s in sides[region[next]] {
                    for t in users[s.edge] ?? [] where !visited[t] {
                        let tri = triangles[t]
                        guard (0..<3).allSatisfy({ abs(simd_dot(n, points[tri[$0]]) - d) < 2e-4 }), simd_dot(normals[t], n) > -1e-9 else { continue }
                        visited[t] = true
                        region.append(t)
                        sum += normals[t]
                    }
                }
                next += 1
            }
            if simd_length(sum) / 2 > limit {
                let m = simd_normalize(sum)
                var offset = 0.0
                for t in region { offset += simd_dot(m, points[triangles[t].x]) / Double(region.count) }
                for t in region { faceOf[t] = planes.count }
                planes.append(Plane(normal: m, offset: offset))
            } else if region.count > 1 {
                for t in region where t != seed { visited[t] = false }
            }
        }
        return (planes, faceOf)
    }

    private func planeSets(_ faceOf: [Int]) -> [Set<Int>] {
        var sets = [Set<Int>](repeating: [], count: points.count)
        for (t, tri) in triangles.enumerated() where faceOf[t] >= 0 { for k in 0..<3 { sets[tri[k]].insert(faceOf[t]) } }
        return sets
    }

    /// Triangles around a point that are not connected through shared edges
    /// get their own copy of the point, moved a little into the material.
    private mutating func separateContacts(sides: [[(edge: Int, forward: Bool)]], planes: [Plane], faceOf: [Int]) {
        var other: [Int: [Int]] = [:]
        for (t, side) in sides.enumerated() { for s in side { other[s.edge, default: []].append(t) } }
        var around = [[Int]](repeating: [], count: points.count)
        for (t, tri) in triangles.enumerated() { for k in 0..<3 { around[tri[k]].append(t) } }
        var moved: [Int] = []
        for v in around.indices where around[v].count > 1 {
            var left = Set(around[v]), fans: [[Int]] = []
            while let start = left.first {
                left.remove(start)
                var fan = [start], next = 0
                while next < fan.count {
                    let t = fan[next], tri = triangles[t]
                    for k in 0..<3 where tri[k] == v || tri[(k + 1) % 3] == v {
                        for n in other[sides[t][k].edge] ?? [] where left.remove(n) != nil { fan.append(n) }
                    }
                    next += 1
                }
                fans.append(fan)
            }
            guard fans.count > 1 else { continue }
            for (i, fan) in fans.enumerated() {
                var index = v
                if i > 0 {
                    index = points.count
                    points.append(points[v])
                    for t in fan { for k in 0..<3 where triangles[t][k] == v { triangles[t][k] = index } }
                }
                moved.append(index)
            }
        }
        guard !moved.isEmpty else { return }
        var sums = [SIMD3<Double>](repeating: .zero, count: points.count)
        for tri in triangles {
            let n = normal(tri)
            guard simd_length(n) > 1e-12 else { continue }
            for k in 0..<3 { sums[tri[k]] += simd_normalize(n) }
        }
        let sets = planeSets(faceOf)
        for v in moved {
            var direction = -sums[v]
            for _ in 0..<8 { for p in sets[v] { direction -= planes[p].normal * simd_dot(planes[p].normal, direction) } }
            if simd_length(direction) > 1e-6 { points[v] += simd_normalize(direction) * options.contactGap }
        }
    }

    private struct Candidate { var cost: Double; var u: Int; var v: Int; var stamp: Int }

    private mutating func simplify(planes: [Plane], faceOf: [Int]) {
        let sets = planeSets(faceOf)
        for v in points.indices where !sets[v].isEmpty {
            for _ in 0..<12 { for p in sets[v] { points[v] += planes[p].normal * (planes[p].offset - simd_dot(planes[p].normal, points[v])) } }
        }
        var planeOf = sets
        var alive = [Bool](repeating: true, count: triangles.count), count = triangles.count
        var around = [Set<Int>](repeating: [], count: points.count)
        var quadrics = [Quadric](repeating: Quadric(), count: points.count)
        var stamps = [Int](repeating: 0, count: points.count)
        for (t, tri) in triangles.enumerated() {
            for k in 0..<3 { around[tri[k]].insert(t) }
            let n = normal(tri), length = simd_length(n)
            guard Self.height(points[tri.x], points[tri.y], points[tri.z]) > 1e-3 else { continue }
            let q = Quadric(normal: n / length, offset: simd_dot(n / length, points[tri.x]))
            for k in 0..<3 { quadrics[tri[k]] = quadrics[tri[k]] + q }
        }
        // Every triangle is counted at its three corners.
        let limit = 3 * options.tolerance * options.tolerance, thin = options.minimumHeight

        // Never larger than the original.
        var low = points[0], high = points[0]
        for p in points { low = simd_min(low, p); high = simd_max(high, p) }

        func neighbours(_ v: Int) -> Set<Int> {
            var result = Set<Int>()
            for t in around[v] { for k in 0..<3 where triangles[t][k] != v { result.insert(triangles[t][k]) } }
            return result
        }
        /// Cheapest allowed position for the merged point.
        func placement(_ u: Int, _ v: Int) -> (point: SIMD3<Double>, error: Double)? {
            let q = quadrics[u] + quadrics[v]
            var choices: [SIMD3<Double>]
            if planeOf[u] == planeOf[v] {
                choices = [points[u], points[v], (points[u] + points[v]) / 2]
                if planeOf[u].isEmpty, let best = q.minimum, simd_distance(best, choices[2]) < 1.5 * simd_distance(points[u], points[v]) { choices.append(simd_clamp(best, low, high)) }
            } else if planeOf[u].isSubset(of: planeOf[v]) {
                choices = [points[v]]
            } else if planeOf[v].isSubset(of: planeOf[u]) {
                choices = [points[u]]
            } else { return nil }
            var best = (choices[0], q.error(choices[0]))
            for c in choices.dropFirst() { let e = q.error(c); if e < best.1 { best = (c, e) } }
            return best
        }
        func thinnest(_ v: Int) -> Double {
            around[v].map { Self.height(points[triangles[$0].x], points[triangles[$0].y], points[triangles[$0].z]) }.min() ?? 0
        }
        func allowed(_ u: Int, _ v: Int, at p: SIMD3<Double>) -> Bool {
            let shared = around[u].intersection(around[v])
            guard shared.count == 2, neighbours(u).intersection(neighbours(v)).count == 2, around[u].count + around[v].count > 7 else { return false }
            let before = min(thinnest(u), thinnest(v))
            for (a, b) in [(u, v), (v, u)] {
                for t in around[a] where !shared.contains(t) {
                    var tri = triangles[t]
                    let old = normal(tri), oldHeight = Self.height(points[tri.x], points[tri.y], points[tri.z])
                    var corner = [points[tri.x], points[tri.y], points[tri.z]]
                    for k in 0..<3 where tri[k] == a { corner[k] = p }
                    let new = simd_cross(corner[1] - corner[0], corner[2] - corner[0])
                    let height = Self.height(corner[0], corner[1], corner[2])
                    guard height > (faceOf[t] >= 0 ? 1e-3 : min(thin, before + 1e-9)) else { return false }
                    if oldHeight > 1e-3, simd_dot(simd_normalize(old), simd_normalize(new)) < 0.3 { return false }
                    // No new folds against the triangles outside the change.
                    for k in 0..<3 where tri[k] == a { tri[k] = b }
                    for k in 0..<3 {
                        let x = tri[k], y = tri[(k + 1) % 3]
                        guard x != b, y != b else { continue }
                        for n in around[x].intersection(around[y]) where n != t {
                            let outside = normal(triangles[n])
                            guard simd_length(outside) > 1e-9 else { continue }
                            let turn = simd_dot(simd_normalize(outside), simd_normalize(new))
                            if turn < -0.5, simd_length(old) < 1e-9 || turn < simd_dot(simd_normalize(outside), simd_normalize(old)) { return false }
                        }
                    }
                }
            }
            return true
        }

        var heap: [Candidate] = []
        func push(_ candidate: Candidate) {
            heap.append(candidate)
            var i = heap.count - 1
            while i > 0, heap[i].cost < heap[(i - 1) / 2].cost { heap.swapAt(i, (i - 1) / 2); i = (i - 1) / 2 }
        }
        func pop() -> Candidate? {
            guard let first = heap.first else { return nil }
            let last = heap.removeLast()
            guard !heap.isEmpty else { return first }
            heap[0] = last
            var i = 0
            while true {
                var small = i
                for c in [2 * i + 1, 2 * i + 2] where c < heap.count && heap[c].cost < heap[small].cost { small = c }
                if small == i { break }
                heap.swapAt(i, small)
                i = small
            }
            return first
        }
        func offer(_ u: Int, _ v: Int) {
            guard let place = placement(u, v) else { return }
            let length = simd_distance(points[u], points[v])
            let sliver = length < thin || min(thinnest(u), thinnest(v)) < thin
            guard place.error <= (sliver ? 4 : 1) * limit else { return }
            push(Candidate(cost: sliver ? place.error - 1 : place.error + 1e-7 * length * length, u: u, v: v, stamp: stamps[u] + stamps[v]))
        }
        for tri in triangles { for k in 0..<3 where tri[k] < tri[(k + 1) % 3] { offer(tri[k], tri[(k + 1) % 3]) } }
        while let c = pop() {
            // Slivers go first and always; ordinary edges only down to the target.
            if count <= options.targetTriangles, c.cost >= 0 { break }
            guard c.stamp == stamps[c.u] + stamps[c.v], !around[c.u].isEmpty, !around[c.v].isEmpty, let place = placement(c.u, c.v),
                  allowed(c.u, c.v, at: place.point) else { continue }
            let u = c.u, v = c.v
            for t in around[u].intersection(around[v]) {
                alive[t] = false
                count -= 1
                for k in 0..<3 { around[triangles[t][k]].remove(t) }
            }
            for t in around[v] {
                for k in 0..<3 where triangles[t][k] == v { triangles[t][k] = u }
                around[u].insert(t)
            }
            around[v] = []
            points[u] = place.point
            quadrics[u] = quadrics[u] + quadrics[v]
            planeOf[u].formUnion(planeOf[v])
            stamps[u] += 1
            stamps[v] += 1
            let ring = neighbours(u)
            for n in ring { offer(min(u, n), max(u, n)) }
        }
        var used = [Int](repeating: -1, count: points.count), kept: [SIMD3<Double>] = [], result: [SIMD3<Int>] = []
        for t in triangles.indices where alive[t] {
            var tri = triangles[t]
            for k in 0..<3 {
                if used[tri[k]] < 0 { used[tri[k]] = kept.count; kept.append(points[tri[k]]) }
                tri[k] = used[tri[k]]
            }
            result.append(tri)
        }
        points = kept
        triangles = result
    }

    static func height(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Double {
        let longest = max(simd_distance(a, b), simd_distance(b, c), simd_distance(c, a))
        return longest > 0 ? simd_length(simd_cross(b - a, c - a)) / longest : 0
    }
}
