//
//  PreservedShell.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// The faces of the original part that a proposal must not change, as CAD
/// faces: planes, cylinders and cones with the lines between them.
///
/// The triangles of the part lie exactly on its faces, so the shapes can be
/// read back from them: a cylinder is a patch whose corners all lie on one.
/// Faces of another shape are left out and stay part of the curved surface.
struct PreservedShell: Sendable {
    typealias V3 = SIMD3<Double>

    struct Surface: Sendable {
        /// Outward normal of a plane, or the axis of a cylinder or cone.
        var axis: V3
        /// A point of the plane or of the axis.
        var center: V3
        /// At `center`; zero for a plane.
        var radius = 0.0
        /// Growth of the radius along the axis; zero for a cylinder.
        var slope = 0.0
        /// The wall of a hole faces its axis.
        var isHole = false

        var isPlane: Bool { radius == 0 && slope == 0 }

        func normal(at p: V3) -> V3 {
            if isPlane { return axis }
            let w = p - center, side = w - axis * simd_dot(w, axis), l = simd_length(side)
            guard l > 1e-12 else { return axis }
            let n = (side / l - axis * slope) / (1 + slope * slope).squareRoot()
            return isHole ? -n : n
        }
        /// Signed distance, positive on the side of `normal` (for a hole: of its axis).
        func distance(_ p: V3) -> Double {
            let w = p - center, x = simd_dot(w, axis)
            if isPlane { return x }
            let d = (simd_length(w - axis * x) - radius - slope * x) / (1 + slope * slope).squareRoot()
            return isHole ? -d : d
        }
        func project(_ p: V3) -> V3 { p - normal(at: p) * distance(p) }
    }

    enum Curve: Sendable {
        case line
        /// Counterclockwise around the axis from `start`, by `angle`.
        case circle(center: V3, axis: V3, radius: Double, start: V3, angle: Double)
        /// Points of an even step with their derivatives.
        case free(points: [V3], tangents: [V3])
    }

    struct Edge: Sendable {
        /// Faces on the left and on the right; the right one is -1 at the border.
        var left: Int
        var right: Int
        var from: Int
        var to: Int
        var curve: Curve = .line
        var length = 0.0
    }

    struct Face: Sendable {
        var surface: Surface
        /// Material on the left.
        var loops: [[(edge: Int, forward: Bool)]]
        /// Joins the two rims of a full cylinder or cone.
        var seam: (from: Int, to: Int)?
        var part = 0
    }

    private(set) var vertices: [V3] = []
    private(set) var edges: [Edge] = []
    private(set) var faces: [Face] = []
    /// Lines around the curved surface, for each connected part; faces on the left.
    private(set) var borders: [[[(edge: Int, forward: Bool)]]] = []
    /// Triangles of the faces, for distances. `triangleFace` holds their face.
    private(set) var points: [V3] = []
    private(set) var triangles: [SIMD3<Int>] = []
    private(set) var triangleFace: [Int] = []

    // MARK: Curves

    /// Point and derivative (per share of the edge) at `t` between 0 and 1.
    func position(_ e: Int, _ t: Double) -> (point: V3, tangent: V3) {
        let a = vertices[edges[e].from], b = vertices[edges[e].to]
        switch edges[e].curve {
        case .line:
            return (a + (b - a) * t, b - a)
        case let .circle(center, axis, radius, start, angle):
            let x = simd_normalize(start - center), y = simd_cross(axis, x), s = angle * t
            let p = t <= 0 ? a : t >= 1 ? b : center + (x * cos(s) + y * sin(s)) * radius
            return (p, (y * cos(s) - x * sin(s)) * radius * angle)
        case let .free(points, tangents):
            let n = Double(points.count - 1), k = min(points.count - 2, max(0, Int(t * n))), u = t * n - Double(k), v = 1 - u
            let p0 = points[k], p1 = p0 + tangents[k] / 3, p3 = points[k + 1], p2 = p3 - tangents[k + 1] / 3
            let p: V3 = p0 * (v * v * v) + p1 * (3 * v * v * u) + p2 * (3 * v * u * u) + p3 * (u * u * u)
            let d: V3 = (p1 - p0) * (3 * v * v) + (p2 - p1) * (6 * v * u) + (p3 - p2) * (3 * u * u)
            return (p, d * n)
        }
    }

    /// Bezier points of the piece between two shares of an edge.
    func bezier(_ e: Int, _ t0: Double, _ t1: Double) -> [V3] {
        let a = position(e, t0), b = position(e, t1)
        var reach = (t1 - t0) / 3
        if case let .circle(_, _, _, _, angle) = edges[e].curve, abs(angle * (t1 - t0)) > 1e-9 { reach = 4 / 3 * tan(angle * (t1 - t0) / 4) / angle }
        return [a.point, a.point + a.tangent * reach, b.point - b.tangent * reach, b.point]
    }

    // MARK: Building

    private struct Key: Hashable { var a: UInt64; var b: UInt64 }

    /// `kept` marks the triangles of the preserved faces.
    init?(points raw: [V3], triangles all: [SIMD3<Int>], kept: [Bool]) {
        guard !raw.isEmpty, kept.contains(true) else { return nil }
        // Equal positions are one point; STL files repeat them.
        var number: [V3: Int] = [:], p: [V3] = [], id = [Int](repeating: 0, count: raw.count)
        number.reserveCapacity(raw.count / 5)
        for (i, q) in raw.enumerated() {
            let q = q + V3.zero   // -0 and 0 are the same place
            if let known = number[q] { id[i] = known } else { number[q] = p.count; id[i] = p.count; p.append(q) }
        }
        var t: [SIMD3<Int>] = [], isKept: [Bool] = []
        for (i, tri) in all.enumerated() {
            let q = SIMD3(id[tri.x], id[tri.y], id[tri.z])
            if q.x != q.y, q.y != q.z, q.z != q.x { t.append(q); isKept.append(kept[i]) }
        }
        let search = SurfaceSearch(points: p, triangles: t)
        guard let search else { return nil }

        // Faces the user kept as a whole.
        var share = [(kept: Int, all: Int)](repeating: (0, 0), count: search.surfaces.count)
        for (i, f) in search.faceOf.enumerated() where f >= 0 { share[f].all += 1; if isKept[i] { share[f].kept += 1 } }
        var chosen = Set(share.indices.filter { share[$0].kept > 0 && Double(share[$0].kept) > 0.99 * Double(share[$0].all) })
        for _ in 0..<8 {
            guard !chosen.isEmpty else { return nil }
            self.vertices = []; edges = []; faces = []; borders = []
            let bad = build(search, chosen: chosen)
            if bad.isEmpty { break }
            chosen.subtract(bad)
        }
        guard !faces.isEmpty else { return nil }
        let order = chosen.sorted(), place = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
        points = p
        for (i, f) in search.faceOf.enumerated() { if let k = place[f] { triangles.append(t[i]); triangleFace.append(k) } }
    }

    /// Lines, corners and outlines of the chosen faces. Returns faces that cannot be written.
    private mutating func build(_ s: SurfaceSearch, chosen: Set<Int>) -> Set<Int> {
        let order = chosen.sorted()
        var place = [Int](repeating: -1, count: s.surfaces.count)
        for (k, f) in order.enumerated() { place[f] = k; faces.append(Face(surface: s.surfaces[f], loops: [])) }

        // Sides between two faces, seen from the left one.
        struct Side { var a: Int; var b: Int; var left: Int; var other: Int }
        var sides: [Side] = [], out = [Int: [Int]](), bad = Set<Int>()
        for (i, tri) in s.triangles.enumerated() where s.faceOf[i] >= 0 && place[s.faceOf[i]] >= 0 {
            for k in 0..<3 {
                let n = s.neighbour[i][k], other = n < 0 ? -1 : s.faceOf[n]
                guard n < 0 || other != s.faceOf[i] else { continue }
                // Unresolved neighbours count by the smooth patch they belong to.
                out[tri[k], default: []].append(sides.count)
                sides.append(Side(a: tri[k], b: tri[(k + 1) % 3], left: s.faceOf[i], other: n < 0 ? -2 : other >= 0 ? other : -10 - s.cluster[n]))
            }
        }
        // Next side of the same face around a point.
        func next(_ i: Int) -> Int? {
            let options = (out[sides[i].b] ?? []).filter { sides[$0].left == sides[i].left }
            return options.count == 1 ? options[0] : nil
        }
        // Points where a line ends.
        var around: [Int: Set<Int>] = [:]
        for side in sides { for v in [side.a, side.b] { around[v, default: []].formUnion([side.left, side.other]) } }
        var isEnd = Set(around.filter { $0.value.count > 2 }.keys)
        for i in sides.indices {
            guard let n = next(i) else { bad.insert(sides[i].left); continue }
            if sides[i].other != sides[n].other { isEnd.insert(sides[i].b) }
            // An angle in an outline without a known neighbour on the other side.
            if sides[i].other < 0 {
                let u = simd_normalize(s.points[sides[i].b] - s.points[sides[i].a]), w = simd_normalize(s.points[sides[n].b] - s.points[sides[n].a])
                if simd_dot(u, w) < 0.9 { isEnd.insert(sides[i].b) }
            }
        }
        guard bad.isEmpty else { return bad }

        // Lines from end to end, or closed.
        var lineOf = [Int](repeating: -1, count: sides.count), lines: [(sides: [Int], isClosed: Bool)] = []
        func follow(_ start: Int, closed: Bool) {
            var path = [start]
            while !isEnd.contains(sides[path.last!].b), let n = next(path.last!), n != start { path.append(n) }
            for i in path { lineOf[i] = lines.count }
            lines.append((path, closed))
        }
        for i in sides.indices where isEnd.contains(sides[i].a) { follow(i, closed: false) }
        for i in sides.indices where lineOf[i] < 0 { follow(i, closed: true) }

        var vertexOf: [Int: Int] = [:]
        func vertex(_ v: Int) -> Int {
            if let known = vertexOf[v] { return known }
            let on = around[v]!.filter { $0 >= 0 }.sorted().map { s.surfaces[$0] }
            vertexOf[v] = vertices.count; vertices.append(Self.settle(s.points[v], on))
            return vertices.count - 1
        }
        /// The same line, seen from the other face.
        var twin: [SIMD2<Int>: Int] = [:]
        for (i, side) in sides.enumerated() where side.other >= 0 && place[side.other] >= 0 { twin[SIMD2(side.a, side.b)] = i }

        // Edges of each line; a closed line becomes two arcs.
        var made = [[(edge: Int, forward: Bool)]](repeating: [], count: lines.count)
        for (l, line) in lines.enumerated() {
            guard made[l].isEmpty else { continue }
            let first = sides[line.sides[0]], left = place[first.left], right = first.other >= 0 ? place[first.other] : -1
            let pair = [first.left, first.other].filter { $0 >= 0 }.map { s.surfaces[$0] }
            let path = [first.a] + line.sides.map { sides[$0].b }, p = path.map { s.points[$0] }
            if line.isClosed {
                guard case let .circle(center, axis, radius, _, angle)? = Self.curve(p + [p[1]], pair, tolerance: s.tolerance), angle > 0 else { bad.formUnion([first.left]); continue }
                // The same two places on every rim of a hole.
                let x = Self.frame(axis).0, a = vertices.count
                vertices += [center + x * radius, center - x * radius]
                for (from, to) in [(a, a + 1), (a + 1, a)] {
                    made[l].append((edges.count, true))
                    edges.append(Edge(left: left, right: right, from: from, to: to, curve: .circle(center: center, axis: axis, radius: radius, start: vertices[from], angle: .pi), length: .pi * radius))
                }
            } else {
                let from = vertex(path.first!), to = vertex(path.last!)
                guard let curve = Self.curve(p, pair, tolerance: s.tolerance, from: vertices[from], to: vertices[to]) else { bad.formUnion([first.left]); continue }
                made[l] = [(edges.count, true)]
                edges.append(Edge(left: left, right: right, from: from, to: to, curve: curve))
                edges[edges.count - 1].length = length(edges.count - 1)
            }
            if right >= 0 {
                guard let other = twin[SIMD2(first.b, first.a)] else { bad.insert(first.left); continue }
                made[lineOf[other]] = made[l].reversed().map { ($0.edge, false) }
            }
        }
        guard bad.isEmpty else { return bad }

        // Outlines.
        var done = Set<Int>()
        for l in lines.indices where !done.contains(l) {
            var loop: [(edge: Int, forward: Bool)] = [], at = l
            repeat { done.insert(at); loop += made[at]; at = lineOf[next(lines[at].sides.last!)!] } while at != l && !done.contains(at)
            faces[place[sides[lines[l].sides[0]].left]].loops.append(loop)
        }
        for (k, f) in order.enumerated() where !prepare(k) { bad.insert(f) }
        guard bad.isEmpty else { return bad }

        // Connected parts and the lines around them.
        var group = Array(faces.indices)
        func root(_ f: Int) -> Int { var r = f; while group[r] != r { r = group[r] }; return r }
        for e in edges where e.right >= 0 { group[root(e.left)] = root(e.right) }
        let parts = Set(faces.indices.map(root)).sorted()
        for f in faces.indices { faces[f].part = parts.firstIndex(of: root(f))! }
        borders = Array(repeating: [], count: parts.count)
        var leaving: [SIMD2<Int>: [Int]] = [:]
        for (i, e) in edges.enumerated() where e.right < 0 { leaving[SIMD2(faces[e.left].part, e.from), default: []].append(i) }
        var used = Set<Int>()
        for (i, e) in edges.enumerated() where e.right < 0 && !used.contains(i) {
            let part = faces[e.left].part
            var loop: [(edge: Int, forward: Bool)] = [], at = i
            while used.insert(at).inserted {
                loop.append((at, true))
                guard let n = leaving[SIMD2(part, edges[at].to)], n.count == 1 else { return [order[e.left]] }
                at = n[0]
            }
            guard at == i else { return [order[e.left]] }
            borders[part].append(loop)
        }
        return []
    }

    /// Brings the outlines of a face into the form a CAD program expects.
    private mutating func prepare(_ f: Int) -> Bool {
        let s = faces[f].surface
        if s.isPlane {
            let areas = faces[f].loops.map { area($0, s.axis) }
            guard areas.filter({ $0 > 0 }).count == 1 else { return false }
            faces[f].loops = areas.indices.sorted { areas[$0] > areas[$1] }.map { faces[f].loops[$0] }
            return true
        }
        // Full turns around the axis.
        let (x, y) = Self.frame(s.axis)
        func turn(_ loop: [(edge: Int, forward: Bool)]) -> Double {
            var sum = 0.0, last: Double?, first = 0.0
            func add(_ p: V3) { let a = atan2(simd_dot(p - s.center, y), simd_dot(p - s.center, x)); if let l = last { sum += remainder(a - l, 2 * .pi) } else { first = a }; last = a }
            for p in line(loop) { add(p) }
            return sum + remainder(first - last!, 2 * .pi)
        }
        let turns = faces[f].loops.map(turn), around = turns.indices.filter { abs(turns[$0]) > 3 }
        if around.isEmpty { return faces[f].loops.count == 1 }
        guard around.count == 2, faces[f].loops.count == 2 else { return false }
        // One corner on each rim at the same angle.
        for a in faces[f].loops[0] {
            let u = start(a), pu = vertices[u]
            for b in faces[f].loops[1] {
                let v = start(b), pv = vertices[v], w = simd_cross(pu - s.center, pv - s.center)
                guard abs(simd_dot(w, s.axis)) < 1e-6 * max(1, s.radius * s.radius), simd_dot(s.normal(at: pu), s.normal(at: pv)) > 0.99 else { continue }
                func turned(_ l: [(edge: Int, forward: Bool)], _ v: Int) -> [(edge: Int, forward: Bool)] { let k = l.firstIndex { start($0) == v }!; return Array(l[k...] + l[..<k]) }
                faces[f].loops = [turned(faces[f].loops[0], u), turned(faces[f].loops[1], v)]
                faces[f].seam = (u, v)
                return true
            }
        }
        return false
    }

    private func start(_ e: (edge: Int, forward: Bool)) -> Int { e.forward ? edges[e.edge].from : edges[e.edge].to }

    /// Points along an outline.
    func line(_ loop: [(edge: Int, forward: Bool)], steps: Int = 24) -> [V3] {
        loop.flatMap { e in (0..<steps).map { k in let t = Double(k) / Double(steps); return position(e.edge, e.forward ? t : 1 - t).point } }
    }
    private func area(_ loop: [(edge: Int, forward: Bool)], _ n: V3) -> Double {
        let p = line(loop); var sum = V3.zero
        for k in p.indices { sum += simd_cross(p[k] - p[0], p[(k + 1) % p.count] - p[0]) }
        return simd_dot(sum, n) / 2
    }
    private func length(_ e: Int) -> Double {
        if case let .circle(_, _, radius, _, angle) = edges[e].curve { return radius * abs(angle) }
        if case .line = edges[e].curve { return simd_distance(vertices[edges[e].from], vertices[edges[e].to]) }
        return (0..<64).reduce(0.0) { $0 + simd_distance(position(e, Double($1) / 64).point, position(e, Double($1 + 1) / 64).point) }
    }

    static func frame(_ n: V3) -> (V3, V3) {
        // The same for both directions of an axis.
        let m = n.x + 1e-3 * n.y + 1e-6 * n.z < 0 ? -n : n
        let a = simd_normalize(simd_cross(m, abs(m.x) < 0.9 ? V3(1, 0, 0) : V3(0, 1, 0)))
        return (a, simd_cross(n, a))
    }

    /// Nearest place on all the surfaces.
    private static func settle(_ p: V3, _ on: [Surface]) -> V3 {
        var q = p
        for _ in 0..<200 {
            var moved = 0.0
            for s in on { let r = s.project(q); moved = max(moved, simd_distance(r, q)); q = r }
            if moved < 1e-11 { break }
        }
        return q
    }

    /// Shape of the line through points that lie on the given surfaces.
    private static func curve(_ p: [V3], _ on: [Surface], tolerance: Double, from: V3? = nil, to: V3? = nil) -> Curve? {
        let a = from ?? p[0], b = to ?? p[p.count - 1], chord = b - a
        if from != nil, simd_length(chord) > 1e-6 {
            let d = simd_normalize(chord)
            if p.allSatisfy({ simd_length(simd_cross($0 - a, d)) < 2 * tolerance }) { return .line }
        }
        guard p.count > 2 else { return nil }
        // A circle through three points far apart, then checked with all.
        let n = from == nil ? p.count - 1 : p.count, u = p[n / 3] - p[0], w = p[2 * n / 3] - p[0]
        var c = simd_cross(u, w)
        if n == 3 { c = simd_cross(p[1] - p[0], p[2] - p[0]) }
        let v1 = n == 3 ? p[1] - p[0] : u, v2 = n == 3 ? p[2] - p[0] : w, cc = simd_length_squared(c)
        if cc > 1e-18 {
            var center: V3 = p[0] + (simd_cross(c, v1) * simd_length_squared(v2) + simd_cross(v2, c) * simd_length_squared(v1)) / (2 * cc)
            var axis = simd_normalize(c)
            // The exact axis if the line runs around a cylinder or cone.
            for s in on where !s.isPlane && abs(simd_dot(s.axis, axis)) > 1 - 1e-5 {
                axis = simd_dot(s.axis, axis) < 0 ? -s.axis : s.axis
                center = s.center + s.axis * (p.reduce(0) { $0 + simd_dot($1 - s.center, s.axis) } / Double(p.count))
                for plane in on where plane.isPlane && abs(simd_dot(plane.axis, axis)) > 1 - 1e-9 { center -= plane.axis * plane.distance(center) }
                break
            }
            var radius = from.map { simd_distance($0, center) } ?? p.reduce(0) { $0 + simd_distance($1, center) } / Double(p.count)
            if from == nil, let s = on.first(where: { !$0.isPlane && simd_length(simd_cross($0.axis, axis)) < 1e-9 }) { radius = s.radius + s.slope * simd_dot(center - s.center, s.axis) }
            if p.allSatisfy({ abs(simd_dot($0 - center, axis)) < 3 * tolerance && abs(simd_distance($0, center) - radius) < 3 * tolerance }) {
                var angle = 0.0
                for k in 1..<n { angle += atan2(simd_dot(simd_cross(p[k - 1] - center, p[k] - center), axis), simd_dot(p[k - 1] - center, p[k] - center)) }
                if from != nil {
                    // Exactly to the end point.
                    let x = a - center, y = b - center, rest = atan2(simd_dot(simd_cross(x, y), axis), simd_dot(x, y))
                    angle = rest + ((angle - rest) / (2 * .pi)).rounded() * 2 * .pi
                }
                return angle < 0 ? .circle(center: center, axis: -axis, radius: radius, start: a, angle: -angle) : .circle(center: center, axis: axis, radius: radius, start: a, angle: angle)
            }
        }
        guard from != nil, on.count == 2 else { return nil }
        // Another line between two surfaces, at even steps.
        var s = [0.0]; for k in 1..<p.count { s.append(s[k - 1] + simd_distance(p[k - 1], p[k])) }
        let whole = s.last!, steps = min(40, max(4, p.count - 1))
        var q: [V3] = [], d: [V3] = []
        for k in 0...steps {
            let t = whole * Double(k) / Double(steps); var i = 1; while i < p.count - 1, s[i] < t { i += 1 }
            let guess = p[i - 1] + (p[i] - p[i - 1]) * ((t - s[i - 1]) / max(1e-12, s[i] - s[i - 1]))
            q.append(k == 0 ? a : k == steps ? b : settle(guess, on))
            let n = simd_cross(on[0].normal(at: q[k]), on[1].normal(at: q[k]))
            guard simd_length(n) > 0.02 else { return nil }
            d.append(simd_normalize(n) * (simd_dot(n, p[i] - p[i - 1]) < 0 ? -1 : 1))
        }
        for k in 0...steps { d[k] *= k == 0 ? simd_distance(q[1], q[0]) : k == steps ? simd_distance(q[k], q[k - 1]) : simd_distance(q[k + 1], q[k - 1]) / 2 }
        return .free(points: q, tangents: d)
    }
}

/// Finds the planes, cylinders and cones a triangulated CAD part is made of.
struct SurfaceSearch {
    typealias V3 = SIMD3<Double>
    typealias Surface = PreservedShell.Surface

    let points: [V3]
    let triangles: [SIMD3<Int>]
    /// Triangle across each side or -1.
    private(set) var neighbour: [SIMD3<Int>]
    private(set) var surfaces: [Surface] = []
    /// Surface of each triangle or -1.
    private(set) var faceOf: [Int]
    /// Patch without sharp edges each triangle belongs to.
    private(set) var cluster: [Int]
    /// Largest distance of a corner from its surface.
    let tolerance: Double
    private let normals: [V3], heights: [Double]

    init?(points: [V3], triangles: [SIMD3<Int>]) {
        self.points = points; self.triangles = triangles
        var low = points[0], high = points[0], far = 0.0
        for p in points { low = simd_min(low, p); high = simd_max(high, p); far = max(far, simd_reduce_max(simd_abs(p))) }
        // STL files store seven digits.
        tolerance = max(2e-5, 2.5e-7 * far + 2e-7 * simd_distance(low, high))
        var n: [V3] = [], h: [Double] = []
        n.reserveCapacity(triangles.count); h.reserveCapacity(triangles.count)
        for t in triangles {
            let a = points[t.x], b = points[t.y], c = points[t.z], m = simd_cross(b - a, c - a), l = simd_length(m)
            let longest = max(simd_distance(a, b), simd_distance(b, c), simd_distance(c, a))
            n.append(l > 0 ? m / l : .zero); h.append(longest > 0 ? l / longest : 0)
        }
        normals = n; heights = h
        neighbour = Array(repeating: SIMD3(-1, -1, -1), count: triangles.count)
        faceOf = Array(repeating: -1, count: triangles.count); cluster = faceOf
        var open: [SIMD2<Int>: Int] = [:]
        open.reserveCapacity(triangles.count)
        for (i, t) in triangles.enumerated() { for k in 0..<3 {
            let a = t[k], b = t[(k + 1) % 3]
            if let other = open.removeValue(forKey: SIMD2(b, a)) { neighbour[i][k] = other / 3; neighbour[other / 3][other % 3] = i } else { open[SIMD2(a, b)] = 3 * i + k }
        } }
        // An open or doubled surface has no clear faces.
        guard open.isEmpty else { return nil }
        findSmoothPatches()
        findRound()
        findPlanes()
        dropChance()
    }

    /// Triangles that are too thin have no reliable normal.
    private func isClear(_ i: Int) -> Bool { heights[i] > 20 * tolerance }

    private mutating func findSmoothPatches() {
        var count = 0
        for start in triangles.indices where cluster[start] < 0 {
            var stack = [start]; cluster[start] = count
            while let i = stack.popLast() { for k in 0..<3 {
                let j = neighbour[i][k]
                if cluster[j] < 0, !isClear(i) || !isClear(j) || simd_dot(normals[i], normals[j]) > 0.9 { cluster[j] = count; stack.append(j) }
            } }
            count += 1
        }
    }

    private mutating func findRound() {
        // Neighbours at a small angle belong to a curved face.
        var bent = [Bool](repeating: false, count: triangles.count), tried = bent
        var misses: [Int: Int] = [:]
        for i in triangles.indices where isClear(i) { for k in 0..<3 {
            let j = neighbour[i][k]
            if cluster[j] == cluster[i], isClear(j), simd_length_squared(normals[i] - normals[j]) > 4e-6 { bent[i] = true }
        } }
        for seed in triangles.indices where bent[seed] && faceOf[seed] < 0 && !tried[seed] {
            tried[seed] = true
            var found: (Surface, [Int])?, near: [Int] = []
            for size in [40, 160, 600] {
                // The surroundings give a first shape; it grows and becomes more exact.
                var patch = [seed], seen: Set<Int> = [seed], next = 0
                while next < patch.count, patch.count < size {
                    for k in 0..<3 { let j = neighbour[patch[next]][k]; if cluster[j] == cluster[seed], faceOf[j] < 0, bent[j], simd_dot(normals[j], normals[seed]) > 0.3, seen.insert(j).inserted { patch.append(j) } }
                    next += 1
                }
                guard patch.count >= 6 else { break }
                if near.isEmpty { near = patch }
                for cone in [false, true] {
                    guard let (shape, region) = settle(seed, patch, cone: cone) else { continue }
                    if region.count > found?.1.count ?? 0 { found = (shape, region) }
                    if !cone { break }
                }
                if found != nil { break }
            }
            // Long facets next to a finely meshed rounding: follow the direction of the axis.
            for k in 0..<3 where found == nil {
                let m = simd_cross(normals[seed], normals[neighbour[seed][k]]), l = simd_length(m)
                guard l > 2e-3, l < 0.5 else { continue }
                var patch = [seed], seen: Set<Int> = [seed], next = 0
                while next < patch.count, patch.count < 160 {
                    for k in 0..<3 { let j = neighbour[patch[next]][k]; if cluster[j] == cluster[seed], faceOf[j] < 0, isClear(j), abs(simd_dot(normals[j], m / l)) < 2e-3, seen.insert(j).inserted { patch.append(j) } }
                    next += 1
                }
                if patch.count >= 6 { found = settle(seed, patch, cone: false) }
            }
            guard let (shape, region) = found else {
                // A large free-form face has none of these shapes: look less densely.
                misses[cluster[seed], default: 0] += 1
                if misses[cluster[seed]]! > 300 { for i in near { tried[i] = true } }
                continue
            }
            misses[cluster[seed]] = 0
            for i in region { faceOf[i] = surfaces.count }
            surfaces.append(shape)
        }
    }

    /// Grows a first shape around the seed until it is exact.
    private func settle(_ seed: Int, _ patch: [Int], cone: Bool) -> (Surface, [Int])? {
        guard var shape = fit(patch, cone: cone) else { return nil }
        for (step, loose) in [30.0, 6, 1, 1].enumerated() {
            let region = grow(seed, shape, loose * tolerance)
            guard region.count >= 6, let better = fit(region, cone: cone, from: shape) else { return nil }
            shape = step == 3 ? tidy(better, region) : better
        }
        let region = grow(seed, shape, tolerance)
        return region.count >= 6 && spread(region, shape) > 0.05 ? (shape, region) : nil
    }

    /// A small piece of a finely meshed free-form face is almost a cylinder or a plane.
    /// It runs into its surroundings without an edge on most sides, a real face does not.
    private mutating func dropChance() {
        for _ in 0..<20 {
            var border = [(open: Double, all: Double)](repeating: (0, 0), count: surfaces.count), members = [[Int]](repeating: [], count: surfaces.count)
            for i in triangles.indices where faceOf[i] >= 0 {
                let f = faceOf[i]; members[f].append(i)
                for k in 0..<3 { let j = neighbour[i][k]; if faceOf[j] != f {
                    let l = simd_distance(points[triangles[i][k]], points[triangles[i][(k + 1) % 3]])
                    border[f].all += l
                    // A real flat face next to a rounding still has a small step in the mesh.
                    let step = simd_dot(normals[i], normals[j]), isFlat = surfaces[f].isPlane
                    if cluster[j] == cluster[i], step > (isFlat ? 0.9998 : 0.9), faceOf[j] < 0 || isFlat && surfaces[faceOf[j]].isPlane { border[f].open += l }
                } }
            }
            let bad = surfaces.indices.filter { border[$0].open > 0.5 * border[$0].all && (surfaces[$0].isPlane || spread(members[$0], surfaces[$0]) < 1) }
            if bad.isEmpty { return }
            let drop = Set(bad)
            var place = [Int](repeating: -1, count: surfaces.count), left: [Surface] = []
            for f in surfaces.indices where !drop.contains(f) { place[f] = left.count; left.append(surfaces[f]) }
            for i in faceOf.indices where faceOf[i] >= 0 { faceOf[i] = place[faceOf[i]] }
            surfaces = left
        }
    }

    /// Angle of a round face that its triangles cover.
    private func spread(_ region: [Int], _ s: Surface) -> Double {
        let (x, y) = PreservedShell.frame(s.axis), first = normals[region[0]]
        let a = atan2(simd_dot(first, y), simd_dot(first, x)); var low = 0.0, high = 0.0
        for i in region where isClear(i) { let d = remainder(atan2(simd_dot(normals[i], y), simd_dot(normals[i], x)) - a, 2 * .pi); low = min(low, d); high = max(high, d) }
        return high - low
    }

    /// Connected triangles whose corners all lie on the surface.
    private func grow(_ seed: Int, _ s: Surface, _ tolerance: Double) -> [Int] {
        func fits(_ i: Int) -> Bool {
            let t = triangles[i]
            guard abs(s.distance(points[t.x])) < tolerance, abs(s.distance(points[t.y])) < tolerance, abs(s.distance(points[t.z])) < tolerance else { return false }
            return !isClear(i) || simd_dot(s.normal(at: (points[t.x] + points[t.y] + points[t.z]) / 3), normals[i]) > 0.93
        }
        guard fits(seed) else { return [] }
        var region = [seed], seen: Set<Int> = [seed], next = 0
        while next < region.count {
            for k in 0..<3 { let j = neighbour[region[next]][k]; if cluster[j] == cluster[seed], faceOf[j] < 0, !seen.contains(j), fits(j) { seen.insert(j); region.append(j) } }
            next += 1
        }
        return region
    }

    private func corners(_ region: [Int]) -> [V3] {
        var seen = Set<Int>(), result: [V3] = []
        // Enough for a fit without looking at every corner of a fine mesh.
        let stride = max(1, region.count / 4000)
        for k in Swift.stride(from: 0, to: region.count, by: stride) { for c in 0..<3 { let v = triangles[region[k]][c]; if seen.insert(v).inserted { result.append(points[v]) } } }
        return result
    }

    private func fit(_ region: [Int], cone: Bool, from guess: Surface? = nil) -> Surface? {
        let p = corners(region)
        guard p.count >= 6 else { return nil }
        var s: Surface
        if let guess { s = guess } else {
            // Normals of a cylinder are square to its axis, those of a cone keep one angle to it.
            var sum = V3.zero, m = simd_double3x3(), weight = 0.0
            for i in region where isClear(i) { sum += normals[i]; weight += 1 }
            guard weight > 3 else { return nil }
            let mean = cone ? sum / weight : .zero
            for i in region where isClear(i) { let n = normals[i] - mean; m += simd_double3x3(n * n.x, n * n.y, n * n.z) }
            var axis = Self.smallest(m)
            var tilt = 0.0
            if cone {
                tilt = simd_dot(sum / weight, axis)
                if tilt > 0 { axis = -axis; tilt = -tilt }   // the radius grows along the axis (outside of a cone)
                guard abs(tilt) > 0.02, abs(tilt) < 0.98 else { return nil }
            }
            let (x, y) = PreservedShell.frame(axis), base = p[0]
            // The sign of the slope depends on whether the wall looks outwards.
            var best: (Double, Surface)?
            for slope in cone ? [-tilt / (1 - tilt * tilt).squareRoot(), tilt / (1 - tilt * tilt).squareRoot()] : [0] {
                var a = simd_double4x4(), b = SIMD4<Double>.zero
                for q in p {
                    let w = q - base, u = simd_dot(w, x), v = simd_dot(w, y), h = simd_dot(w, axis)
                    let row = SIMD4(2 * u, 2 * v, 1, cone ? h : 0), value = u * u + v * v - slope * slope * h * h
                    a += simd_double4x4(row * row.x, row * row.y, row * row.z, row * row.w); b += row * value
                }
                if !cone { a[3][3] = 1 }
                guard abs(a.determinant) > 1e-18 else { continue }
                let r = a.inverse * b
                let square = r.z + r.x * r.x + r.y * r.y
                guard square > 0 else { continue }
                var t = Surface(axis: axis, center: base + x * r.x + y * r.y, radius: square.squareRoot(), slope: slope)
                if cone, r.w * slope < 0 { t.radius = -t.radius }
                // Measure the radius in the middle of the points.
                let middle = p.reduce(0) { $0 + simd_dot($1 - t.center, axis) } / Double(p.count)
                t.center += axis * middle; t.radius += slope * middle
                if t.radius < 0 { t.radius = -t.radius; t.slope = -t.slope }
                guard t.radius > 1e-3, t.radius < 1e5 else { continue }
                let error = p.reduce(0) { $0 + abs(t.distance($1)) }
                if error < best?.0 ?? .infinity { best = (error, t) }
            }
            guard let found = best?.1 else { return nil }
            s = found
        }
        // Gauss-Newton on the distances: two tilts of the axis, two shifts, radius, slope.
        for _ in 0..<12 {
            let (x, y) = PreservedShell.frame(s.axis), count = cone ? 6 : 5
            var a = [[Double]](repeating: [Double](repeating: 0, count: 7), count: 6)
            for q in p {
                let w = q - s.center, h = simd_dot(w, s.axis), side = w - s.axis * h, l = max(1e-9, simd_length(side)), e = side / l, g = 1 / (1 + s.slope * s.slope).squareRoot()
                let d = (l - s.radius - s.slope * h) * g, ex = simd_dot(e, x), ey = simd_dot(e, y)
                let row = [-(h + s.slope * l) * ex * g, -(h + s.slope * l) * ey * g, -ex * g, -ey * g, -g, -h * g]
                for i in 0..<count { for j in 0..<count { a[i][j] += row[i] * row[j] }; a[i][6] -= row[i] * d }
            }
            guard let step = Self.solve(a, count) else { return nil }
            s.axis = simd_normalize(s.axis + x * step[0] + y * step[1])
            s.center += x * step[2] + y * step[3]
            s.radius += step[4]; if cone { s.slope += step[5] }
            guard s.radius > 1e-3, s.radius < 1e5, abs(s.slope) < 60 else { return nil }
            if step.reduce(0, { max($0, abs($1)) }) < 1e-10 { break }
        }
        // Does the wall look away from the axis?
        s.isHole = false
        var facing = 0.0
        for i in region.prefix(200) where isClear(i) { facing += simd_dot(normals[i], s.normal(at: points[triangles[i].x])) }
        s.isHole = facing < 0
        return s
    }

    /// Parts are drawn with round numbers and mostly straight axes.
    private func tidy(_ s: Surface, _ region: [Int]) -> Surface {
        let p = corners(region)
        func worst(_ s: Surface) -> Double { p.reduce(0) { max($0, abs(s.distance($1))) } }
        var best = s
        let limit = max(0.6 * tolerance, 1.2 * worst(s))
        func offer(_ t: Surface) { if worst(t) < limit { best = t } }
        var t = best
        for k in 0..<3 where abs(t.axis[k]) > 1 - 1e-6 { var a = V3.zero; a[k] = t.axis[k] < 0 ? -1 : 1; t.axis = a }
        offer(t)
        func round(_ x: Double, _ step: Double) -> Double { (x / step).rounded() * step }
        // The place along the axis is free: put it at the lower end.
        for step in [1e-3, 1e-2, 0.05, 0.25, 0.5] {
            t = best
            for k in 0..<3 where abs(best.axis[k]) < 1e-12 { t.center[k] = round(best.center[k], step) }
            offer(t); t = best
            t.radius = round(best.radius, step); offer(t)
        }
        // Slopes of 45 degrees and the like.
        if best.slope != 0 {
            t = best
            for degrees in [15.0, 30, 45, 60, 75] { let k = tan(degrees * .pi / 180); if abs(abs(t.slope) - k) < 1e-3 { t.slope = t.slope < 0 ? -k : k } }
            offer(t)
        }
        return best
    }

    private mutating func findPlanes() {
        let order = triangles.indices.filter { faceOf[$0] < 0 && isClear($0) }.sorted { heights[$0] > heights[$1] }
        var visited = [Int](repeating: -1, count: triangles.count), count = 0
        var regions: [(surface: Surface, members: [Int])] = []
        for seed in order where faceOf[seed] < 0 && visited[seed] < 0 {
            var n = normals[seed], c = (points[triangles[seed].x] + points[triangles[seed].y] + points[triangles[seed].z]) / 3
            var region: [Int] = []
            // A small triangle has a rough normal; the region makes it exact.
            for loose in [8.0, 3, 1] {
                region = [seed]; var seen: Set<Int> = [seed], next = 0
                while next < region.count {
                    for k in 0..<3 {
                        let j = neighbour[region[next]][k]
                        guard faceOf[j] < 0, visited[j] < 0, cluster[j] == cluster[seed], !seen.contains(j), !isClear(j) || simd_length_squared(normals[j] - n) < 1e-5,
                              (0..<3).allSatisfy({ abs(simd_dot(points[triangles[j][$0]] - c, n)) < loose * tolerance }) else { continue }
                        seen.insert(j); region.append(j)
                    }
                    next += 1
                }
                var sum = V3.zero, middle = V3.zero, area = 0.0
                for i in region { let t = triangles[i], m = simd_cross(points[t.y] - points[t.x], points[t.z] - points[t.x]), l = simd_length(m); sum += m; area += l; middle += (points[t.x] + points[t.y] + points[t.z]) * (l / 3) }
                n = simd_normalize(sum); c = middle / area
            }
            for k in 0..<3 where abs(n[k]) > 1 - 1e-8 {
                var a = V3.zero; a[k] = n[k] < 0 ? -1 : 1; n = a
                let whole = (c[k] * 1000).rounded() / 1000; if abs(whole - c[k]) < 0.5 * tolerance { c[k] = whole }
            }
            for i in region { visited[i] = count }
            count += 1; regions.append((Surface(axis: n, center: c), region))
        }
        // Next to each other at small angles, single facets are pieces of a face of another shape.
        for (r, region) in regions.enumerated() {
            let isFacet = region.members.count <= 4 && region.members.contains { i in (0..<3).contains { k in let j = neighbour[i][k]; return cluster[j] == cluster[i] && faceOf[j] < 0 && visited[j] != r } }
            if isFacet { continue }
            for i in region.members { faceOf[i] = surfaces.count }
            surfaces.append(region.surface)
        }
        // Slivers between known faces.
        for _ in 0..<6 { for i in triangles.indices where faceOf[i] < 0 && !isClear(i) {
            let t = triangles[i]
            for k in 0..<3 { let f = faceOf[neighbour[i][k]]; if f >= 0, (0..<3).allSatisfy({ abs(surfaces[f].distance(points[t[$0]])) < 1.5 * tolerance }) { faceOf[i] = f; break } }
        } }
    }

    private static func solve(_ matrix: [[Double]], _ n: Int) -> [Double]? {
        var a = matrix
        for i in 0..<n { a[i][i] *= 1 + 1e-12 }
        for i in 0..<n {
            let pivot = (i..<n).max { abs(a[$0][i]) < abs(a[$1][i]) }!
            guard abs(a[pivot][i]) > 1e-14 else { return nil }
            a.swapAt(i, pivot)
            for r in (i + 1)..<max(i + 1, n) { let f = a[r][i] / a[i][i]; if f != 0 { for c in i..<n { a[r][c] -= f * a[i][c] }; a[r][6] -= f * a[i][6] } }
        }
        var x = [Double](repeating: 0, count: 6)
        for i in (0..<n).reversed() { var v = a[i][6]; for c in (i + 1)..<max(i + 1, n) { v -= a[i][c] * x[c] }; x[i] = v / a[i][i] }
        return x
    }

    /// Direction with the smallest value of a symmetric matrix.
    private static func smallest(_ matrix: simd_double3x3) -> V3 {
        // Jacobi rotations.
        var a = matrix, v = matrix_identity_double3x3
        for _ in 0..<30 { for (p, q) in [(0, 1), (0, 2), (1, 2)] where abs(a[p][q]) > 1e-300 {
            let theta = (a[q][q] - a[p][p]) / (2 * a[p][q]), t = (theta < 0 ? -1.0 : 1.0) / (abs(theta) + (theta * theta + 1).squareRoot()), c = 1 / (t * t + 1).squareRoot(), s = t * c
            var r = matrix_identity_double3x3; r[p][p] = c; r[q][q] = c; r[q][p] = s; r[p][q] = -s
            a = r.transpose * a * r; v = v * r
        } }
        let k = (0..<3).min { a[$0][$0] < a[$1][$1] }!
        return simd_normalize(v[k])
    }
}
