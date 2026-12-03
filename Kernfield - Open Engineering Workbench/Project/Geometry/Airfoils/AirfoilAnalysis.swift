import Foundation
import simd

/// Geometric figures of a nondimensional profile (chord 1).
struct AirfoilGeometryReport: Equatable, Sendable {
    var maxThickness: Double
    var maxThicknessPosition: Double
    var maxCamber: Double
    var maxCamberPosition: Double
    var leadingEdgeRadius: Double
    var area: Double
    var centroid: SIMD2<Double>
    var trailingEdgeGap: Double
}

enum AirfoilAnalysis {
    /// Thickness and camber are taken normal to the chord at the same x
    /// (y_upper(x) − y_lower(x)), sampled on 2001 cosine stations.
    static func geometry(_ shape: AirfoilShape, sharp: Bool) -> AirfoilGeometryReport {
        let upper = AirfoilSurfaceFunction(shape.upper), lower = AirfoilSurfaceFunction(shape.lower)
        let xs = AirfoilGenerator.stations(2000, spacing: .cosine)
        let thickness = xs.map { upper($0) - lower($0) }
        let camber = xs.map { (upper($0) + lower($0)) / 2 }
        let t = AirfoilMath.peakLocation(thickness)
        let signedCamber = camber.map(abs)
        let c = AirfoilMath.peakLocation(signedCamber)
        func position(_ index: Double) -> Double {
            let i = min(xs.count - 2, max(0, Int(index)))
            return xs[i] + (xs[i + 1] - xs[i]) * (index - Double(i))
        }
        let maxCamberIndex = Int(c.index.rounded())
        let camberSign = camber.indices.contains(maxCamberIndex) && camber[maxCamberIndex] < 0 ? -1.0 : 1.0
        let outline = shape.outline(sharp: sharp)
        let polygon = polygonAreaAndCentroid(outline)
        return AirfoilGeometryReport(maxThickness: t.value, maxThicknessPosition: position(t.index),
                                     maxCamber: c.value * camberSign, maxCamberPosition: position(c.index),
                                     leadingEdgeRadius: leadingEdgeRadius(outline), area: polygon.area, centroid: polygon.centroid,
                                     trailingEdgeGap: shape.trailingEdgeGap)
    }

    /// Osculating circle at the nose: Kåsa least-squares fit to the points
    /// within 0.3 radii of it (about ±17°), at least the two neighbours.
    static func leadingEdgeRadius(_ outline: [SIMD2<Double>]) -> Double {
        guard outline.count >= 3, let noseIndex = outline.indices.min(by: { outline[$0].x < outline[$1].x }) else { return 0 }
        let nose = outline[noseIndex]
        func point(_ offset: Int) -> SIMD2<Double> { outline[(noseIndex + offset + outline.count) % outline.count] }
        var radius = 0.01
        for _ in 0..<12 {
            var k = 1
            while k < outline.count / 4, simd_distance(point(k + 1), nose) <= 0.3 * radius, simd_distance(point(-k - 1), nose) <= 0.3 * radius { k += 1 }
            let near = (-k...k).map(point)
            var m = Array(repeating: [Double](repeating: 0, count: 3), count: 3), b = [Double](repeating: 0, count: 3)
            for p in near {
                let row = [p.x, p.y, 1.0], z = -(p.x * p.x + p.y * p.y)
                for i in 0..<3 {
                    b[i] += row[i] * z
                    for j in 0..<3 { m[i][j] += row[i] * row[j] }
                }
            }
            guard let s = AirfoilMath.solve(m, b) else { return radius }
            let r2 = (s[0] * s[0] + s[1] * s[1]) / 4 - s[2]
            guard r2 > 0 else { return radius }
            let next = sqrt(r2)
            if abs(next - radius) < 1e-7 { return next }
            radius = next
        }
        return radius
    }

    static func polygonAreaAndCentroid(_ points: [SIMD2<Double>]) -> (area: Double, centroid: SIMD2<Double>) {
        guard points.count >= 3 else { return (0, .zero) }
        var area = 0.0, cx = 0.0, cy = 0.0
        for i in points.indices {
            let a = points[i], b = points[(i + 1) % points.count]
            let cross = a.x * b.y - b.x * a.y
            area += cross
            cx += (a.x + b.x) * cross
            cy += (a.y + b.y) * cross
        }
        area /= 2
        guard abs(area) > 1e-300 else { return (0, .zero) }
        return (abs(area), SIMD2(cx, cy) / (6 * area))
    }

    /// Mean line of the profile, y_c(x) = (y_u + y_l)/2.
    static func camberLine(_ shape: AirfoilShape) -> (Double) -> Double {
        let upper = AirfoilSurfaceFunction(shape.upper), lower = AirfoilSurfaceFunction(shape.lower)
        return { (upper($0) + lower($0)) / 2 }
    }
}

/// Everything the profile panel shows for one spec. Geometry and the panel
/// method use their own 120 cosine-spaced points per side, so the numbers do
/// not depend on the point count chosen for the sketch.
struct AirfoilEvaluation {
    var shape: AirfoilShape?
    var error: String?
    var geometry: AirfoilGeometryReport?
    var thin: ThinAirfoilResult?
    var panel: AirfoilPanelResult?

    init(spec: AirfoilSpec, alphaDegrees: Double) {
        do {
            shape = try AirfoilGenerator.shape(spec)
            var analysisSpec = spec
            analysisSpec[AirfoilKey.points] = 120
            analysisSpec[AirfoilKey.spacing] = Double(AirfoilSpacing.cosine.rawValue)
            let analysisShape = try AirfoilGenerator.shape(analysisSpec)
            geometry = AirfoilAnalysis.geometry(analysisShape, sharp: spec.isSharp)
            thin = ThinAirfoilTheory.evaluate(analysisShape)
            panel = try? AirfoilPanelMethod.solve(analysisShape, sharp: spec.isSharp, alpha: alphaDegrees * .pi / 180)
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// Thin-airfoil theory from the mean line (Glauert): Cl = 2π(α − α₀),
/// Cm,c/4 = π/4 (A₂ − A₁).
struct ThinAirfoilResult: Equatable, Sendable {
    var zeroLiftAngle: Double
    var a1: Double
    var a2: Double
    var cmQuarterChord: Double { .pi / 4 * (a2 - a1) }
    func cl(alpha: Double) -> Double { 2 * .pi * (alpha - zeroLiftAngle) }
}

enum ThinAirfoilTheory {
    static func evaluate(camber: (Double) -> Double, samples: Int = 800) -> ThinAirfoilResult {
        var alpha0 = 0.0, a1 = 0.0, a2 = 0.0
        let dTheta = Double.pi / Double(samples)
        for k in 0..<samples {
            let theta = (Double(k) + 0.5) * dTheta
            let x = (1 - cos(theta)) / 2
            let h = 1e-5 * max(sin(theta), 0.01)
            let slope = (camber(min(1, x + h)) - camber(max(0, x - h))) / (min(1, x + h) - max(0, x - h))
            alpha0 -= slope * (cos(theta) - 1) * dTheta / .pi
            a1 += 2 / Double.pi * slope * cos(theta) * dTheta
            a2 += 2 / Double.pi * slope * cos(2 * theta) * dTheta
        }
        return ThinAirfoilResult(zeroLiftAngle: alpha0, a1: a1, a2: a2)
    }

    static func evaluate(_ shape: AirfoilShape) -> ThinAirfoilResult { evaluate(camber: AirfoilAnalysis.camberLine(shape)) }
}

/// Inviscid linear-strength vortex panel method (Kuethe & Chow, §5.10) with
/// the Kutta condition γ(TE lower) + γ(TE upper) = 0. Forces from Cp.
struct AirfoilPanelResult: Equatable, Sendable {
    struct Sample: Equatable, Sendable { var x: Double; var y: Double; var cp: Double }
    var alpha: Double
    var cl: Double
    /// Lift from the circulation (Kutta–Joukowski), a cross-check of `cl`.
    var clCirculation: Double
    var cmQuarterChord: Double
    /// Pressure drag; ideally 0, a measure of the discretisation error.
    var cdPressure: Double
    var upper: [Sample]
    var lower: [Sample]
}

enum AirfoilPanelMethod {
    enum Failure: LocalizedError {
        case tooFewPanels, singular
        var errorDescription: String? { self == .tooFewPanels ? L("Too few panels for the panel method.") : L("The panel equations are singular.") }
    }

    /// `outline` as `AirfoilShape.outline` (upper TE → LE → lower TE, chord 1),
    /// `alpha` in radians, moment about (0.25, 0).
    static func solve(outline: [SIMD2<Double>], sharp: Bool, alpha: Double) throws -> AirfoilPanelResult {
        // Nodes clockwise from the lower trailing edge, as in Kuethe & Chow.
        // A blunt trailing edge stays open between the two end nodes.
        guard let te = outline.first else { throw Failure.tooFewPanels }
        let nodes = sharp ? [te] + outline.dropFirst().reversed() + [te] : Array(outline.reversed())
        let n = nodes.count - 1
        guard n >= 8 else { throw Failure.tooFewPanels }
        var xc = [Double](repeating: 0, count: n), yc = xc, length = xc, theta = xc
        for i in 0..<n {
            let a = nodes[i], b = nodes[i + 1]
            xc[i] = (a.x + b.x) / 2
            yc[i] = (a.y + b.y) / 2
            length[i] = max(1e-14, simd_distance(a, b))
            theta[i] = atan2(b.y - a.y, b.x - a.x)
        }
        var an = Array(repeating: [Double](repeating: 0, count: n + 1), count: n + 1)
        var at = Array(repeating: [Double](repeating: 0, count: n + 1), count: n)
        var rhs = [Double](repeating: 0, count: n + 1)
        for i in 0..<n {
            var cn1 = [Double](repeating: 0, count: n), cn2 = cn1, ct1 = cn1, ct2 = cn1
            for j in 0..<n {
                if i == j {
                    cn1[j] = -1; cn2[j] = 1
                    ct1[j] = .pi / 2; ct2[j] = .pi / 2
                    continue
                }
                let dx = xc[i] - nodes[j].x, dy = yc[i] - nodes[j].y
                let a = -dx * cos(theta[j]) - dy * sin(theta[j])
                let b = dx * dx + dy * dy
                let c = sin(theta[i] - theta[j]), d = cos(theta[i] - theta[j])
                let e = dx * sin(theta[j]) - dy * cos(theta[j])
                let s = length[j]
                let f = log(max(1e-300, 1 + s * (s + 2 * a) / b))
                let g = atan2(e * s, b + a * s)
                let p = dx * sin(theta[i] - 2 * theta[j]) + dy * cos(theta[i] - 2 * theta[j])
                let q = dx * cos(theta[i] - 2 * theta[j]) - dy * sin(theta[i] - 2 * theta[j])
                cn2[j] = d + 0.5 * q * f / s - (a * c + d * e) * g / s
                cn1[j] = 0.5 * d * f + c * g - cn2[j]
                ct2[j] = c + 0.5 * p * f / s + (a * d - c * e) * g / s
                ct1[j] = 0.5 * c * f - d * g - ct2[j]
            }
            an[i][0] = cn1[0]
            an[i][n] = cn2[n - 1]
            at[i][0] = ct1[0]
            at[i][n] = ct2[n - 1]
            for j in 1..<n {
                an[i][j] = cn1[j] + cn2[j - 1]
                at[i][j] = ct1[j] + ct2[j - 1]
            }
            rhs[i] = sin(theta[i] - alpha)
        }
        an[n][0] = 1
        an[n][n] = 1
        guard let gamma = AirfoilMath.solve(an, rhs) else { throw Failure.singular }

        var cp = [Double](repeating: 0, count: n)
        var fx = 0.0, fy = 0.0, moment = 0.0
        for i in 0..<n {
            var vt = cos(theta[i] - alpha)
            for j in 0...n { vt += at[i][j] * gamma[j] }
            cp[i] = 1 - vt * vt
            // Outward normal of a clockwise contour.
            let nx = -sin(theta[i]), ny = cos(theta[i])
            let px = -cp[i] * nx * length[i], py = -cp[i] * ny * length[i]
            fx += px
            fy += py
            moment += (xc[i] - 0.25) * py - yc[i] * px
        }
        var circulation = 0.0
        for j in 0..<n { circulation += (gamma[j] + gamma[j + 1]) / 2 * length[j] }
        circulation *= 2 * .pi
        // Upper/lower split at the leading edge (smallest x node).
        let le = nodes.indices.min { nodes[$0].x < nodes[$1].x } ?? n / 2
        var upper: [AirfoilPanelResult.Sample] = [], lower: [AirfoilPanelResult.Sample] = []
        for i in 0..<n {
            let sample = AirfoilPanelResult.Sample(x: xc[i], y: yc[i], cp: cp[i])
            if i < le { lower.append(sample) } else { upper.append(sample) }
        }
        lower.reverse()
        return AirfoilPanelResult(alpha: alpha, cl: fy * cos(alpha) - fx * sin(alpha), clCirculation: 2 * circulation,
                                  cmQuarterChord: -moment, cdPressure: fx * cos(alpha) + fy * sin(alpha), upper: upper, lower: lower)
    }

    static func solve(_ shape: AirfoilShape, sharp: Bool, alpha: Double) throws -> AirfoilPanelResult {
        try solve(outline: shape.outline(sharp: sharp), sharp: sharp, alpha: alpha)
    }
}
