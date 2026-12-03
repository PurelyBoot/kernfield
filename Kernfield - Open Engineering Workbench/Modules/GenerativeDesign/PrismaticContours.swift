//
//  PrismaticContours.swift
//  Kernfield - Open Engineering Workbench
//
//  2.5-D geometry of a 3-axis result: the voxel part is cut into slabs of
//  identical section along the tool axis; each section's boundary is traced,
//  simplified to straight lines and given the cutter radius in its inside
//  corners. The slabs become sketch + extrude features in the CAD studio.
//

import Foundation
import simd

/// A section boundary: solid lies to the left of the direction of travel.
struct PrismaticLoop: Sendable {
    var segments: [CADProfileSegment]
    var signedArea: Double { segments.reduce(0) { $0 + $1.areaTerm } }
    var isOuter: Bool { signedArea > 0 }
    var polygon: [SIMD2<Double>] { segments.flatMap { $0.samples(maxAngleStep: .pi / 18) } }
}

/// Material between two levels along the tool axis with one section.
struct PrismaticSlab: Sendable {
    /// World coordinate range along the tool axis [mm].
    var start: Double
    var end: Double
    var loops: [PrismaticLoop]
    /// One point inside each connected solid area (sketch coordinates).
    var seeds: [SIMD2<Double>]
}

struct PrismaticPart: Sendable {
    var plane: CADSketchPlane
    var axis: Int
    var slabs: [PrismaticSlab]
    /// Inside corners where the cutter radius had to be reduced to fit.
    var reducedFillets: Int
}

enum PrismaticContours {
    /// Sketch plane whose normal is the tool axis.
    static func plane(forAxis axis: Int) -> CADSketchPlane {
        switch axis {
        case 0: return .yz
        case 1: return .xz
        default: return .xy
        }
    }

    /// Sign of the sketch normal relative to the world axis (xz normal is −Y).
    static func normalSign(_ plane: CADSketchPlane) -> Double { plane == .xz ? -1 : 1 }

    static func build(solid: [Bool], domain: GenerativeDesignDomain, toolAxis: GridAxisDirection, cutterRadius: Double) -> PrismaticPart {
        let layout = AxisLayout(dims: domain.dims, axis: toolAxis.axis, sign: 1)
        let cd = layout.columnDims
        let h = domain.cellMillimetres
        let hu = h[layout.uAxis], hv = h[layout.vAxis]
        let origin2 = SIMD2(domain.originMillimetres[layout.uAxis], domain.originMillimetres[layout.vAxis])
        // Slices along the axis, merged while they are identical.
        var slices: [[Bool]] = []
        for layer in 0..<layout.layerCount {
            var s = [Bool](repeating: false, count: layout.columnCount)
            for v in 0..<cd.y { for u in 0..<cd.x { s[layout.column(u: u, v: v)] = solid[layout.element(layer: layer, u: u, v: v)] } }
            slices.append(s)
        }
        var slabs: [PrismaticSlab] = []
        var reduced = 0
        var layer = 0
        let axisOrigin = domain.originMillimetres[toolAxis.axis]
        while layer < slices.count {
            var end = layer + 1
            while end < slices.count && slices[end] == slices[layer] { end += 1 }
            let section = slices[layer]
            if section.contains(true) {
                let traced = traceLoops(section, dims: cd)
                var loops: [PrismaticLoop] = []
                for raw in traced {
                    let points = raw.map { origin2 + SIMD2(Double($0.x) * hu, Double($0.y) * hv) }
                    let (loop, reducedHere) = shape(points, cell: min(hu, hv), radius: cutterRadius)
                    reduced += reducedHere
                    if loop.segments.count >= 2 { loops.append(loop) }
                }
                let seeds = seedPoints(section, dims: cd).map { origin2 + SIMD2((Double($0.x) + 0.5) * hu, (Double($0.y) + 0.5) * hv) }
                slabs.append(PrismaticSlab(start: axisOrigin + Double(layer) * h[toolAxis.axis],
                                           end: axisOrigin + Double(end) * h[toolAxis.axis], loops: loops, seeds: seeds))
            }
            layer = end
        }
        return PrismaticPart(plane: plane(forAxis: toolAxis.axis), axis: toolAxis.axis, slabs: slabs, reducedFillets: reduced)
    }

    // MARK: Tracing

    /// Closed boundary loops along cell edges (vertex coordinates in cells), solid on the left.
    static func traceLoops(_ solid: [Bool], dims: SIMD2<Int>) -> [[SIMD2<Int>]] {
        func cell(_ u: Int, _ v: Int) -> Bool { u >= 0 && v >= 0 && u < dims.x && v < dims.y && solid[v * dims.x + u] }
        struct Edge: Hashable { var a: SIMD2<Int>; var b: SIMD2<Int> }
        var outgoing: [SIMD2<Int>: [SIMD2<Int>]] = [:]
        var remaining = Set<Edge>()
        func add(_ a: SIMD2<Int>, _ b: SIMD2<Int>) { outgoing[a, default: []].append(b); remaining.insert(Edge(a: a, b: b)) }
        for v in 0..<dims.y {
            for u in 0..<dims.x where cell(u, v) {
                if !cell(u, v - 1) { add(SIMD2(u, v), SIMD2(u + 1, v)) }
                if !cell(u + 1, v) { add(SIMD2(u + 1, v), SIMD2(u + 1, v + 1)) }
                if !cell(u, v + 1) { add(SIMD2(u + 1, v + 1), SIMD2(u, v + 1)) }
                if !cell(u - 1, v) { add(SIMD2(u, v + 1), SIMD2(u, v)) }
            }
        }
        var loops: [[SIMD2<Int>]] = []
        while let first = remaining.first {
            var loop = [first.a]
            var current = first
            remaining.remove(first)
            while current.b != first.a {
                let heading = current.b &- current.a
                let options = (outgoing[current.b] ?? []).filter { remaining.contains(Edge(a: current.b, b: $0)) }
                guard !options.isEmpty else { break }
                // Prefer a left turn: diagonal cells stay separate (4-connected regions).
                let left = SIMD2(-heading.y, heading.x)
                let next = options.first { $0 &- current.b == left } ?? options.first { $0 &- current.b == heading } ?? options[0]
                loop.append(current.b)
                current = Edge(a: current.b, b: next)
                remaining.remove(current)
            }
            if loop.count >= 4 { loops.append(loop) }
        }
        return loops
    }

    /// The deepest cell of each 4-connected solid area.
    static func seedPoints(_ solid: [Bool], dims: SIMD2<Int>) -> [SIMD2<Int>] {
        let n = dims.x * dims.y
        var distance = [Int](repeating: Int.max, count: n)
        var queue: [Int] = []
        for i in 0..<n where !solid[i] { distance[i] = 0; queue.append(i) }
        for v in 0..<dims.y { for u in 0..<dims.x where (u == 0 || v == 0 || u == dims.x - 1 || v == dims.y - 1) && solid[v * dims.x + u] {
            let i = v * dims.x + u
            if distance[i] > 1 { distance[i] = 1; queue.append(i) }
        } }
        var head = 0
        while head < queue.count {
            let i = queue[head]; head += 1
            let u = i % dims.x, v = i / dims.x
            for (du, dv) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                let uu = u + du, vv = v + dv
                guard uu >= 0, vv >= 0, uu < dims.x, vv < dims.y else { continue }
                let j = vv * dims.x + uu
                if distance[j] > distance[i] + 1 { distance[j] = distance[i] + 1; queue.append(j) }
            }
        }
        var label = [Int](repeating: -1, count: n)
        var seeds: [SIMD2<Int>] = []
        for start in 0..<n where solid[start] && label[start] < 0 {
            var stack = [start]
            label[start] = Int.max
            var best = start
            var size = 0
            let component = seeds.count
            while let i = stack.popLast() {
                size += 1
                if distance[i] > distance[best] { best = i }
                let u = i % dims.x, v = i / dims.x
                for (du, dv) in [(1, 0), (-1, 0), (0, 1), (0, -1)] {
                    let uu = u + du, vv = v + dv
                    guard uu >= 0, vv >= 0, uu < dims.x, vv < dims.y else { continue }
                    let j = vv * dims.x + uu
                    if solid[j] && label[j] < 0 { label[j] = component; stack.append(j) }
                }
            }
            if size >= 2 { seeds.append(SIMD2(best % dims.x, best / dims.x)) }
        }
        return seeds
    }

    // MARK: Shaping

    /// Douglas–Peucker on a closed polygon.
    static func simplify(_ points: [SIMD2<Double>], tolerance: Double) -> [SIMD2<Double>] {
        guard points.count > 3 else { return points }
        func perpendicular(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
            let d = b - a
            let length = simd_length(d)
            guard length > 1e-12 else { return simd_distance(p, a) }
            return abs(d.x * (p.y - a.y) - d.y * (p.x - a.x)) / length
        }
        func reduce(_ a: Int, _ b: Int, _ pts: [SIMD2<Double>], _ keep: inout [Bool]) {
            guard b > a + 1 else { return }
            var worst = 0.0, index = a
            for i in (a + 1)..<b {
                let d = perpendicular(pts[i], pts[a], pts[b])
                if d > worst { worst = d; index = i }
            }
            if worst > tolerance { keep[index] = true; reduce(a, index, pts, &keep); reduce(index, b, pts, &keep) }
        }
        // Split the loop at the point farthest from the first one.
        let far = points.indices.max { simd_distance(points[$0], points[0]) < simd_distance(points[$1], points[0]) }!
        let closed = points + [points[0]]
        var keep = [Bool](repeating: false, count: closed.count)
        keep[0] = true; keep[far] = true; keep[closed.count - 1] = true
        reduce(0, far, closed, &keep)
        reduce(far, closed.count - 1, closed, &keep)
        var out: [SIMD2<Double>] = []
        for i in 0..<(closed.count - 1) where keep[i] { out.append(closed[i]) }
        return out
    }

    /// Straight edges with sharp outside corners and the cutter radius in inside corners.
    static func shape(_ raw: [SIMD2<Double>], cell: Double, radius: Double) -> (PrismaticLoop, reduced: Int) {
        // 0.75 cell: a 45° staircase deviates 0.71 cell from its straight edge.
        var points = simplify(raw, tolerance: 0.75 * cell)
        // Rebuild corners that the staircase rounded: short edges between two
        // long ones collapse onto the intersection of the long edges' lines.
        let longEdge = max(2.5 * cell, 1.2 * radius)
        points = collapseShortCorners(points, longEdge: longEdge, reach: 2 * radius + 2 * cell)
        let n = points.count
        guard n >= 3 else { return (PrismaticLoop(segments: []), 0) }
        // Fillet each inside (right-turn) corner.
        var tangentIn = [SIMD2<Double>?](repeating: nil, count: n)
        var tangentOut = [SIMD2<Double>?](repeating: nil, count: n)
        var arcs = [CADProfileSegment?](repeating: nil, count: n)
        var reduced = 0
        for i in 0..<n {
            let p = points[i], a = points[(i + n - 1) % n], b = points[(i + 1) % n]
            let dIn = simd_normalize(p - a), dOut = simd_normalize(b - p)
            let cross = dIn.x * dOut.y - dIn.y * dOut.x
            guard cross < -1e-6, radius > 0 else { continue }
            let deflection = acos(max(-1, min(1, simd_dot(dIn, dOut))))
            var r = radius
            var t = r * tan(deflection / 2)
            let limit = 0.5 * min(simd_distance(a, p), simd_distance(p, b))
            if t > limit { t = limit; r = t / tan(deflection / 2); reduced += 1 }
            // Nearly straight turns and tiny remaining radii stay sharp: the B-rep
            // cannot build arcs that degenerate at the written precision.
            guard deflection > 8 * .pi / 180, r >= 0.25 * cell, t > 1e-6 else { continue }
            let t1 = p - dIn * t, t2 = p + dOut * t
            let centre = t1 + SIMD2(dIn.y, -dIn.x) * r
            let start = atan2(t1.y - centre.y, t1.x - centre.x)
            let end = atan2(t2.y - centre.y, t2.x - centre.x)
            var sweep = end - start
            while sweep > 0 { sweep -= 2 * .pi }
            while sweep < -2 * .pi { sweep += 2 * .pi }
            tangentIn[i] = t1; tangentOut[i] = t2
            arcs[i] = .arc(center: centre, radius: r, startAngle: start, sweep: sweep)
        }
        var segments: [CADProfileSegment] = []
        for i in 0..<n {
            let j = (i + 1) % n
            let from = tangentOut[i] ?? points[i]
            let to = tangentIn[j] ?? points[j]
            if let arc = arcs[i] { segments.append(arc) }
            if simd_distance(from, to) > 1e-6 { segments.append(.line(from, to)) }
        }
        return (PrismaticLoop(segments: segments), reduced)
    }

    static func collapseShortCorners(_ points: [SIMD2<Double>], longEdge: Double, reach: Double) -> [SIMD2<Double>] {
        let n = points.count
        guard n >= 4 else { return points }
        func length(_ i: Int) -> Double { simd_distance(points[i], points[(i + 1) % n]) }
        let long = (0..<n).filter { length($0) >= longEdge }
        guard long.count >= 2 else { return points }
        var out: [SIMD2<Double>] = []
        for (k, edge) in long.enumerated() {
            let next = long[(k + 1) % long.count]
            let a0 = points[edge], a1 = points[(edge + 1) % n]
            let b0 = points[next], b1 = points[(next + 1) % n]
            out.append(a0)
            // Points between the end of this long edge and the start of the next.
            var between: [SIMD2<Double>] = []
            var i = (edge + 1) % n
            while i != next { between.append(points[i]); i = (i + 1) % n }
            between.append(b0)
            let da = a1 - a0, db = b1 - b0
            let denominator = da.x * db.y - da.y * db.x
            let angle = acos(max(-1, min(1, simd_dot(simd_normalize(da), simd_normalize(db)))))
            if abs(denominator) > 1e-9, angle > 20 * .pi / 180 {
                let t = ((b0.x - a0.x) * db.y - (b0.y - a0.y) * db.x) / denominator
                let corner = a0 + da * t
                if between.allSatisfy({ simd_distance($0, corner) <= reach }) {
                    out.append(corner)
                    continue
                }
            }
            out += between.dropLast()
            out.append(b0)
            out.removeLast()
        }
        // Drop duplicates and collinear points.
        var cleaned: [SIMD2<Double>] = []
        for p in out where cleaned.last.map({ simd_distance($0, p) > 1e-6 }) ?? true { cleaned.append(p) }
        if let first = cleaned.first, let last = cleaned.last, simd_distance(first, last) < 1e-6 { cleaned.removeLast() }
        var result: [SIMD2<Double>] = []
        let m = cleaned.count
        for i in 0..<m {
            let a = cleaned[(i + m - 1) % m], p = cleaned[i], b = cleaned[(i + 1) % m]
            let cross = (p - a).x * (b - p).y - (p - a).y * (b - p).x
            if abs(cross) > 1e-9 * max(1, simd_length_squared(p - a)) { result.append(p) }
        }
        return result.count >= 3 ? result : points
    }

    // MARK: CAD features

    /// Sketch lines/arcs and one extrude per slab, all joined into one body.
    static func cadFeatures(_ part: PrismaticPart, name: String) -> [CADFeature] {
        var features: [CADFeature] = []
        let sign = normalSign(part.plane)
        for (index, slab) in part.slabs.enumerated() {
            // Sketch on the slab start, extruded along the sketch normal.
            let offset = sign > 0 ? slab.start : -slab.end
            for loop in slab.loops {
                for segment in loop.segments {
                    var feature: CADFeature
                    switch segment {
                    case .line(let a, let b), .smooth(let a, let b, _):
                        feature = CADFeature(name: L("\(name) · level \(index + 1) line"), kind: .sketchLine,
                                             parameters: ["x1": a.x, "y1": a.y, "x2": b.x, "y2": b.y], sketchPlane: part.plane)
                    case .arc(let c, let r, let start, let sweep):
                        let a0 = sweep >= 0 ? start : start + sweep
                        feature = CADSketchArc.feature(center: c, radius: r, start: a0 * 180 / .pi, end: (a0 + abs(sweep)) * 180 / .pi)
                        feature.name = L("\(name) · level \(index + 1) fillet R\(String(format: "%.1f", r))")
                        feature.sketchPlane = part.plane
                    }
                    feature.sketchOffset = abs(offset) < 1e-9 ? nil : offset
                    features.append(feature)
                }
            }
            var extrude = CADFeature(name: L("\(name) · level \(index + 1) extrude \(String(format: "%.1f", slab.end - slab.start)) mm"),
                                     kind: .sketchExtrude,
                                     parameters: ["length": slab.end - slab.start,
                                                  "operation": Double((index == 0 ? CADExtrudeOperation.newBody : .join).rawValue),
                                                  "direction": Double(CADExtrudeDirection.oneSide.rawValue)],
                                     sketchPlane: part.plane)
            extrude.sketchOffset = abs(offset) < 1e-9 ? nil : offset
            extrude.profileSeeds = slab.seeds.map { CADPoint2D($0.x, $0.y) }
            features.append(extrude)
        }
        return features
    }

    // MARK: Preview mesh

    /// Prism walls and triangulated caps of every slab (display only).
    static func previewMesh(_ part: PrismaticPart) -> (vertices: [SIMD3<Float>], indices: [UInt32]) {
        var vertices: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        let axis = part.axis
        let uAxis = axis == 0 ? 1 : 0, vAxis = axis == 2 ? 1 : 2
        func world(_ p: SIMD2<Double>, _ w: Double) -> SIMD3<Float> {
            var q = SIMD3<Double>(0, 0, 0)
            q[uAxis] = p.x; q[vAxis] = p.y; q[axis] = w
            return SIMD3<Float>(q)
        }
        // The (u, v, axis) frame is right-handed for z and x, left-handed for y.
        let handed = axis == 1 ? -1.0 : 1.0
        func triangle(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, flip: Bool) {
            let base = UInt32(vertices.count)
            vertices += flip ? [a, c, b] : [a, b, c]
            indices += [base, base + 1, base + 2]
        }
        for slab in part.slabs {
            for loop in slab.loops {
                let ring = loop.polygon
                for i in 0..<ring.count {
                    let p = ring[i], q = ring[(i + 1) % ring.count]
                    // Solid on the left: the outward wall normal points to the right.
                    let flip = handed < 0
                    triangle(world(p, slab.start), world(q, slab.start), world(q, slab.end), flip: flip)
                    triangle(world(p, slab.start), world(q, slab.end), world(p, slab.end), flip: flip)
                }
            }
            for face in capPolygons(slab.loops) {
                for t in PolygonTriangulation.triangulate(outer: face.outer, holes: face.holes, points: face.points) {
                    let a = face.points[t.x], b = face.points[t.y], c = face.points[t.z]
                    triangle(world(a, slab.end), world(b, slab.end), world(c, slab.end), flip: handed < 0)
                    triangle(world(a, slab.start), world(b, slab.start), world(c, slab.start), flip: handed > 0)
                }
            }
        }
        return (vertices, indices)
    }

    struct CapFace { var points: [SIMD2<Double>]; var outer: [Int]; var holes: [[Int]] }

    /// Groups outer loops with the holes they contain.
    static func capPolygons(_ loops: [PrismaticLoop]) -> [CapFace] {
        let rings = loops.map { $0.polygon }
        let outers = loops.indices.filter { loops[$0].isOuter }
        let holes = loops.indices.filter { !loops[$0].isOuter }
        var assigned = [Int: [Int]]()
        for h in holes {
            guard let p = rings[h].first else { continue }
            let owner = outers.filter { CADSketchProfiles.polygonContains(rings[$0], p) }
                .min { abs(loops[$0].signedArea) < abs(loops[$1].signedArea) }
            if let owner { assigned[owner, default: []].append(h) }
        }
        return outers.map { o in
            var points = rings[o]
            let outer = Array(0..<points.count)
            var holeIndices: [[Int]] = []
            for h in assigned[o] ?? [] {
                let start = points.count
                points += rings[h]
                holeIndices.append(Array(start..<points.count))
            }
            return CapFace(points: points, outer: outer, holes: holeIndices)
        }
    }
}

/// Ear clipping of a counter-clockwise polygon with clockwise holes (holes bridged to the outline).
enum PolygonTriangulation {
    static func triangulate(points: [SIMD2<Double>]) -> [SIMD3<Int>] {
        triangulate(outer: Array(points.indices), holes: [], points: points)
    }

    static func triangulate(outer: [Int], holes: [[Int]], points: [SIMD2<Double>]) -> [SIMD3<Int>] {
        var ring = outer
        // Bridge holes, rightmost first.
        let ordered = holes.filter { !$0.isEmpty }.sorted { a, b in
            a.map { points[$0].x }.max()! > b.map { points[$0].x }.max()!
        }
        for hole in ordered {
            let mIndex = hole.indices.max { points[hole[$0]].x < points[hole[$1]].x }!
            let m = points[hole[mIndex]]
            // Closest ring vertex visible from M (no ring edge crosses the bridge).
            var best: Int?
            var bestDistance = Double.infinity
            for (k, vi) in ring.enumerated() {
                let p = points[vi]
                guard p.x >= m.x - 1e-9 else { continue }
                let d = simd_distance_squared(p, m)
                guard d < bestDistance else { continue }
                var blocked = false
                for e in ring.indices {
                    let a = ring[e], b = ring[(e + 1) % ring.count]
                    if a == vi || b == vi { continue }
                    if segmentsCross(m, p, points[a], points[b]) { blocked = true; break }
                }
                if !blocked { best = k; bestDistance = d }
            }
            guard let k = best else { continue }
            let rotated = Array(hole[mIndex...] + hole[..<mIndex])
            var bridged = Array(ring[0...k])
            bridged += rotated
            bridged.append(rotated[0])
            bridged.append(ring[k])
            bridged += ring[(k + 1)...]
            ring = bridged
        }
        return earClip(ring, points: points)
    }

    private static func cross(_ o: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double {
        (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
    }

    private static func segmentsCross(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, _ d: SIMD2<Double>) -> Bool {
        let d1 = cross(c, d, a), d2 = cross(c, d, b), d3 = cross(a, b, c), d4 = cross(a, b, d)
        return ((d1 > 1e-12 && d2 < -1e-12) || (d1 < -1e-12 && d2 > 1e-12)) && ((d3 > 1e-12 && d4 < -1e-12) || (d3 < -1e-12 && d4 > 1e-12))
    }

    private static func earClip(_ input: [Int], points: [SIMD2<Double>]) -> [SIMD3<Int>] {
        var ring = input
        var result: [SIMD3<Int>] = []
        var guardCount = 0
        while ring.count > 3 && guardCount < 10 * input.count + 100 {
            guardCount += 1
            var clipped = false
            for i in ring.indices {
                let ia = ring[(i + ring.count - 1) % ring.count], ib = ring[i], ic = ring[(i + 1) % ring.count]
                let a = points[ia], b = points[ib], c = points[ic]
                guard cross(a, b, c) > 1e-12 else { continue }
                var inside = false
                for j in ring where j != ia && j != ib && j != ic {
                    let p = points[j]
                    if p == a || p == b || p == c { continue }
                    if cross(a, b, p) >= 0 && cross(b, c, p) >= 0 && cross(c, a, p) >= 0 { inside = true; break }
                }
                guard !inside else { continue }
                result.append(SIMD3(ia, ib, ic))
                ring.remove(at: i)
                clipped = true
                break
            }
            if !clipped {
                // Degenerate remainder (collinear points): drop the flattest vertex.
                if let i = ring.indices.min(by: { abs(cross(points[ring[($0 + ring.count - 1) % ring.count]], points[ring[$0]], points[ring[($0 + 1) % ring.count]])) < abs(cross(points[ring[($1 + ring.count - 1) % ring.count]], points[ring[$1]], points[ring[($1 + 1) % ring.count]])) }) {
                    ring.remove(at: i)
                } else { break }
            }
        }
        if ring.count == 3, cross(points[ring[0]], points[ring[1]], points[ring[2]]) > 1e-12 { result.append(SIMD3(ring[0], ring[1], ring[2])) }
        return result
    }
}
