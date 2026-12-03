//
//  RocketNozzleContour.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum RocketNozzleContourKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case conical
    case parabolicBell

    var id: String { rawValue }

    var title: String {
        switch self {
        case .conical: return L("Conical (15° half-angle)")
        case .parabolicBell: return L("Bell (Rao-like, parabolic)")
        }
    }

    var blurb: String {
        switch self {
        case .conical:
            return L("Straight cone from throat to exit. Simple CAD revolve; heavier and less efficient than a bell.")
        case .parabolicBell:
            return L("Rao-style bell: 0.382·Rt throat arc and a parabola between inflection and exit angle. Length as % of a 15° cone (80 % is the classic choice). Geometric approximation, not a method-of-characteristics optimum.")
        }
    }
}

struct RocketNozzlePoint: Equatable, Sendable {
    /// Axial station from chamber head [mm].
    var xMillimetres: Double
    /// Wall radius [mm].
    var rMillimetres: Double
}

struct RocketNozzleContour: Equatable, Sendable {
    var kind: RocketNozzleContourKind
    var points: [RocketNozzlePoint]
    /// Human-readable parametric note for CAD (OpenSCAD / Python sketch).
    var cadFunctionNotes: String
    /// Axial station of the throat [mm].
    var throatXMillimetres: Double = 0
    /// Throat → exit length of the divergent section [mm] (the "nozzle length").
    var divergentLengthMillimetres: Double = 0
    /// Length of the 15° reference cone with the same ε and throat arc [mm].
    var referenceConeLengthMillimetres: Double = 0
    /// Wall angle where the bell starts (inflection) and at the exit [deg].
    var inflectionAngleDegrees: Double = 15
    var exitAngleDegrees: Double = 15
    /// Plausibility notes for the chosen length / angles (already localized).
    var hints: [String] = []

    var throatRadiusMillimetres: Double {
        points.map(\.rMillimetres).min() ?? 0
    }

    var exitRadiusMillimetres: Double {
        points.last?.rMillimetres ?? 0
    }

    /// Overall wall length including the rough chamber and convergent section [mm].
    var lengthMillimetres: Double {
        (points.last?.xMillimetres ?? 0) - (points.first?.xMillimetres ?? 0)
    }

    /// Chamber cylinder plus convergent section up to the throat [mm].
    var chamberAndConvergentLengthMillimetres: Double {
        throatXMillimetres - (points.first?.xMillimetres ?? 0)
    }

    /// Divergent length as a fraction of the 15° reference cone (0.8 = 80 % bell).
    var lengthFractionOfCone: Double {
        referenceConeLengthMillimetres > 0 ? divergentLengthMillimetres / referenceConeLengthMillimetres : 0
    }
}

/// Approximate Rao (thrust-optimised parabola) wall angles, digitized from the
/// classic Rao / Huzel & Huang design charts. Accuracy is a few degrees: good
/// enough for a starting contour, not a method-of-characteristics result.
enum RocketRaoAngles {
    static let expansionRatios: [Double] = [4, 5, 10, 20, 30, 40, 50, 100]
    static let fractions: [Double] = [0.6, 0.8, 0.9, 1.0]
    /// θn (inflection) per fraction row, per ε column [deg].
    static let inflection: [[Double]] = [
        [25.5, 26.5, 29.5, 32.0, 33.5, 34.5, 35.5, 37.5],
        [21.5, 22.5, 25.5, 28.0, 29.5, 30.5, 31.5, 33.5],
        [20.0, 21.0, 23.5, 26.0, 27.5, 28.5, 29.0, 31.0],
        [19.0, 20.0, 22.0, 24.5, 26.0, 27.0, 27.5, 29.5],
    ]
    /// θe (exit) per fraction row, per ε column [deg].
    static let exit: [[Double]] = [
        [18.0, 17.0, 15.0, 13.5, 13.0, 12.5, 12.0, 11.0],
        [14.0, 13.0, 10.5, 9.0, 8.0, 7.5, 7.0, 6.0],
        [11.5, 10.5, 8.5, 7.0, 6.5, 6.0, 5.5, 4.5],
        [10.0, 9.0, 7.0, 5.5, 5.0, 4.5, 4.0, 3.5],
    ]

    /// (θn, θe) in degrees, interpolated in log ε and length fraction (clamped to the chart).
    static func angles(expansionRatio: Double, lengthFraction: Double) -> (inflection: Double, exit: Double) {
        let logs = expansionRatios.map { log($0) }
        let le = min(logs.last!, max(logs.first!, log(max(1.01, expansionRatio))))
        var c = 0
        while c < logs.count - 2 && le > logs[c + 1] { c += 1 }
        let tc = (le - logs[c]) / (logs[c + 1] - logs[c])
        let f = min(fractions.last!, max(fractions.first!, lengthFraction))
        var r = 0
        while r < fractions.count - 2 && f > fractions[r + 1] { r += 1 }
        let tr = (f - fractions[r]) / (fractions[r + 1] - fractions[r])
        func bilinear(_ table: [[Double]]) -> Double {
            let a = table[r][c] + (table[r][c + 1] - table[r][c]) * tc
            let b = table[r + 1][c] + (table[r + 1][c + 1] - table[r + 1][c]) * tc
            return a + (b - a) * tr
        }
        return (bilinear(inflection), bilinear(exit))
    }
}

/// Presets for the bell length (fraction of the 15° cone).
enum RocketBellPreset: String, CaseIterable, Identifiable, Sendable {
    case rao60, rao80, rao90, rao100

    var id: String { rawValue }
    var fraction: Double {
        switch self {
        case .rao60: return 0.6
        case .rao80: return 0.8
        case .rao90: return 0.9
        case .rao100: return 1.0
        }
    }
    var title: String {
        switch self {
        case .rao60: return L("Short bell 60 %")
        case .rao80: return L("Rao 80 % (standard)")
        case .rao90: return L("Rao 90 %")
        case .rao100: return L("Long bell 100 %")
        }
    }
}

enum RocketNozzleContourBuilder {
    /// Downstream throat arc radius as a multiple of Rt (Rao convention).
    static let downstreamThroatArc = 0.382
    /// Accepted range of the bell length fraction before it is limited.
    static let fractionRange: ClosedRange<Double> = 0.5...1.2

    /// Length of a 15° half-angle cone from the throat (with the 0.382·Rt arc) to the exit [mm].
    static func referenceConeLength(throatRadius rt: Double, expansionRatio eps: Double) -> Double {
        let half = 15 * Double.pi / 180
        return (rt * (sqrt(max(1, eps)) - 1) + downstreamThroatArc * rt * (1 / cos(half) - 1)) / tan(half)
    }

    /// Builds a 2D meridional wall from current sizing (uses performance ε/At when available).
    static func build(
        settings: RocketEngineSettings,
        performance: RocketPerformanceResult?,
        kind: RocketNozzleContourKind,
        sampleCount: Int = 64
    ) -> RocketNozzleContour {
        let rt = (performance.map { sqrt($0.throatAreaM2 / .pi) } ?? (settings.throatDiameterMillimetres / 2000)) * 1000
        let eps = performance?.expansionRatio ?? max(settings.expansionRatio, 1.05)
        let re = rt * sqrt(eps)
        let rc = rt * 2.2 // rough chamber radius (contraction ratio ≈ 4.8)
        let lc = max(rt * 3.5, 20) // chamber cylinder length
        let lconv = max(1.6 * (rc - rt), 8)
        let cone = referenceConeLength(throatRadius: rt, expansionRatio: eps)
        var hints: [String] = []

        var points: [RocketNozzlePoint] = []
        points.reserveCapacity(sampleCount + 8)

        // Chamber cylinder
        let nCh = max(4, sampleCount / 8)
        for i in 0...nCh {
            let t = Double(i) / Double(nCh)
            points.append(RocketNozzlePoint(xMillimetres: t * lc, rMillimetres: rc))
        }
        // Smooth chamber contraction with zero slope at the cylinder and throat.
        let nConv = max(6, sampleCount / 6)
        for i in 1...nConv {
            let t = Double(i) / Double(nConv)
            let smooth = t * t * (3 - 2 * t)
            let r = rc + (rt - rc) * smooth
            points.append(RocketNozzlePoint(xMillimetres: lc + t * lconv, rMillimetres: r))
        }
        let xThroat = lc + lconv
        var divergent: Double
        var inflection = 15.0, exitAngle = 15.0
        if kind == .conical {
            divergent = (re - rt) / tan(15 * .pi / 180)
            let nDiv = max(12, sampleCount / 2)
            for i in 1...nDiv {
                let t = Double(i) / Double(nDiv)
                points.append(.init(xMillimetres: xThroat + t * divergent, rMillimetres: rt + (re - rt) * t))
            }
        } else {
            // Rao "thrust-optimised parabola": 0.382·Rt throat arc up to the
            // inflection angle θn, then a quadratic Bézier to the exit at θe.
            let override = settings.nozzleLengthOverrideMillimetres
            var fraction = settings.bellLengthFraction
            if override > 0 {
                divergent = override
                fraction = override / max(cone, 1e-9)
            } else {
                if !fraction.isFinite || !fractionRange.contains(fraction) {
                    let limited = min(fractionRange.upperBound, max(fractionRange.lowerBound, fraction.isFinite ? fraction : 0.8))
                    hints.append(String(format: L("Length fraction %.2f is outside %.0f–%.0f %% of the 15° cone and was limited to %.0f %%. Enter the fraction as a percentage, e.g. 80 %% for a standard Rao bell."),
                                        fraction, fractionRange.lowerBound * 100, fractionRange.upperBound * 100, limited * 100))
                    fraction = limited
                }
                divergent = fraction * cone
            }
            if settings.bellAnglesAutomatic {
                (inflection, exitAngle) = RocketRaoAngles.angles(expansionRatio: eps, lengthFraction: fraction)
            } else {
                inflection = min(45, max(10, settings.bellStartAngleDegrees))
                exitAngle = min(inflection - 1, max(0, settings.bellExitAngleDegrees))
            }
            let arc = downstreamThroatArc * rt
            var thetaN = inflection * .pi / 180
            var thetaE = exitAngle * .pi / 180
            let nx = arc * sin(thetaN)
            let nr = rt + arc * (1 - cos(thetaN))
            let span = divergent - nx
            if span <= 0.05 * divergent || re <= nr {
                hints.append(L("The bell is too short for this expansion ratio; it degenerates to a steep cone. Increase the length."))
            }
            let bellSpan = max(span, 1e-6)
            let meanSlope = (re - nr) / bellSpan
            // The tangent lines at N and E must intersect between them.
            if tan(thetaN) <= meanSlope * 1.05 {
                thetaN = atan(meanSlope * 1.15)
                hints.append(String(format: L("Inflection angle raised to %.1f° so the bell reaches Re within the chosen length."), thetaN * 180 / .pi))
            }
            if tan(thetaE) >= meanSlope * 0.95 {
                thetaE = atan(meanSlope * 0.85)
                hints.append(String(format: L("Exit angle lowered to %.1f° so the bell stays smooth for this length."), thetaE * 180 / .pi))
            }
            inflection = thetaN * 180 / .pi
            exitAngle = thetaE * 180 / .pi
            // The throat arc ends at the (possibly corrected) inflection angle.
            let nArc = max(8, sampleCount / 8)
            for i in 1...nArc {
                let angle = thetaN * Double(i) / Double(nArc)
                points.append(.init(xMillimetres: xThroat + arc * sin(angle), rMillimetres: rt + arc * (1 - cos(angle))))
            }
            let n = (x: arc * sin(thetaN), r: rt + arc * (1 - cos(thetaN)))
            let e = (x: divergent, r: re)
            let m1 = tan(thetaN), m2 = tan(thetaE)
            let qx = (e.r - n.r + m1 * n.x - m2 * e.x) / (m1 - m2)
            let q = (x: qx, r: n.r + m1 * (qx - n.x))
            let nBell = max(24, sampleCount / 2)
            for i in 1...nBell {
                let t = Double(i) / Double(nBell)
                let a = (1 - t) * (1 - t), b = 2 * (1 - t) * t, c = t * t
                points.append(.init(xMillimetres: xThroat + a * n.x + b * q.x + c * e.x,
                                    rMillimetres: a * n.r + b * q.r + c * e.r))
            }
            if fraction < 0.6 {
                hints.append(L("Below ~60 % the wall turns sharply: exit angle and divergence loss grow quickly (≈1–2 % thrust)."))
            } else if fraction > 1.0 {
                hints.append(L("Beyond ~100 % of the 15° cone the bell adds mass and length for almost no extra thrust."))
            }
            if exitAngle > 15 {
                hints.append(L("Exit angle above 15°: noticeable divergence loss."))
            }
        }

        let notes: String
        switch kind {
        case .conical:
            notes = """
            # Meridional wall (mm). Revolve about +X for a solid of revolution.
            # Conical half-angle ≈ 15°. Throat at x=\(String(format: "%.3f", xThroat)) mm, Rt=\(String(format: "%.3f", rt)) mm, Re=\(String(format: "%.3f", re)) mm.
            # Divergent length (throat → exit) = \(String(format: "%.1f", divergent)) mm.
            # OpenSCAD sketch:
            #   polygon(points=[[x0,r0],…,[xn,rn],[xn,0],[x0,0]]);
            #   rotate_extrude() polygon(...);
            """
        case .parabolicBell:
            notes = """
            # Meridional wall (mm): rough chamber + smooth convergent, 0.382·Rt throat arc, quadratic Bézier bell (Rao TOP).
            # Throat at x=\(String(format: "%.3f", xThroat)) mm. Divergent length = \(String(format: "%.1f", divergent)) mm = \(String(format: "%.0f", divergent / max(cone, 1e-9) * 100)) % of the 15° cone (\(String(format: "%.1f", cone)) mm).
            # Inflection/exit angles = \(String(format: "%.1f/%.1f", inflection, exitAngle)) deg\(settings.bellAnglesAutomatic ? " (approx. Rao charts)" : "").
            # Geometric Rao-like approximation, not a method-of-characteristics optimum or flight-ready wall.
            """
        }

        return RocketNozzleContour(
            kind: kind, points: points, cadFunctionNotes: notes,
            throatXMillimetres: xThroat, divergentLengthMillimetres: divergent,
            referenceConeLengthMillimetres: cone,
            inflectionAngleDegrees: inflection, exitAngleDegrees: exitAngle, hints: hints
        )
    }

    static func csv(contour: RocketNozzleContour) -> String {
        var lines = ["x_mm,r_mm"]
        for p in contour.points {
            lines.append(String(format: "%.6f,%.6f", p.xMillimetres, p.rMillimetres))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// OpenSCAD fragment: polygon + rotate_extrude.
    static func openSCAD(contour: RocketNozzleContour, name: String = "kernfield_nozzle") -> String {
        let pts = contour.points.map { String(format: "[%.4f, %.4f]", $0.rMillimetres, $0.xMillimetres) }
        let lastX = contour.points.last?.xMillimetres ?? 0
        let firstX = contour.points.first?.xMillimetres ?? 0
        return """
        // \(name) — Kernfield rocket contour (\(contour.kind.title))
        // Units: millimetres. rotate_extrude revolves radius/axial pairs about Z, then maps +Z to +X.
        module \(sanitizeIdent(name))() {
          rotate([0, 90, 0])
            rotate_extrude($fn = 96)
              polygon(points = [
                \(pts.joined(separator: ",\n                ")),
                [0, \(String(format: "%.4f", lastX))],
                [0, \(String(format: "%.4f", firstX))]
              ]);
        }
        \(sanitizeIdent(name))();
        """
    }

    private static func sanitizeIdent(_ raw: String) -> String {
        let filtered = raw.map { ch -> Character in
            ch.isLetter || ch.isNumber ? ch : "_"
        }
        let s = String(filtered)
        if let first = s.first, first.isNumber { return "n_" + s }
        return s.isEmpty ? "kernfield_nozzle" : s
    }
}
