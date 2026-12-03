import Foundation
import simd

/// A point in sketch coordinates (document units).
struct CADPoint2D: Codable, Equatable, Hashable, Sendable {
    var x: Double
    var y: Double
    init(_ x: Double, _ y: Double) { self.x = x; self.y = y }
    var simd: SIMD2<Double> { SIMD2(x, y) }
}

/// One boundary piece of a sketch region, oriented along its loop.
enum CADProfileSegment: Equatable, Sendable {
    case line(SIMD2<Double>, SIMD2<Double>)
    /// A straight piece of a sampled smooth curve (spline, NACA outline);
    /// consecutive pieces of one group become one spline in the B-rep.
    case smooth(SIMD2<Double>, SIMD2<Double>, group: Int)
    /// Counter-clockwise for a positive sweep (radians).
    case arc(center: SIMD2<Double>, radius: Double, startAngle: Double, sweep: Double)

    var start: SIMD2<Double> {
        switch self {
        case .line(let a, _), .smooth(let a, _, _): return a
        case .arc(let c, let r, let a0, _): return c + r * SIMD2(cos(a0), sin(a0))
        }
    }
    var end: SIMD2<Double> {
        switch self {
        case .line(_, let b), .smooth(_, let b, _): return b
        case .arc(let c, let r, let a0, let s): return c + r * SIMD2(cos(a0 + s), sin(a0 + s))
        }
    }
    func point(at t: Double) -> SIMD2<Double> {
        switch self {
        case .line(let a, let b), .smooth(let a, let b, _): return a + (b - a) * t
        case .arc(let c, let r, let a0, let s): return c + r * SIMD2(cos(a0 + s * t), sin(a0 + s * t))
        }
    }
    var reversed: CADProfileSegment {
        switch self {
        case .line(let a, let b): return .line(b, a)
        case .smooth(let a, let b, let group): return .smooth(b, a, group: group)
        case .arc(let c, let r, let a0, let s): return .arc(center: c, radius: r, startAngle: a0 + s, sweep: -s)
        }
    }
    /// Contribution to the signed loop area (shoelace generalised to arcs).
    var areaTerm: Double {
        switch self {
        case .line(let a, let b), .smooth(let a, let b, _): return 0.5 * (a.x * b.y - b.x * a.y)
        case .arc(let c, let r, let a0, let s):
            let a1 = a0 + s
            return 0.5 * (r * r * s + r * (c.x * (sin(a1) - sin(a0)) - c.y * (cos(a1) - cos(a0))))
        }
    }
    /// Polyline samples including the start, excluding the end.
    func samples(maxAngleStep: Double = .pi / 36) -> [SIMD2<Double>] {
        switch self {
        case .line(let a, _), .smooth(let a, _, _): return [a]
        case .arc(_, _, _, let s):
            let count = max(2, Int((abs(s) / maxAngleStep).rounded(.up)))
            return (0..<count).map { point(at: Double($0) / Double(count)) }
        }
    }
}

/// A closed loop of boundary segments.
struct CADProfileLoop: Equatable, Sendable {
    var segments: [CADProfileSegment]
    var signedArea: Double { segments.reduce(0) { $0 + $1.areaTerm } }
    var polygon: [SIMD2<Double>] { segments.flatMap { $0.samples() } }
}

/// A closed sketch region (Fusion "profile"): one outer loop and inner holes.
struct CADSketchRegion: Equatable, Sendable {
    var plane: CADSketchPlane
    var outer: CADProfileLoop
    var holes: [CADProfileLoop]
    /// A point strictly inside the region, used to reference it persistently.
    var labelPoint: SIMD2<Double>

    var area: Double { abs(outer.signedArea) - holes.reduce(0) { $0 + abs($1.signedArea) } }

    func contains(_ point: SIMD2<Double>) -> Bool {
        CADSketchProfiles.polygonContains(outer.polygon, point) && !holes.contains { CADSketchProfiles.polygonContains($0.polygon, point) }
    }
}

/// Finds the closed regions of a planar sketch, including regions formed by
/// crossing or overlapping lines, rectangles and circles. Curves are split at
/// every intersection; the faces of the resulting planar graph are the regions.
enum CADSketchProfiles {
    private enum Curve {
        case segment(SIMD2<Double>, SIMD2<Double>)
        case circle(SIMD2<Double>, Double)
        /// Centre, radius, start and end angle (radians, end > start).
        case arc(SIMD2<Double>, Double, Double, Double)
    }

    private struct Edge {
        var a: Int
        var b: Int
        var segment: CADProfileSegment
    }

    static func sketchFeatures(in document: CADPartDocument, plane: CADSketchPlane, offset: Double = 0) -> [CADFeature] {
        document.features.filter { $0.isEnabled && $0.isOnWorkplane(plane, offset: offset) && $0.kind.isSketch }
    }

    static func regions(in document: CADPartDocument, plane: CADSketchPlane, offset: Double = 0) -> [CADSketchRegion] {
        regions(of: sketchFeatures(in: document, plane: plane, offset: offset), plane: plane)
    }

    /// The region that contains `seed`; with nested regions the innermost (smallest) one.
    static func region(containing seed: CADPoint2D, in document: CADPartDocument, plane: CADSketchPlane, offset: Double = 0) -> CADSketchRegion? {
        regions(in: document, plane: plane, offset: offset).filter { $0.contains(seed.simd) }.min { $0.area < $1.area }
    }

    /// Workplanes that carry sketch geometry, origin planes first.
    static func workplanes(in document: CADPartDocument) -> [(plane: CADSketchPlane, offset: Double)] {
        var result: [(CADSketchPlane, Double)] = []
        for feature in document.features where feature.isEnabled && feature.kind.isSketch {
            let plane = feature.sketchPlane ?? .xy
            if !result.contains(where: { $0.0 == plane && abs($0.1 - feature.workplaneOffset) < 1e-6 }) { result.append((plane, feature.workplaneOffset)) }
        }
        return result.sorted { ($0.0.rawValue, $0.1) < ($1.0.rawValue, $1.1) }.map { (plane: $0.0, offset: $0.1) }
    }

    static func regions(of features: [CADFeature], plane: CADSketchPlane) -> [CADSketchRegion] {
        var curves: [Curve] = []
        /// Smooth-curve group of each segment (nil for plain lines).
        var groups: [Int: Int] = [:]
        var nextGroup = 0
        for feature in features {
            let p = feature.parameters
            switch feature.kind {
            case .sketchLine:
                let a = SIMD2(p["x1"] ?? 0, p["y1"] ?? 0), b = SIMD2(p["x2"] ?? 0, p["y2"] ?? 0)
                if simd_length(b - a) > 1e-9 { curves.append(.segment(a, b)) }
            case .sketchRectangle:
                guard (p["width"] ?? 0) > 1e-9, (p["height"] ?? 0) > 1e-9 else { continue }
                for index in 0..<4 {
                    let edge = CADSketchRectangleGeometry.edge(index, of: feature)
                    curves.append(.segment(edge.0, edge.1))
                }
            case .sketchCircle:
                let r = (p["diameter"] ?? 0) / 2
                if r > 1e-9 { curves.append(.circle(SIMD2(p["x"] ?? 0, p["y"] ?? 0), r)) }
            case .sketchArc:
                let r = CADSketchArc.radius(feature)
                guard r > 1e-9 else { continue }
                let angles = CADSketchArc.angles(feature)
                let a0 = normalizedAngle(angles.start)
                curves.append(.arc(CADSketchArc.center(feature), r, a0, a0 + (angles.end - angles.start)))
            case .sketchSpline, .sketchNACA:
                guard let polyline = CADSketchCurveSampling.polyline(feature) else { continue }
                let group = nextGroup
                nextGroup += 1
                var points = polyline.points
                if polyline.closed, let first = points.first { points.append(first) }
                // A blunt NACA trailing edge is a straight edge, not part of the spline.
                let bluntEdge = feature.kind == .sketchNACA && feature.parameters["closedTE"] == 0
                for k in 0..<(points.count - 1) where simd_length(points[k + 1] - points[k]) > 1e-9 {
                    curves.append(.segment(points[k], points[k + 1]))
                    if !(bluntEdge && k == points.count - 2) { groups[curves.count - 1] = group }
                }
            default: break
            }
        }
        guard !curves.isEmpty else { return [] }
        let scale = max(1, curves.reduce(0.0) { result, curve in
            switch curve {
            case .segment(let a, let b): return max(result, abs(a.x), abs(a.y), abs(b.x), abs(b.y))
            case .circle(let c, let r), .arc(let c, let r, _, _): return max(result, abs(c.x) + r, abs(c.y) + r)
            }
        })
        let tolerance = 1e-7 * scale

        // Split parameters per curve: t ∈ [0, 1] for segments, angle for circles.
        var splits: [[Double]] = curves.map { curve in
            switch curve {
            case .segment: return [0, 1]
            case .arc(_, _, let a0, let a1): return [a0, a1]
            case .circle: return []
            }
        }
        for i in curves.indices {
            for j in curves.indices where j > i {
                for (ti, tj) in intersections(curves[i], curves[j], tolerance: tolerance) {
                    splits[i].append(ti)
                    splits[j].append(tj)
                }
            }
        }

        var vertices: [SIMD2<Double>] = []
        func vertex(_ point: SIMD2<Double>) -> Int {
            if let index = vertices.firstIndex(where: { simd_length($0 - point) <= tolerance * 10 }) { return index }
            vertices.append(point)
            return vertices.count - 1
        }

        var edges: [Edge] = []
        func addEdge(_ segment: CADProfileSegment) {
            let a = vertex(segment.start), b = vertex(segment.end)
            guard a != b else { return }
            let mid = segment.point(at: 0.5)
            let duplicate = edges.contains { edge in
                ((edge.a == a && edge.b == b) || (edge.a == b && edge.b == a)) && simd_length(edge.segment.point(at: 0.5) - mid) <= tolerance * 10
            }
            if !duplicate { edges.append(Edge(a: a, b: b, segment: segment)) }
        }
        for (index, curve) in curves.enumerated() {
            switch curve {
            case .segment(let a, let b):
                let ts = uniqueSorted(splits[index].map { min(1, max(0, $0)) }, tolerance: 1e-9)
                for (t0, t1) in zip(ts, ts.dropFirst()) where (t1 - t0) * simd_length(b - a) > tolerance * 10 {
                    if let group = groups[index] {
                        addEdge(.smooth(a + (b - a) * t0, a + (b - a) * t1, group: group))
                    } else {
                        addEdge(.line(a + (b - a) * t0, a + (b - a) * t1))
                    }
                }
            case .arc(let c, let r, let a0, let a1):
                let ts = uniqueSorted(splits[index].map { angleInArc($0, start: a0) }.filter { $0 >= a0 - 1e-9 && $0 <= a1 + 1e-9 }, tolerance: 1e-9)
                for (t0, t1) in zip(ts, ts.dropFirst()) where (t1 - t0) * r > tolerance * 10 {
                    addEdge(.arc(center: c, radius: r, startAngle: t0, sweep: t1 - t0))
                }
            case .circle(let c, let r):
                var angles = uniqueSorted(splits[index].map(normalizedAngle), tolerance: 1e-9)
                if angles.count < 2 {
                    let base = angles.first ?? 0
                    angles = uniqueSorted([base, normalizedAngle(base + .pi)], tolerance: 1e-9)
                }
                for (k, a0) in angles.enumerated() {
                    var a1 = k + 1 < angles.count ? angles[k + 1] : angles[0] + 2 * .pi
                    if a1 <= a0 { a1 += 2 * .pi }
                    if (a1 - a0) * r > tolerance * 10 { addEdge(.arc(center: c, radius: r, startAngle: a0, sweep: a1 - a0)) }
                }
            }
        }

        // Dangling edges cannot bound a region.
        var alive = Array(repeating: true, count: edges.count)
        var changed = true
        while changed {
            changed = false
            var degree = Array(repeating: 0, count: vertices.count)
            for (index, edge) in edges.enumerated() where alive[index] { degree[edge.a] += 1; degree[edge.b] += 1 }
            for (index, edge) in edges.enumerated() where alive[index] && (degree[edge.a] < 2 || degree[edge.b] < 2) {
                alive[index] = false
                changed = true
            }
        }

        // Half-edges: 2k runs a→b, 2k+1 runs b→a.
        struct HalfEdge { var origin: Int; var target: Int; var segment: CADProfileSegment; var angle: Double }
        var halfEdges: [HalfEdge] = []
        for (index, edge) in edges.enumerated() where alive[index] {
            for (segment, origin, target) in [(edge.segment, edge.a, edge.b), (edge.segment.reversed, edge.b, edge.a)] {
                let probe = segment.point(at: 0.005) - segment.start
                halfEdges.append(HalfEdge(origin: origin, target: target, segment: segment, angle: atan2(probe.y, probe.x)))
            }
        }
        guard !halfEdges.isEmpty else { return [] }
        var outgoing: [Int: [Int]] = [:]
        for (index, half) in halfEdges.enumerated() { outgoing[half.origin, default: []].append(index) }
        for key in outgoing.keys { outgoing[key]!.sort { halfEdges[$0].angle < halfEdges[$1].angle } }
        func twin(_ h: Int) -> Int { h ^ 1 }
        func next(_ h: Int) -> Int {
            let around = outgoing[halfEdges[h].target]!
            let position = around.firstIndex(of: twin(h))!
            return around[(position - 1 + around.count) % around.count]
        }

        // Faces, plus the connected component each face belongs to.
        var component = Array(repeating: -1, count: vertices.count)
        var componentCount = 0
        for start in vertices.indices where component[start] < 0 && outgoing[start] != nil {
            var stack = [start]
            component[start] = componentCount
            while let v = stack.popLast() {
                for h in outgoing[v] ?? [] where component[halfEdges[h].target] < 0 {
                    component[halfEdges[h].target] = componentCount
                    stack.append(halfEdges[h].target)
                }
            }
            componentCount += 1
        }
        var visited = Array(repeating: false, count: halfEdges.count)
        var bounded: [(loop: CADProfileLoop, component: Int)] = []
        var outers: [Int: CADProfileLoop] = [:]
        for start in halfEdges.indices where !visited[start] {
            var loop: [CADProfileSegment] = []
            var h = start
            var guardCount = 0
            while !visited[h] && guardCount <= halfEdges.count {
                visited[h] = true
                loop.append(halfEdges[h].segment)
                h = next(h)
                guardCount += 1
            }
            guard h == start else { continue }
            let profileLoop = CADProfileLoop(segments: loop)
            let area = profileLoop.signedArea
            let owner = component[halfEdges[start].origin]
            if area > tolerance * scale {
                bounded.append((profileLoop, owner))
            } else if area < -tolerance * scale {
                // A component has one unbounded face; keep the largest if
                // numerical noise produced more than one.
                if outers[owner].map({ abs($0.signedArea) < abs(area) }) ?? true { outers[owner] = profileLoop }
            }
        }

        // Components nested inside a face of another component become holes.
        var holes: [[CADProfileLoop]] = Array(repeating: [], count: bounded.count)
        for (owner, outer) in outers {
            guard let probe = outer.segments.first?.start else { continue }
            let containing = bounded.indices.filter { bounded[$0].component != owner && polygonContains(bounded[$0].loop.polygon, probe) }
            if let smallest = containing.min(by: { bounded[$0].loop.signedArea < bounded[$1].loop.signedArea }) {
                holes[smallest].append(CADProfileLoop(segments: outer.segments.reversed().map(\.reversed)))
            }
        }
        return bounded.indices.compactMap { index in
            let outer = bounded[index].loop
            let inner = holes[index]
            guard let label = interiorPoint(outer: outer.polygon, holes: inner.map(\.polygon)) else { return nil }
            return CADSketchRegion(plane: plane, outer: outer, holes: inner, labelPoint: label)
        }
    }

    // MARK: - Geometry helpers

    static func polygonContains(_ polygon: [SIMD2<Double>], _ point: SIMD2<Double>) -> Bool {
        guard polygon.count >= 3 else { return false }
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let a = polygon[i], b = polygon[j]
            if (a.y > point.y) != (b.y > point.y) {
                let x = a.x + (point.y - a.y) * (b.x - a.x) / (b.y - a.y)
                if point.x < x { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// The middle of the widest inside interval on a few horizontal scan lines.
    static func interiorPoint(outer: [SIMD2<Double>], holes: [[SIMD2<Double>]]) -> SIMD2<Double>? {
        guard let minY = outer.map(\.y).min(), let maxY = outer.map(\.y).max(), maxY > minY else { return nil }
        let rings = [outer] + holes
        var best: (point: SIMD2<Double>, width: Double)?
        for fraction in [0.5, 0.35, 0.65, 0.2, 0.8, 0.1, 0.9, 0.42, 0.58] {
            let y = minY + (maxY - minY) * fraction
            var xs: [Double] = []
            for ring in rings {
                var j = ring.count - 1
                for i in ring.indices {
                    let a = ring[i], b = ring[j]
                    if (a.y > y) != (b.y > y) { xs.append(a.x + (y - a.y) * (b.x - a.x) / (b.y - a.y)) }
                    j = i
                }
            }
            xs.sort()
            var k = 0
            while k + 1 < xs.count {
                let width = xs[k + 1] - xs[k]
                if width > (best?.width ?? 0) { best = (SIMD2((xs[k] + xs[k + 1]) / 2, y), width) }
                k += 2
            }
        }
        return best?.point
    }

    private static func normalizedAngle(_ angle: Double) -> Double {
        var a = angle.truncatingRemainder(dividingBy: 2 * .pi)
        if a < 0 { a += 2 * .pi }
        return a
    }

    private static func uniqueSorted(_ values: [Double], tolerance: Double) -> [Double] {
        var result: [Double] = []
        for value in values.sorted() where result.last.map({ value - $0 > tolerance }) ?? true { result.append(value) }
        return result
    }

    private static func cross(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { a.x * b.y - a.y * b.x }

    /// Curve parameters of all intersection points between two curves.
    /// An angle mapped into [start, start + 2π).
    private static func angleInArc(_ angle: Double, start: Double) -> Double {
        var a = normalizedAngle(angle)
        while a < start - 1e-9 { a += 2 * .pi }
        return a
    }

    private static func intersections(_ first: Curve, _ second: Curve, tolerance: Double) -> [(Double, Double)] {
        // Arcs intersect like their full circles, restricted to their angle range.
        func onArc(_ curve: Curve, _ angle: Double) -> Bool {
            guard case .arc(_, let r, let a0, let a1) = curve else { return true }
            let margin = tolerance * 10 / r
            let a = angleInArc(angle, start: a0 - margin)
            return a >= a0 - margin && a <= a1 + margin
        }
        func circle(_ curve: Curve) -> Curve {
            if case .arc(let c, let r, _, _) = curve { return .circle(c, r) }
            return curve
        }
        if case .arc = first {
            return intersections(circle(first), second, tolerance: tolerance).filter { onArc(first, $0.0) && onArc(second, $0.1) }
        }
        if case .arc = second {
            return intersections(first, circle(second), tolerance: tolerance).filter { onArc(second, $0.1) }
        }
        switch (first, second) {
        case (.segment(let a, let b), .segment(let c, let d)):
            return segmentSegment(a, b, c, d, tolerance: tolerance)
        case (.segment(let a, let b), .circle(let c, let r)):
            return segmentCircle(a, b, c, r, tolerance: tolerance)
        case (.circle(let c, let r), .segment(let a, let b)):
            return segmentCircle(a, b, c, r, tolerance: tolerance).map { ($0.1, $0.0) }
        case (.circle(let c1, let r1), .circle(let c2, let r2)):
            return circleCircle(c1, r1, c2, r2, tolerance: tolerance)
        default:
            return []
        }
    }

    private static func segmentSegment(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>, _ d: SIMD2<Double>, tolerance: Double) -> [(Double, Double)] {
        let r = b - a, s = d - c
        let denominator = cross(r, s)
        let lr = simd_length(r), ls = simd_length(s)
        if abs(denominator) <= 1e-12 * lr * ls {
            // Parallel: only collinear overlaps split each other at their endpoints.
            guard abs(cross(c - a, r)) / lr <= tolerance * 10 else { return [] }
            var result: [(Double, Double)] = []
            func param(_ p: SIMD2<Double>, _ origin: SIMD2<Double>, _ direction: SIMD2<Double>) -> Double { simd_dot(p - origin, direction) / simd_dot(direction, direction) }
            for (p, onSecond) in [(c, 0.0), (d, 1.0)] {
                let t = param(p, a, r)
                if t > -1e-9 && t < 1 + 1e-9 { result.append((t, onSecond)) }
            }
            for (p, onFirst) in [(a, 0.0), (b, 1.0)] {
                let u = param(p, c, s)
                if u > -1e-9 && u < 1 + 1e-9 { result.append((onFirst, u)) }
            }
            return result
        }
        let t = cross(c - a, s) / denominator
        let u = cross(c - a, r) / denominator
        let et = tolerance * 10 / lr, eu = tolerance * 10 / ls
        guard t >= -et, t <= 1 + et, u >= -eu, u <= 1 + eu else { return [] }
        return [(min(1, max(0, t)), min(1, max(0, u)))]
    }

    private static func segmentCircle(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ center: SIMD2<Double>, _ radius: Double, tolerance: Double) -> [(Double, Double)] {
        let d = b - a, f = a - center
        let qa = simd_dot(d, d), qb = 2 * simd_dot(f, d), qc = simd_dot(f, f) - radius * radius
        var discriminant = qb * qb - 4 * qa * qc
        let tangentBand = 4 * qa * 2 * radius * tolerance * 10
        if discriminant < 0 && discriminant > -tangentBand { discriminant = 0 }
        guard discriminant >= 0 else { return [] }
        let root = sqrt(discriminant)
        let ts = discriminant == 0 ? [-qb / (2 * qa)] : [(-qb - root) / (2 * qa), (-qb + root) / (2 * qa)]
        let e = tolerance * 10 / sqrt(qa)
        return ts.filter { $0 >= -e && $0 <= 1 + e }.map { t in
            let clamped = min(1, max(0, t))
            let p = a + d * clamped - center
            return (clamped, normalizedAngle(atan2(p.y, p.x)))
        }
    }

    private static func circleCircle(_ c1: SIMD2<Double>, _ r1: Double, _ c2: SIMD2<Double>, _ r2: Double, tolerance: Double) -> [(Double, Double)] {
        let delta = c2 - c1
        let distance = simd_length(delta)
        guard distance > tolerance * 10 else { return [] }
        let band = tolerance * 10
        guard distance <= r1 + r2 + band, distance >= abs(r1 - r2) - band else { return [] }
        let a = (r1 * r1 - r2 * r2 + distance * distance) / (2 * distance)
        let h = sqrt(max(0, r1 * r1 - a * a))
        let base = c1 + delta * (a / distance)
        let normal = SIMD2(-delta.y, delta.x) / distance
        let points = h <= band ? [base] : [base + normal * h, base - normal * h]
        return points.map { p in
            let p1 = p - c1, p2 = p - c2
            return (normalizedAngle(atan2(p1.y, p1.x)), normalizedAngle(atan2(p2.y, p2.x)))
        }
    }
}
