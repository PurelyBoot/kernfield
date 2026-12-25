//
//  PlateRepair.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// An exact surface of a part: a plane, or the round corner of a plate.
struct ExactSurface: Sendable {
    typealias V3 = SIMD3<Double>
    /// Of the plane, or the axis of the cylinder.
    var normal: V3
    var offset = 0.0
    /// Zero for a plane.
    var radius = 0.0
    var center = V3.zero
    /// Planes the round corner runs into, each with a point of the common line.
    var seams: [(plane: Int, point: V3)] = []

    /// Preserved faces of the original part; their shape is kept in a `PreservedShell`.
    var isShell = false

    var isRound: Bool { radius > 0 }
    func project(_ p: V3) -> V3 {
        if isShell { return p }
        guard isRound else { return p + normal * (offset - simd_dot(normal, p)) }
        let w = p - center, along = normal * simd_dot(w, normal), side = w - along, l = simd_length(side)
        return l > 1e-9 ? center + along + side * (radius / l) : p
    }
    /// Nearest point that lies in all the given surfaces.
    static func project(_ p: V3, onto labels: [Int], of all: [ExactSurface]) -> V3 {
        guard labels.count > 1 else { return labels.first.map { all[$0].project(p) } ?? p }
        // A round corner touches its neighbours without an angle: use the known line.
        for l in labels where all[l].isRound {
            guard let seam = all[l].seams.first(where: { labels.contains($0.plane) }) else { continue }
            let axis = all[l].normal
            var q = seam.point + axis * simd_dot(p - seam.point, axis)
            for k in labels where !all[k].isRound && k != seam.plane {
                let along = simd_dot(all[k].normal, axis)
                if abs(along) > 0.1 { q += axis * ((all[k].offset - simd_dot(all[k].normal, q)) / along) }
            }
            return q
        }
        var q = p
        for _ in 0..<40 { for l in labels { q = all[l].project(q) } }
        return q
    }
}

/// The voxel grid of a proposal leaves notches where a plate has round corners
/// and at the rims of its holes. The undamaged part of the outline tells the
/// exact shape: straight lines with round corners between them. The surface is
/// laid back onto it, down to the other side of the plate.
struct PlateRepair {
    typealias V3 = SIMD3<Double>
    typealias V2 = SIMD2<Double>
    struct Line { var normal: V2; var offset: Double; var low: Double; var high: Double; var surface: Int }
    struct Arc { var center: V2; var radius: Double; var from: V2; var to: V2; var surface: Int }
    struct Outline { var plane: Int; var a: V3; var b: V3; var depth: Double; var lines: [Line]; var arcs: [Arc] }

    private(set) var points: [V3]
    let triangles: [SIMD3<Int>]
    private(set) var surfaces: [ExactSurface] = []
    /// Exact surface of each triangle or -1.
    private(set) var faceOf: [Int]
    private(set) var outlines: [Outline] = []

    init(points: [V3], triangles: [SIMD3<Int>], planes: [(normal: V3, offset: Double)], faceOf: [Int], bores: [SmoothPatchBody.Bore]) {
        self.points = points; self.triangles = triangles
        // Separate faces in the same plane share a number.
        var number: [Int] = []
        for plane in planes {
            if let same = surfaces.firstIndex(where: { simd_dot($0.normal, plane.normal) > 1 - 1e-7 && abs($0.offset - plane.offset) < 1e-3 }) { number.append(same) } else { number.append(surfaces.count); surfaces.append(ExactSurface(normal: plane.normal, offset: plane.offset)) }
        }
        self.faceOf = faceOf.map { $0 < 0 ? -1 : number[$0] }
        var owner: [SmoothPatchBody.EdgeKey: [Int]] = [:]
        for (i, t) in triangles.enumerated() { for k in 0..<3 { owner[.init(t[k], t[(k + 1) % 3]), default: []].append(i) } }
        findOutlines(owner, bores: bores)
        layOnto(bores: bores)
    }

    /// Without a repair: the preserved faces are known exactly. `shellOf` holds their connected part for each triangle or -1.
    init(points: [V3], triangles: [SIMD3<Int>], planes: [(normal: V3, offset: Double)], faceOf: [Int], shellOf: [Int], parts: Int) {
        self.points = points; self.triangles = triangles
        surfaces = planes.map { ExactSurface(normal: $0.normal, offset: $0.offset) }
        self.faceOf = faceOf.indices.map { shellOf[$0] >= 0 ? planes.count + shellOf[$0] : faceOf[$0] }
        for _ in 0..<parts { var s = ExactSurface(normal: V3(0, 0, 1)); s.isShell = true; surfaces.append(s) }
    }

    static func frame(_ n: V3) -> (V3, V3) {
        let a = simd_normalize(simd_cross(n, abs(n.x) < 0.9 ? V3(1, 0, 0) : V3(0, 1, 0)))
        return (a, simd_cross(n, a))
    }
    private static func tidy(_ x: Double) -> Double { let r = (x * 20).rounded(.toNearestOrAwayFromZero) / 20; return abs(r - x) < 0.02 ? r : x }

    private mutating func findOutlines(_ owner: [SmoothPatchBody.EdgeKey: [Int]], bores: [SmoothPatchBody.Bore]) {
        let flatCount = surfaces.count
        var members = [[Int]](repeating: [], count: flatCount)
        for (i, f) in faceOf.enumerated() where f >= 0 { members[f].append(i) }
        struct Rim { var p: V2; var q: V2; var out: V2; var wall: Bool }
        var rims = [[Rim]](repeating: [], count: flatCount)
        let frames = surfaces.map { Self.frame($0.normal) }
        for f in 0..<flatCount { for i in members[f] {
            let t = triangles[i]
            for k in 0..<3 {
                let other = owner[.init(t[k], t[(k + 1) % 3])]!.first { $0 != i }
                guard let other, faceOf[other] != f else { continue }
                let p = points[t[k]], q = points[t[(k + 1) % 3]], m = (p + q) / 2
                if bores.contains(where: { let w = m - $0.center, x = simd_dot(w, $0.axis); return x > $0.low - 1 && x < $0.high + 1 && simd_length(w - x * $0.axis) < $0.radius + 2.8 }) { continue }
                let (a, b) = frames[f], e = V2(simd_dot(q - p, a), simd_dot(q - p, b)), l = simd_length(e)
                guard l > 1e-6 else { continue }
                let out = V2(e.y, -e.x) / l, o = triangles[other]
                let wall = simd_normalize(simd_cross(points[o.y] - points[o.x], points[o.z] - points[o.x]))
                rims[f].append(Rim(p: V2(simd_dot(p, a), simd_dot(p, b)), q: V2(simd_dot(q, a), simd_dot(q, b)), out: out, wall: simd_dot(wall, a * out.x + b * out.y) > 0.5))
            }
        } }
        var radii: [Double] = []
        var corners: [(outline: Int, i: Int, j: Int, meet: V2)] = []
        for f in 0..<flatCount where members[f].count > 20 {
            let (a, b) = frames[f], n = surfaces[f].normal
            // Straight parts of the outline.
            var lines: [Line] = []
            var length: [SIMD2<Int>: Double] = [:]
            func key(_ r: Rim) -> SIMD2<Int> { SIMD2(Int((atan2(r.out.y, r.out.x) * 180 / .pi / 2).rounded()), Int((simd_dot(r.p + r.q, r.out) / 2 / 0.2).rounded())) }
            for r in rims[f] where r.wall { length[key(r), default: 0] += simd_distance(r.p, r.q) }
            for (k, _) in length.sorted(by: { ($0.value, $0.key.x, $0.key.y) > ($1.value, $1.key.x, $1.key.y) }) where length[k]! > 4 {
                var normal = rims[f].first { $0.wall && key($0) == k }!.out, offset = 0.0
                var inside: [Rim] = []
                offset = Double(k.y) * 0.2
                for tolerance in [0.15, 0.05, 0.04] {
                    inside = rims[f].filter { $0.wall && simd_dot($0.out, normal) > 0.9995 && abs(simd_dot($0.p, normal) - offset) < tolerance && abs(simd_dot($0.q, normal) - offset) < tolerance }
                    guard !inside.isEmpty else { break }
                    let whole = inside.reduce(0.0) { $0 + simd_distance($1.p, $1.q) }
                    normal = simd_normalize(inside.reduce(V2.zero) { $0 + $1.out * simd_distance($1.p, $1.q) })
                    var space: V3 = a * normal.x; space += b * normal.y
                    for axis in 0..<3 where abs(space[axis]) > 0.9999 { var exact = V3.zero; exact[axis] = space[axis] < 0 ? -1 : 1; normal = V2(simd_dot(exact, a), simd_dot(exact, b)) }
                    offset = Self.tidy(inside.reduce(0.0) { $0 + simd_dot($1.p + $1.q, normal) / 2 * simd_distance($1.p, $1.q) } / whole)
                }
                let along = V2(-normal.y, normal.x), at = inside.flatMap { [simd_dot($0.p, along), simd_dot($0.q, along)] }
                guard inside.reduce(0.0, { $0 + simd_distance($1.p, $1.q) }) > 8,
                      !lines.contains(where: { simd_dot($0.normal, normal) > 0.999 && abs($0.offset - offset) < 0.5 }) else { continue }
                lines.append(Line(normal: normal, offset: offset, low: at.min()!, high: at.max()!, surface: -1))
            }
            guard lines.count >= 2 else { continue }
            // Thickness of the plate.
            let rim = rims[f].flatMap { [$0.p] }
            var depth = 3.0, nearest = Double.infinity
            for g in 0..<flatCount where simd_dot(surfaces[g].normal, n) < -1 + 1e-6 {
                let d = surfaces[f].offset + surfaces[g].offset
                guard d > 0.5, d < 25, d < nearest else { continue }
                let near = members[g].contains { i in let p = points[triangles[i].x], q = V2(simd_dot(p, a), simd_dot(p, b)); return rim.contains { simd_distance_squared($0, q) < 64 } }
                if near { nearest = d; depth = d }
            }
            var outline = Outline(plane: f, a: a, b: b, depth: depth, lines: lines, arcs: [])
            // Round corners between two lines.
            for i in lines.indices { for j in lines.indices where i < j {
                let u = lines[i].normal, v = lines[j].normal, d = u.x * v.y - u.y * v.x
                guard abs(d) > 0.2 else { continue }
                let x = V2(lines[i].offset * v.y - lines[j].offset * u.y, u.x * lines[j].offset - v.x * lines[i].offset) / d
                // Both lines end here and the material lies on the inner side.
                func reach(_ l: Line, _ inward: V2) -> Bool {
                    let along = V2(-l.normal.y, l.normal.x), t = simd_dot(x, along), into = simd_dot(inward, along) > 0
                    let gap = into ? l.low - t : t - l.high
                    return gap > -1 && gap < 32
                }
                guard reach(lines[i], -v), reach(lines[j], -u) else { continue }
                let around = rim.filter { simd_distance($0, x) < 45 }
                var best = (score: 0, radius: 0.0)
                for step in 4...120 {
                    let r = Double(step) / 4, c = x - (u + v) * (r / (1 + simd_dot(u, v)))
                    let hits = around.filter { let w = $0 - c; return abs(simd_length(w) - r) < 0.06 && Self.between(w, u, v) && simd_dot(w, u) < 0.997 * r && simd_dot(w, v) < 0.997 * r }.count
                    if hits > best.score { best = (hits, r) }
                }
                if best.score >= 5 {
                    outline.arcs.append(Arc(center: x, radius: best.radius, from: V2(Double(i), 0), to: V2(Double(j), 0), surface: -1)); radii.append(best.radius)
                } else if !rim.contains(where: { simd_distance($0, x) < 0.3 }) { corners.append((outlines.count, i, j, x)) }
            } }
            outlines.append(outline)
        }
        // Too little left of a corner: it is as round as the others.
        for c in corners {
            let l = outlines[c.outline].lines, u = l[c.i].normal, v = l[c.j].normal
            let rim = rims[outlines[c.outline].plane].map(\.p)
            var best = (error: 1.6, radius: 0.0)
            for r in Set(radii).sorted() {
                let m = c.meet - (u + v) * (r / (1 + simd_dot(u, v))), near = rim.filter { simd_distance($0, c.meet) < 1.5 * r && simd_distance($0, m) > r - 3 && Self.between($0 - m, u, v) }
                guard near.count >= 3 else { continue }
                let error = near.reduce(0.0) { $0 + abs(simd_distance($1, m) - r) } / Double(near.count)
                if error < best.error { best = (error, r) }
            }
            if best.radius > 0 { outlines[c.outline].arcs.append(Arc(center: c.meet, radius: best.radius, from: V2(Double(c.i), 0), to: V2(Double(c.j), 0), surface: -1)) }
        }
        // The walls below the outlines.
        for o in outlines.indices {
            let (a, b) = (outlines[o].a, outlines[o].b), n = surfaces[outlines[o].plane].normal
            guard !outlines[o].arcs.isEmpty else { continue }
            func space(_ p: V2) -> V3 { a * p.x + b * p.y }
            for i in outlines[o].lines.indices {
                let l = outlines[o].lines[i], m = space(l.normal)
                if let same = surfaces.firstIndex(where: { !$0.isRound && simd_dot($0.normal, m) > 1 - 1e-6 && abs($0.offset - l.offset) < 0.02 }) { outlines[o].lines[i].surface = same } else {
                    outlines[o].lines[i].surface = surfaces.count; surfaces.append(ExactSurface(normal: m, offset: l.offset))
                }
            }
            for k in outlines[o].arcs.indices {
                let arc = outlines[o].arcs[k], i = Int(arc.from.x), j = Int(arc.to.x), u = outlines[o].lines[i].normal, v = outlines[o].lines[j].normal
                let c = arc.center - (u + v) * (arc.radius / (1 + simd_dot(u, v)))
                let surface = ExactSurface(normal: n, radius: arc.radius, center: space(c),
                                           seams: [(outlines[o].lines[i].surface, space(c + u * arc.radius)), (outlines[o].lines[j].surface, space(c + v * arc.radius))])
                // The other side of the plate has the same corners.
                if let same = surfaces.firstIndex(where: { $0.isRound && abs(simd_dot($0.normal, n)) > 1 - 1e-6 && abs($0.radius - arc.radius) < 0.02 && simd_distance($0.project(surface.seams[0].point), surface.seams[0].point) < 0.02 && simd_distance($0.project(surface.seams[1].point), surface.seams[1].point) < 0.02 }) {
                    outlines[o].arcs[k] = Arc(center: c, radius: arc.radius, from: u, to: v, surface: same)
                } else {
                    outlines[o].arcs[k] = Arc(center: c, radius: arc.radius, from: u, to: v, surface: surfaces.count)
                    surfaces.append(surface)
                }
                // The straight part ends where the round one begins.
                for (line, t) in [(i, c + u * arc.radius), (j, c + v * arc.radius)] {
                    let l = outlines[o].lines[line], x = simd_dot(t, V2(-l.normal.y, l.normal.x))
                    if abs(x - l.low) < abs(x - l.high) { outlines[o].lines[line].low = x } else { outlines[o].lines[line].high = x }
                }
            }
        }
        outlines.removeAll { $0.arcs.isEmpty }
    }

    /// Does the direction lie between two others less than half a turn apart?
    private static func between(_ w: V2, _ u: V2, _ v: V2) -> Bool {
        let d = u.x * v.y - u.y * v.x
        return (w.x * v.y - w.y * v.x) / d > -1e-9 && (u.x * w.y - u.y * w.x) / d > -1e-9
    }

    /// Nearest point of an exact outline beside `p`, which lies in its plane.
    static func onOutline(_ p: V3, _ o: Outline, surfaces: [ExactSurface], within reach: Double) -> (point: V3, surface: Int)? {
        let q = V2(simd_dot(p, o.a), simd_dot(p, o.b))
        var best: (V2, Int, Double)?
        for arc in o.arcs {
            let w = q - arc.center, l = simd_length(w), d = abs(l - arc.radius)
            if l > 1e-9, between(w, arc.from, arc.to), d < reach, d < best?.2 ?? .infinity { best = (arc.center + w * (arc.radius / l), arc.surface, d) }
        }
        for l in o.lines {
            let x = simd_dot(q, V2(-l.normal.y, l.normal.x)), d = abs(simd_dot(q, l.normal) - l.offset)
            if x >= l.low, x <= l.high, d < reach, d < best?.2 ?? .infinity { best = (q + l.normal * (l.offset - simd_dot(q, l.normal)), l.surface, d) }
        }
        guard let best else { return nil }
        let n = surfaces[o.plane].normal
        return (o.a * best.0.x + o.b * best.0.y + n * simd_dot(p, n), best.1)
    }

    private mutating func layOnto(bores: [SmoothPatchBody.Bore]) {
        var normals = [V3](repeating: .zero, count: points.count), flats = [Set<Int>](repeating: [], count: points.count), free = [Bool](repeating: false, count: points.count)
        for (i, t) in triangles.enumerated() {
            let n = simd_cross(points[t.y] - points[t.x], points[t.z] - points[t.x])
            for k in 0..<3 { normals[t[k]] += n; if faceOf[i] >= 0 { flats[t[k]].insert(faceOf[i]) } else { free[t[k]] = true } }
        }
        var on = [Set<Int>](repeating: [], count: points.count)
        for v in points.indices {
            let length = simd_length(normals[v]); guard length > 0 else { continue }
            let facing = normals[v] / length
            for o in outlines {
                let n = surfaces[o.plane].normal, depth = surfaces[o.plane].offset - simd_dot(n, points[v])
                guard depth > -1e-3, depth < o.depth + 0.6, free[v] || flats[v].count > 1 else { continue }
                let top = flats[v].contains(o.plane)
                guard let hit = Self.onOutline(points[v], o, surfaces: surfaces, within: top ? 3 : 2.6) else { continue }
                let s = surfaces[hit.surface], moved = simd_distance(hit.point, points[v])
                let out = s.isRound ? simd_normalize(hit.point - s.center - s.normal * simd_dot(hit.point - s.center, s.normal)) : s.normal
                let turned = simd_dot(out, facing)
                guard top || (s.isRound ? turned > 0.35 : turned > 0.6 && moved < 1.5) else { continue }
                // A face that is already exact is only left along its own plane.
                if flats[v].contains(where: { $0 != o.plane && !surfaces[$0].isRound && abs(surfaces[$0].offset - simd_dot(surfaces[$0].normal, hit.point)) > 1e-3 }) { continue }
                points[v] = hit.point; on[v].insert(hit.surface)
            }
            for bore in bores {
                let w = points[v] - bore.center, x = simd_dot(w, bore.axis), side = w - x * bore.axis, l = simd_length(side)
                guard x > bore.low - 1e-3, x < bore.high + 1e-3, l > 1e-6, l < bore.radius + 2.8, free[v] else { continue }
                if !flats[v].isEmpty || simd_dot(facing, side / l) < 0 { points[v] += side * (bore.radius / l - 1) }
            }
        }
        for (i, t) in triangles.enumerated() where faceOf[i] < 0 {
            let common = on[t.x].union(flats[t.x]).intersection(on[t.y].union(flats[t.y])).intersection(on[t.z].union(flats[t.z]))
            let n = simd_cross(points[t.y] - points[t.x], points[t.z] - points[t.x])
            for s in common.sorted() {
                let m = (points[t.x] + points[t.y] + points[t.z]) / 3, surface = surfaces[s]
                let out = surface.isRound ? m - surface.center - surface.normal * simd_dot(m - surface.center, surface.normal) : surface.normal
                if simd_dot(n, out) >= 0 { faceOf[i] = s; if surface.isRound { break } }
            }
            // Across the line between a round corner and its neighbour.
            guard faceOf[i] < 0, (0..<3).allSatisfy({ !on[t[$0]].isEmpty || !flats[t[$0]].isEmpty }) else { continue }
            let m = (points[t.x] + points[t.y] + points[t.z]) / 3
            for o in outlines {
                let depth = surfaces[o.plane].offset - simd_dot(surfaces[o.plane].normal, m)
                guard depth > 0, depth < o.depth, let hit = Self.onOutline(m, o, surfaces: surfaces, within: 0.8) else { continue }
                let s = surfaces[hit.surface], out = s.isRound ? hit.point - s.center - s.normal * simd_dot(hit.point - s.center, s.normal) : s.normal
                if simd_dot(simd_normalize(out), n) > 0.8 * simd_length(n) { faceOf[i] = hit.surface; break }
            }
        }
    }
}
