import Foundation
import simd

/// Arc sketch entities. Parameters: centre `x`, `y`, radius `r`, start and end
/// angle `a0`, `a1` in degrees; the arc runs counter-clockwise from a0 to a1.
enum CADSketchArc {
    static func feature(center: SIMD2<Double>, radius: Double, start: Double, end: Double) -> CADFeature {
        var a1 = end
        while a1 <= start { a1 += 360 }
        while a1 - start > 360 { a1 -= 360 }
        return CADFeature(name: L("Sketch arc"), kind: .sketchArc, parameters: ["x": center.x, "y": center.y, "r": radius, "a0": start, "a1": a1])
    }

    static func center(_ f: CADFeature) -> SIMD2<Double> { SIMD2(f.parameters["x"] ?? 0, f.parameters["y"] ?? 0) }
    static func radius(_ f: CADFeature) -> Double { f.parameters["r"] ?? 0 }
    static func angles(_ f: CADFeature) -> (start: Double, end: Double) {
        let a0 = (f.parameters["a0"] ?? 0) * .pi / 180
        var a1 = (f.parameters["a1"] ?? 90) * .pi / 180
        while a1 <= a0 { a1 += 2 * .pi }
        return (a0, a1)
    }
    static func point(_ f: CADFeature, angle: Double) -> SIMD2<Double> { center(f) + radius(f) * SIMD2(cos(angle), sin(angle)) }
    static func start(_ f: CADFeature) -> SIMD2<Double> { point(f, angle: angles(f).start) }
    static func end(_ f: CADFeature) -> SIMD2<Double> { point(f, angle: angles(f).end) }

    /// Arc through three points (start, a point on the arc, end).
    static func through(_ a: SIMD2<Double>, _ m: SIMD2<Double>, _ b: SIMD2<Double>) -> CADFeature? {
        let d = 2 * (a.x * (m.y - b.y) + m.x * (b.y - a.y) + b.x * (a.y - m.y))
        guard abs(d) > 1e-9 else { return nil }
        let a2 = simd_length_squared(a), m2 = simd_length_squared(m), b2 = simd_length_squared(b)
        let c = SIMD2((a2 * (m.y - b.y) + m2 * (b.y - a.y) + b2 * (a.y - m.y)) / d,
                      (a2 * (b.x - m.x) + m2 * (a.x - b.x) + b2 * (m.x - a.x)) / d)
        func angle(_ p: SIMD2<Double>) -> Double { atan2(p.y - c.y, p.x - c.x) * 180 / .pi }
        // a → m → b runs counter-clockwise when m lies on the right of the chord a→b.
        let ccw = (b - a).x * (m - a).y - (b - a).y * (m - a).x < 0
        return ccw ? feature(center: c, radius: simd_distance(a, c), start: angle(a), end: angle(b))
                   : feature(center: c, radius: simd_distance(a, c), start: angle(b), end: angle(a))
    }

    /// Arc around `center` from `start`, ending at the ray towards `end`.
    static func centered(_ center: SIMD2<Double>, start: SIMD2<Double>, end: SIMD2<Double>) -> CADFeature? {
        let r = simd_distance(center, start)
        guard r > 1e-9, simd_distance(center, end) > 1e-9 else { return nil }
        return feature(center: center, radius: r, start: atan2(start.y - center.y, start.x - center.x) * 180 / .pi,
                       end: atan2(end.y - center.y, end.x - center.x) * 180 / .pi)
    }

    /// Arc that leaves `start` along `tangent` and ends at `end`.
    static func tangent(start: SIMD2<Double>, tangent: SIMD2<Double>, end: SIMD2<Double>) -> CADFeature? {
        guard simd_length(tangent) > 1e-12 else { return nil }
        let t = simd_normalize(tangent)
        let n = SIMD2(-t.y, t.x)
        let chord = end - start
        let denominator = 2 * simd_dot(chord, n)
        guard abs(denominator) > 1e-9 else { return nil }
        // Centre on the normal through start, equidistant from start and end.
        let s = simd_length_squared(chord) / denominator
        let c = start + n * s
        func angle(_ p: SIMD2<Double>) -> Double { atan2(p.y - c.y, p.x - c.x) * 180 / .pi }
        return s > 0 ? feature(center: c, radius: abs(s), start: angle(start), end: angle(end))
                     : feature(center: c, radius: abs(s), start: angle(end), end: angle(start))
    }
}

/// Splines through points. Parameters: `count`, `p<i>x`, `p<i>y`, `closed`.
enum CADSketchSpline {
    static func feature(points: [SIMD2<Double>], closed: Bool) -> CADFeature {
        var parameters: [String: Double] = ["count": Double(points.count), "closed": closed ? 1 : 0]
        for (i, p) in points.enumerated() { parameters["p\(i)x"] = p.x; parameters["p\(i)y"] = p.y }
        return CADFeature(name: L("Sketch spline"), kind: .sketchSpline, parameters: parameters)
    }

    static func points(_ f: CADFeature) -> [SIMD2<Double>] {
        let count = Int(f.parameters["count"] ?? 0)
        return (0..<max(0, count)).map { SIMD2(f.parameters["p\($0)x"] ?? 0, f.parameters["p\($0)y"] ?? 0) }
    }

    static func isClosed(_ f: CADFeature) -> Bool { f.parameters["closed"] == 1 }

    /// Centripetal Catmull-Rom samples through the control points.
    static func samples(_ points: [SIMD2<Double>], closed: Bool, perSpan: Int = 12) -> [SIMD2<Double>] {
        guard points.count >= 2 else { return points }
        let n = points.count
        func p(_ i: Int) -> SIMD2<Double> {
            if closed { return points[((i % n) + n) % n] }
            if i < 0 { return points[0] * 2 - points[1] }
            if i >= n { return points[n - 1] * 2 - points[n - 2] }
            return points[i]
        }
        var result: [SIMD2<Double>] = []
        let spans = closed ? n : n - 1
        for i in 0..<spans {
            let p0 = p(i - 1), p1 = p(i), p2 = p(i + 1), p3 = p(i + 2)
            func knot(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { max(1e-9, sqrt(simd_distance(a, b))) }
            let t1 = knot(p0, p1), t2 = t1 + knot(p1, p2), t3 = t2 + knot(p2, p3)
            for k in 0..<perSpan {
                let t = t1 + (t2 - t1) * Double(k) / Double(perSpan)
                let a1 = p0 * ((t1 - t) / t1) + p1 * (t / t1)
                let a2 = p1 * ((t2 - t) / (t2 - t1)) + p2 * ((t - t1) / (t2 - t1))
                let a3 = p2 * ((t3 - t) / (t3 - t2)) + p3 * ((t - t2) / (t3 - t2))
                let b1 = a1 * ((t2 - t) / t2) + a2 * (t / t2)
                let b2 = a2 * ((t3 - t) / (t3 - t1)) + a3 * ((t - t1) / (t3 - t1))
                result.append(b1 * ((t2 - t) / (t2 - t1)) + b2 * ((t - t1) / (t2 - t1)))
            }
        }
        result.append(closed ? points[0] : points[n - 1])
        return result
    }
}

/// NACA 4-digit airfoil (MPXX): camber M %, camber position P/10, thickness XX %.
/// Parameters: `code`, `chord`, `points` (per surface, cosine spacing), leading
/// edge `x`, `y`, `angle` (degrees, nose-up positive) and `closedTE` (1 = sharp).
enum CADNACAProfile {
    struct Shape: Equatable {
        var camber: Double
        var camberPosition: Double
        var thickness: Double
    }

    static func shape(code: Int) -> Shape? {
        guard (0...9999).contains(code) else { return nil }
        let m = Double(code / 1000) / 100
        let p = Double((code / 100) % 10) / 10
        let t = Double(code % 100) / 100
        guard t > 0, (m == 0) == (p == 0) || m == 0 else { return nil }
        return Shape(camber: m, camberPosition: p, thickness: t)
    }

    /// Closed outline: upper surface from the trailing edge to the leading edge,
    /// then the lower surface back to the trailing edge (first point not repeated).
    static func outline(code: Int, chord: Double, pointsPerSide: Int, closedTrailingEdge: Bool) -> [SIMD2<Double>] {
        guard let shape = shape(code: code), chord > 0 else { return [] }
        let count = max(8, min(400, pointsPerSide))
        let a4 = closedTrailingEdge ? -0.1036 : -0.1015
        var upper: [SIMD2<Double>] = [], lower: [SIMD2<Double>] = []
        for i in 0...count {
            let beta = Double.pi * Double(i) / Double(count)
            let x = 0.5 * (1 - cos(beta))
            let yt = 5 * shape.thickness * (0.2969 * sqrt(x) - 0.1260 * x - 0.3516 * x * x + 0.2843 * x * x * x + a4 * x * x * x * x)
            var yc = 0.0, slope = 0.0
            if shape.camber > 0, shape.camberPosition > 0 {
                let m = shape.camber, p = shape.camberPosition
                if x < p {
                    yc = m / (p * p) * (2 * p * x - x * x)
                    slope = 2 * m / (p * p) * (p - x)
                } else {
                    yc = m / ((1 - p) * (1 - p)) * ((1 - 2 * p) + 2 * p * x - x * x)
                    slope = 2 * m / ((1 - p) * (1 - p)) * (p - x)
                }
            }
            let theta = atan(slope)
            upper.append(SIMD2(x - yt * sin(theta), yc + yt * cos(theta)) * chord)
            lower.append(SIMD2(x + yt * sin(theta), yc - yt * cos(theta)) * chord)
        }
        // upper[0] and lower[0] are the leading edge, index count the trailing edge.
        var outline = Array(upper.reversed())
        outline += lower.dropFirst()
        if closedTrailingEdge {
            outline.removeLast()
            outline[0] = SIMD2(chord, 0)
        }
        return outline
    }

    /// Outline placed in the sketch (leading edge at x/y, rotated by angle).
    /// Features with a `family` parameter come from `AirfoilGenerator`.
    static func outline(of feature: CADFeature) -> [SIMD2<Double>] {
        let p = feature.parameters
        if p[AirfoilKey.family] != nil { return (try? AirfoilGenerator.outline(AirfoilSpec(parameters: p))) ?? [] }
        let raw = outline(code: Int(p["code"] ?? 2412), chord: p["chord"] ?? 100, pointsPerSide: Int(p["points"] ?? 60), closedTrailingEdge: p["closedTE"] != 0)
        let angle = -(p["angle"] ?? 0) * .pi / 180
        let origin = SIMD2(p["x"] ?? 0, p["y"] ?? 0)
        return raw.map { origin + SIMD2($0.x * cos(angle) - $0.y * sin(angle), $0.x * sin(angle) + $0.y * cos(angle)) }
    }

    /// Index of the leading-edge point in `outline(of:)`.
    static func leadingEdgeIndex(_ feature: CADFeature) -> Int { max(8, min(400, Int(feature.parameters["points"] ?? 60))) }
}

/// Polyline of any curved sketch entity, for drawing, snapping and profiles.
enum CADSketchCurveSampling {
    static func polyline(_ feature: CADFeature) -> (points: [SIMD2<Double>], closed: Bool)? {
        switch feature.kind {
        case .sketchArc:
            let (a0, a1) = CADSketchArc.angles(feature)
            let steps = max(4, Int(((a1 - a0) / (.pi / 48)).rounded(.up)))
            return ((0...steps).map { CADSketchArc.point(feature, angle: a0 + (a1 - a0) * Double($0) / Double(steps)) }, false)
        case .sketchSpline:
            let points = CADSketchSpline.points(feature)
            guard points.count >= 2 else { return nil }
            let closed = CADSketchSpline.isClosed(feature) && points.count >= 3
            var samples = CADSketchSpline.samples(points, closed: closed)
            if closed { samples.removeLast() }
            return (samples, closed)
        case .sketchNACA:
            let outline = CADNACAProfile.outline(of: feature)
            return outline.count >= 3 ? (outline, true) : nil
        default:
            return nil
        }
    }
}
