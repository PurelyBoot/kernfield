//
//  FormulaStudentTrackLayout.swift
//  Kernfield - Open Engineering Workbench
//
//  FSG-style autocross from the team sketch: four rounded lobes, S/F on the
//  bottom corridor, ≤5-cone slaloms at ≥10 m spacing, Catmull–Rom centreline.
//

import Foundation

enum FormulaStudentTrackSegmentKind: String, Codable, Sendable {
    case curve
    case straight
    case slalom
}

struct FormulaStudentTrackCone: Codable, Equatable, Sendable {
    var xMetres: Double
    var yMetres: Double
    /// Distance along centreline nearest this cone [m].
    var distanceMetres: Double
}

struct FormulaStudentTrackStraightRange: Equatable, Sendable {
    var startMetres: Double
    var endMetres: Double
}

struct FormulaStudentTrackLayout: Equatable, Sendable {
    var samples: [FormulaStudentTrackSample]
    /// Distance along the centreline of the start/finish cord [m].
    var startFinishDistanceMetres: Double
    var startFinishXMetres: Double
    var startFinishYMetres: Double
    var straightRanges: [FormulaStudentTrackStraightRange]
    var cones: [FormulaStudentTrackCone]
    var notes: String

    var lengthMetres: Double { samples.last?.distanceMetres ?? 0 }
}

enum FormulaStudentTrackBuilder {
    /// Minimum centreline spacing between consecutive slalom cones [m].
    static let minSlalomConeSpacingMetres = 10.0

    /// Sketch-inspired Autocross (~1 km): four open horseshoe lobes left→right,
    /// southern return (no self-cross), Catmull–Rom smoothing, ≥10 m slaloms.
    static func handDrawnFSGStyleLayout(spacingMetres: Double = 1.0) -> FormulaStudentTrackLayout {
        enum Mark {
            case straight
            case sweeper
            case hairpin
            case slalom(cones: Int)
        }
        struct Vertex {
            var x: Double
            var y: Double
            var mark: Mark
        }

        // Metres, X right / Y up — matches team sketch: start bottom-left, four
        // upward open horseshoes progressing east (west leg up → rounded top →
        // east leg down), then southern return west. Slalom spans stay ≥55–70 m
        // so 4–5 cones sit ≥10 m apart; global scale-up to ~1 km only stretches.
        let raw: [Vertex] = [
            // Lobe 1 (left) — slalom ascending on west leg
            .init(x: 18, y: 28, mark: .straight),
            .init(x: 18, y: 45, mark: .straight),
            .init(x: 20, y: 100, mark: .slalom(cones: 4)),
            .init(x: 28, y: 120, mark: .sweeper),
            .init(x: 42, y: 128, mark: .sweeper),
            .init(x: 55, y: 118, mark: .sweeper),
            .init(x: 58, y: 70, mark: .straight),
            .init(x: 60, y: 28, mark: .straight),

            // Lobe 2 — slalom descending on east leg
            .init(x: 75, y: 28, mark: .straight),
            .init(x: 78, y: 50, mark: .sweeper),
            .init(x: 80, y: 100, mark: .straight),
            .init(x: 95, y: 135, mark: .sweeper),
            .init(x: 115, y: 130, mark: .sweeper),
            .init(x: 118, y: 100, mark: .straight),
            .init(x: 120, y: 40, mark: .slalom(cones: 5)),
            .init(x: 122, y: 28, mark: .straight),

            // Lobe 3 (tall) — blue up, slalom descending on east leg
            .init(x: 140, y: 28, mark: .straight),
            .init(x: 142, y: 55, mark: .straight),
            .init(x: 145, y: 110, mark: .straight),
            .init(x: 160, y: 155, mark: .sweeper),
            .init(x: 180, y: 150, mark: .sweeper),
            .init(x: 185, y: 110, mark: .straight),
            .init(x: 188, y: 40, mark: .slalom(cones: 5)),
            .init(x: 190, y: 28, mark: .straight),

            // Lobe 4 (right) — blue up and down
            .init(x: 208, y: 28, mark: .straight),
            .init(x: 210, y: 50, mark: .straight),
            .init(x: 212, y: 100, mark: .straight),
            .init(x: 228, y: 135, mark: .sweeper),
            .init(x: 248, y: 128, mark: .sweeper),
            .init(x: 252, y: 80, mark: .straight),
            .init(x: 255, y: 28, mark: .straight),

            // South return west → close at start (S/F on return under L3/L4)
            .init(x: 260, y: 16, mark: .hairpin),
            .init(x: 240, y: 6, mark: .sweeper),
            .init(x: 180, y: 5, mark: .straight),
            .init(x: 100, y: 6, mark: .straight),
            .init(x: 50, y: 8, mark: .sweeper),
            .init(x: 18, y: 10, mark: .sweeper),
            .init(x: 18, y: 28, mark: .straight)
        ]

        var controls: [(x: Double, y: Double, kind: FormulaStudentTrackSegmentKind)] = []
        var conesDraft: [(Double, Double)] = []

        for i in 0..<raw.count {
            let v = raw[i]
            if case .slalom(let coneCount) = v.mark, i > 0 {
                let prev = raw[i - 1]
                if controls.last.map({ hypot($0.x - prev.x, $0.y - prev.y) < 1e-6 }) == true {
                    controls.removeLast()
                }
                // Use the marked endpoint as the slalom end (waypoints already sized ≥10 m gaps).
                let end = (v.x, v.y)
                let weave = slalomControls(
                    from: (prev.x, prev.y),
                    to: end,
                    coneCount: min(5, max(2, coneCount)),
                    cones: &conesDraft
                )
                controls.append(contentsOf: weave)
            } else {
                let kind: FormulaStudentTrackSegmentKind
                switch v.mark {
                case .straight: kind = .straight
                case .slalom: kind = .slalom
                default: kind = .curve
                }
                controls.append((v.x, v.y, kind))
            }
        }

        let spacing = max(0.5, spacingMetres)
        let sampled = sampleCentripetalCatmullRom(controls: controls, spacingMetres: spacing)
        guard sampled.count > 2 else {
            return FormulaStudentTrackLayout(
                samples: [], startFinishDistanceMetres: 0,
                startFinishXMetres: 0, startFinishYMetres: 0,
                straightRanges: [], cones: [],
                notes: L("Track spline failed to sample.")
            )
        }

        var samples: [FormulaStudentTrackSample] = []
        var straightRanges: [FormulaStudentTrackStraightRange] = []
        var distance = 0.0
        var heading = 0.0
        var openStraightStart: Double?
        samples.append(.init(
            distanceMetres: 0,
            curvaturePerMetre: 0,
            xMetres: sampled[0].x,
            yMetres: sampled[0].y
        ))

        func closeStraight(at d: Double) {
            if let start = openStraightStart, d - start > 8 {
                straightRanges.append(.init(startMetres: start, endMetres: d))
            }
            openStraightStart = nil
        }

        for i in 1..<sampled.count {
            let p = sampled[i]
            let prev = samples[samples.count - 1]
            let pdx = p.x - (prev.xMetres ?? p.x)
            let pdy = p.y - (prev.yMetres ?? p.y)
            let ds = hypot(pdx, pdy)
            guard ds > 1e-4 else { continue }
            let newHeading = atan2(pdy, pdx)
            var dHeading = newHeading - heading
            while dHeading > .pi { dHeading -= 2 * .pi }
            while dHeading < -.pi { dHeading += 2 * .pi }
            let kappaRaw = p.curvature.isFinite ? p.curvature : (dHeading / ds)
            let curvature = max(-1 / 9.0, min(1 / 9.0, kappaRaw))
            heading = newHeading
            distance += ds
            let isStraight = p.kind == .straight || abs(curvature) < 0.01
            if isStraight {
                if openStraightStart == nil { openStraightStart = distance - ds }
            } else {
                closeStraight(at: distance - ds)
            }
            samples.append(.init(
                distanceMetres: distance,
                curvaturePerMetre: curvature,
                xMetres: p.x,
                yMetres: p.y
            ))
        }
        closeStraight(at: distance)

        var cones: [FormulaStudentTrackCone] = conesDraft.map { c in
            let nearest = samples.min(by: {
                hypot(($0.xMetres ?? 0) - c.0, ($0.yMetres ?? 0) - c.1)
                    < hypot(($1.xMetres ?? 0) - c.0, ($1.yMetres ?? 0) - c.1)
            })
            return .init(xMetres: c.0, yMetres: c.1, distanceMetres: nearest?.distanceMetres ?? 0)
        }

        // Stretch toward ~1 km if short — never compress, so 10 m cone gaps stay ≥10 m.
        let targetLength = 1_000.0
        var scale = 1.0
        if distance > 50, distance < targetLength * 0.92 {
            scale = targetLength / distance
            samples = samples.map {
                .init(
                    distanceMetres: $0.distanceMetres * scale,
                    curvaturePerMetre: $0.curvaturePerMetre / scale,
                    xMetres: ($0.xMetres ?? 0) * scale,
                    yMetres: ($0.yMetres ?? 0) * scale
                )
            }
            straightRanges = straightRanges.map {
                .init(startMetres: $0.startMetres * scale, endMetres: $0.endMetres * scale)
            }
            cones = cones.map {
                .init(xMetres: $0.xMetres * scale, yMetres: $0.yMetres * scale, distanceMetres: $0.distanceMetres * scale)
            }
            distance *= scale
        }

        // Orange S/F on the southern return under lobes 3/4 (sketch).
        let sfTargetX = 180.0 * scale
        let sfTargetY = 5.0 * scale
        let sfSample = samples.min(by: {
            hypot(($0.xMetres ?? 0) - sfTargetX, ($0.yMetres ?? 0) - sfTargetY)
                < hypot(($1.xMetres ?? 0) - sfTargetX, ($1.yMetres ?? 0) - sfTargetY)
        })

        return FormulaStudentTrackLayout(
            samples: samples,
            startFinishDistanceMetres: sfSample?.distanceMetres ?? 0,
            startFinishXMetres: sfSample?.xMetres ?? sfTargetX,
            startFinishYMetres: sfSample?.yMetres ?? sfTargetY,
            straightRanges: straightRanges,
            cones: cones,
            notes: String(
                format: L("Sketch-inspired Autocross · 4 rounded lobes L→R · Catmull–Rom · slalom cones ≥ %.0f m apart · κ clamp R≥9 m. Representative — not the official map."),
                minSlalomConeSpacingMetres * scale
            )
        )
    }

    static func defaultGeneratedTrack() -> [FormulaStudentTrackSample] {
        defaultLayout().samples
    }

    static func defaultLayout() -> FormulaStudentTrackLayout {
        layout(for: .sketchInspired)
    }

    static func layout(for preset: FormulaStudentBuiltInTrack) -> FormulaStudentTrackLayout {
        switch preset {
        case .sketchInspired:
            return handDrawnFSGStyleLayout()
        case .fsgDriveMap:
            return layoutFromCentreline(
                FormulaStudentFSGDriveTrackData.centrelineMetres,
                spacingMetres: 1.0,
                notes: L("FSG Drive map · Optimum Lap centreline from Track.xcf · scaled ≈1 km. Representative — not survey-grade.")
            )
        }
    }

    /// Build a simulation layout from a closed plan-view polyline [m].
    static func layoutFromCentreline(
        _ points: [(x: Double, y: Double)],
        spacingMetres: Double = 1.0,
        notes: String
    ) -> FormulaStudentTrackLayout {
        guard points.count >= 3 else {
            return FormulaStudentTrackLayout(
                samples: [], startFinishDistanceMetres: 0,
                startFinishXMetres: 0, startFinishYMetres: 0,
                straightRanges: [], cones: [], notes: L("Centreline too short.")
            )
        }
        let spacing = max(0.5, spacingMetres)
        var samples: [FormulaStudentTrackSample] = []
        var straightRanges: [FormulaStudentTrackStraightRange] = []
        var distance = 0.0
        var heading = 0.0
        var openStraightStart: Double?

        func closeStraight(at d: Double) {
            if let start = openStraightStart, d - start > 8 {
                straightRanges.append(.init(startMetres: start, endMetres: d))
            }
            openStraightStart = nil
        }

        samples.append(.init(distanceMetres: 0, curvaturePerMetre: 0, xMetres: points[0].x, yMetres: points[0].y))

        for i in 1..<points.count {
            let p = points[i]
            let prev = points[i - 1]
            let pdx = p.x - prev.x
            let pdy = p.y - prev.y
            let chord = hypot(pdx, pdy)
            guard chord > 1e-6 else { continue }
            let steps = max(1, Int(ceil(chord / spacing)))
            for s in 1...steps {
                let t = Double(s) / Double(steps)
                let x = prev.x + pdx * t
                let y = prev.y + pdy * t
                let last = samples[samples.count - 1]
                let dx = x - (last.xMetres ?? x)
                let dy = y - (last.yMetres ?? y)
                let ds = hypot(dx, dy)
                guard ds > 1e-4 else { continue }
                let newHeading = atan2(dy, dx)
                var dHeading = newHeading - heading
                while dHeading > .pi { dHeading -= 2 * .pi }
                while dHeading < -.pi { dHeading += 2 * .pi }
                let curvature = max(-1 / 9.0, min(1 / 9.0, dHeading / ds))
                heading = newHeading
                distance += ds
                if abs(curvature) < 0.01 {
                    if openStraightStart == nil { openStraightStart = distance - ds }
                } else {
                    closeStraight(at: distance - ds)
                }
                samples.append(.init(
                    distanceMetres: distance,
                    curvaturePerMetre: curvature,
                    xMetres: x,
                    yMetres: y
                ))
            }
        }
        closeStraight(at: distance)

        return FormulaStudentTrackLayout(
            samples: samples,
            startFinishDistanceMetres: 0,
            startFinishXMetres: samples.first?.xMetres ?? 0,
            startFinishYMetres: samples.first?.yMetres ?? 0,
            straightRanges: straightRanges,
            cones: [],
            notes: notes
        )
    }

    /// True if any non-adjacent centreline segments properly intersect (self-crossing).
    /// Start/end of the closed lap are excluded (shared S/F corridor).
    static func centrelineSelfIntersects(_ samples: [FormulaStudentTrackSample], skipNearby: Int = 14) -> Bool {
        let dense: [(Double, Double)] = samples.compactMap { s in
            guard let x = s.xMetres, let y = s.yMetres else { return nil }
            return (x, y)
        }
        let strideN = max(1, dense.count / 280)
        let pts = stride(from: 0, to: dense.count, by: strideN).map { dense[$0] }
        guard pts.count > skipNearby * 4 else { return false }
        let margin = max(skipNearby, pts.count / 10)
        for i in margin..<(pts.count - 1 - margin) {
            let j0 = i + skipNearby
            guard j0 < pts.count - 1 - margin else { break }
            for j in j0..<(pts.count - 1 - margin) {
                if segmentsIntersect(pts[i], pts[i + 1], pts[j], pts[j + 1]) {
                    return true
                }
            }
        }
        return false
    }

    /// Minimum pairwise spacing among laid-out cones (after any global scale).
    static func minimumConeSpacing(_ cones: [FormulaStudentTrackCone]) -> Double {
        guard cones.count >= 2 else { return .infinity }
        var best = Double.infinity
        for i in 0..<cones.count {
            for j in (i + 1)..<cones.count {
                let d = hypot(cones[i].xMetres - cones[j].xMetres, cones[i].yMetres - cones[j].yMetres)
                // Only compare neighbours along the same slalom (nearby distance along track).
                if abs(cones[i].distanceMetres - cones[j].distanceMetres) < 60 {
                    best = min(best, d)
                }
            }
        }
        return best
    }

    // MARK: - Slalom controls

    private static func requiredSlalomLength(coneCount: Int) -> Double {
        let n = min(5, max(2, coneCount))
        // (n−1) gaps at 10 m + entry/exit margins so the weave is driveable.
        return Double(n - 1) * minSlalomConeSpacingMetres + 16
    }

    private static func extendedEndpoint(
        from start: (Double, Double),
        toward: (Double, Double),
        length: Double
    ) -> (Double, Double) {
        let dx = toward.0 - start.0
        let dy = toward.1 - start.1
        let len = hypot(dx, dy)
        guard len > 1e-6 else { return (start.0, start.1 + length) }
        let s = length / len
        return (start.0 + dx * s, start.1 + dy * s)
    }

    /// Weave control points around ≤5 cones spaced ≥10 m on the centreline.
    private static func slalomControls(
        from start: (Double, Double),
        to end: (Double, Double),
        coneCount: Int,
        cones: inout [(Double, Double)]
    ) -> [(x: Double, y: Double, kind: FormulaStudentTrackSegmentKind)] {
        var end = end
        let n = min(5, max(2, coneCount))
        var dx = end.0 - start.0
        var dy = end.1 - start.1
        var len = hypot(dx, dy)
        let needed = requiredSlalomLength(coneCount: n)
        if len < needed {
            end = extendedEndpoint(from: start, toward: end, length: needed)
            dx = end.0 - start.0
            dy = end.1 - start.1
            len = hypot(dx, dy)
        }
        guard len > 1e-6 else { return [(start.0, start.1, .slalom), (end.0, end.1, .slalom)] }
        let ux = dx / len, uy = dy / len
        let nx = -uy, ny = ux
        let amplitude = 1.6
        // Centre the cone row; exact 10 m spacing along the centreline.
        let coneSpan = Double(n - 1) * minSlalomConeSpacingMetres
        let first = (len - coneSpan) * 0.5
        var points: [(x: Double, y: Double, kind: FormulaStudentTrackSegmentKind)] = [
            (start.0, start.1, .slalom)
        ]
        for k in 0..<n {
            let dist = first + Double(k) * minSlalomConeSpacingMetres
            let cx = start.0 + ux * dist
            let cy = start.1 + uy * dist
            cones.append((cx, cy))
            let side = (k % 2 == 0) ? 1.0 : -1.0
            points.append((cx + nx * amplitude * side, cy + ny * amplitude * side, .slalom))
        }
        points.append((end.0, end.1, .slalom))
        return points
    }

    // MARK: - Segment intersection

    private static func segmentsIntersect(
        _ a: (Double, Double), _ b: (Double, Double),
        _ c: (Double, Double), _ d: (Double, Double)
    ) -> Bool {
        func cross(_ o: (Double, Double), _ p: (Double, Double), _ q: (Double, Double)) -> Double {
            (p.0 - o.0) * (q.1 - o.1) - (p.1 - o.1) * (q.0 - o.0)
        }
        // Proper crossing only — ignore near-parallel / grazing contacts.
        let d1 = cross(a, b, c)
        let d2 = cross(a, b, d)
        let d3 = cross(c, d, a)
        let d4 = cross(c, d, b)
        let eps = 1e-7
        if abs(d1) < eps && abs(d2) < eps { return false } // colinear overlap
        if ((d1 > eps && d2 < -eps) || (d1 < -eps && d2 > eps))
            && ((d3 > eps && d4 < -eps) || (d3 < -eps && d4 > eps)) {
            return true
        }
        return false
    }

    // MARK: - Centripetal Catmull–Rom

    private struct SampledPoint {
        var x: Double
        var y: Double
        var curvature: Double
        var kind: FormulaStudentTrackSegmentKind
    }

    private static func sampleCentripetalCatmullRom(
        controls: [(x: Double, y: Double, kind: FormulaStudentTrackSegmentKind)],
        spacingMetres: Double
    ) -> [SampledPoint] {
        guard controls.count >= 2 else { return [] }
        var pts = controls
        pts.insert(controls[0], at: 0)
        pts.append(controls[controls.count - 1])

        var output: [SampledPoint] = []
        var lastEmitted: (Double, Double)?

        for i in 1..<(pts.count - 2) {
            let p0 = pts[i - 1], p1 = pts[i], p2 = pts[i + 1], p3 = pts[i + 2]
            let chord = hypot(p2.x - p1.x, p2.y - p1.y)
            let steps = max(2, Int(ceil(chord / spacingMetres)))
            let startT = (i == 1) ? 0 : 1
            for s in startT...steps {
                let t = Double(s) / Double(steps)
                let (x, y, dx, dy, ddx, ddy) = centripetalCatmullRom(p0: p0, p1: p1, p2: p2, p3: p3, t: t)
                let speed2 = dx * dx + dy * dy
                let kappa = speed2 > 1e-12 ? (dx * ddy - dy * ddx) / pow(speed2, 1.5) : 0
                if let last = lastEmitted, hypot(x - last.0, y - last.1) < spacingMetres * 0.35 {
                    continue
                }
                let kind = t < 0.5 ? p1.kind : p2.kind
                output.append(.init(x: x, y: y, curvature: kappa, kind: kind))
                lastEmitted = (x, y)
            }
        }
        return output
    }

    private static func centripetalCatmullRom(
        p0: (x: Double, y: Double, kind: FormulaStudentTrackSegmentKind),
        p1: (x: Double, y: Double, kind: FormulaStudentTrackSegmentKind),
        p2: (x: Double, y: Double, kind: FormulaStudentTrackSegmentKind),
        p3: (x: Double, y: Double, kind: FormulaStudentTrackSegmentKind),
        t: Double
    ) -> (x: Double, y: Double, dx: Double, dy: Double, ddx: Double, ddy: Double) {
        let c = centripetalPositionOnly(p0: p0, p1: p1, p2: p2, p3: p3, t: t)
        let eps = 1e-4
        let tLo = max(0, t - eps)
        let tHi = min(1, t + eps)
        let lo = centripetalPositionOnly(p0: p0, p1: p1, p2: p2, p3: p3, t: tLo)
        let hi = centripetalPositionOnly(p0: p0, p1: p1, p2: p2, p3: p3, t: tHi)
        let dt = max(tHi - tLo, 1e-9)
        let dx = (hi.x - lo.x) / dt
        let dy = (hi.y - lo.y) / dt
        let ddx = (hi.x - 2 * c.x + lo.x) / (eps * eps)
        let ddy = (hi.y - 2 * c.y + lo.y) / (eps * eps)
        return (c.x, c.y, dx, dy, ddx, ddy)
    }

    private static func centripetalPositionOnly(
        p0: (x: Double, y: Double, kind: FormulaStudentTrackSegmentKind),
        p1: (x: Double, y: Double, kind: FormulaStudentTrackSegmentKind),
        p2: (x: Double, y: Double, kind: FormulaStudentTrackSegmentKind),
        p3: (x: Double, y: Double, kind: FormulaStudentTrackSegmentKind),
        t: Double
    ) -> (x: Double, y: Double) {
        let alpha = 0.5
        func tj(_ ti: Double, _ a: (x: Double, y: Double, kind: FormulaStudentTrackSegmentKind), _ b: (x: Double, y: Double, kind: FormulaStudentTrackSegmentKind)) -> Double {
            ti + pow(max(hypot(b.x - a.x, b.y - a.y), 1e-9), alpha)
        }
        let t0 = 0.0
        let t1 = tj(t0, p0, p1)
        let t2 = tj(t1, p1, p2)
        let t3 = tj(t2, p2, p3)
        let T = t1 + max(0, min(1, t)) * (t2 - t1)
        func mix(_ a: Double, _ b: Double, _ ta: Double, _ tb: Double, _ tt: Double) -> Double {
            let den = tb - ta
            if abs(den) < 1e-12 { return a }
            let u = (tt - ta) / den
            return a * (1 - u) + b * u
        }
        let a1x = mix(p0.x, p1.x, t0, t1, T), a1y = mix(p0.y, p1.y, t0, t1, T)
        let a2x = mix(p1.x, p2.x, t1, t2, T), a2y = mix(p1.y, p2.y, t1, t2, T)
        let a3x = mix(p2.x, p3.x, t2, t3, T), a3y = mix(p2.y, p3.y, t2, t3, T)
        let b1x = mix(a1x, a2x, t0, t2, T), b1y = mix(a1y, a2y, t0, t2, T)
        let b2x = mix(a2x, a3x, t1, t3, T), b2y = mix(a2y, a3y, t1, t3, T)
        return (mix(b1x, b2x, t1, t2, T), mix(b1y, b2y, t1, t2, T))
    }
}
