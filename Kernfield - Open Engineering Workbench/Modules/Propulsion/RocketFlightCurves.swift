//
//  RocketFlightCurves.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// U.S. Standard Atmosphere 1976 (geopotential layers to 84.852 km), with an
/// exponential continuation above (scale height 6.5 km, an approximation).
enum StandardAtmosphere {
    private static let r0 = 6_356_766.0
    private static let g0 = 9.80665
    private static let gasConstant = 287.053
    /// Base geopotential height [m], base temperature [K], lapse rate [K/m], base pressure [Pa].
    private static let layers: [(h: Double, t: Double, lapse: Double, p: Double)] = [
        (0, 288.15, -0.0065, 101_325),
        (11_000, 216.65, 0, 22_632.06),
        (20_000, 216.65, 0.001, 5_474.889),
        (32_000, 228.65, 0.0028, 868.0187),
        (47_000, 270.65, 0, 110.9063),
        (51_000, 270.65, -0.0028, 66.93887),
        (71_000, 214.65, -0.002, 3.956420),
        (84_852, 186.946, 0, 0.3733836),
    ]

    static func geopotential(_ h: Double) -> Double { r0 * h / (r0 + h) }

    static func pressure(altitudeMetres h: Double) -> Double {
        let z = geopotential(max(0, h))
        let top = layers.last!
        if z >= top.h {
            return top.p * exp(-(z - top.h) / 6_500)
        }
        let layer = layers.last { $0.h <= z }!
        if layer.lapse == 0 {
            return layer.p * exp(-g0 * (z - layer.h) / (gasConstant * layer.t))
        }
        let t = layer.t + layer.lapse * (z - layer.h)
        return layer.p * pow(layer.t / t, g0 / (gasConstant * layer.lapse))
    }

    /// Altitude [m] at which the standard pressure equals `p` (bisection, 0–200 km).
    static func altitude(forPressure p: Double) -> Double {
        if p >= pressure(altitudeMetres: 0) { return 0 }
        var lo = 0.0, hi = 200_000.0
        for _ in 0..<80 {
            let mid = (lo + hi) / 2
            if pressure(altitudeMetres: mid) > p { lo = mid } else { hi = mid }
        }
        return (lo + hi) / 2
    }
}

/// Summerfield criterion: the attached-flow ideal result is doubtful once the
/// exit pressure falls below about 0.4 of the ambient pressure.
enum RocketSeparation {
    static let summerfieldRatio = 0.4

    static func isLikely(exitPressure pe: Double, ambient pa: Double) -> Bool {
        pe < summerfieldRatio * pa
    }

    /// Lowest altitude at which the nozzle flows full (pe ≥ 0.4 p∞); 0 if always.
    static func safeAltitude(exitPressure pe: Double) -> Double {
        StandardAtmosphere.altitude(forPressure: pe / summerfieldRatio)
    }
}

/// Chamber-pressure history of one burn, as a fraction of the design Pc.
/// The ideal model has no combustion dynamics, so the shape is chosen here.
enum RocketBurnProfileKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case constant, throttleBucket, regressive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .constant: return L("Constant thrust")
        case .throttleBucket: return L("Throttle bucket (max-Q)")
        case .regressive: return L("Regressive (linear throttle-down)")
        }
    }
}

struct RocketBurnProfile: Equatable, Codable, Sendable {
    var kind: RocketBurnProfileKind = .constant
    var burnSeconds: Double = 150
    var startupSeconds: Double = 2
    var shutdownSeconds: Double = 1.5
    /// Throttle level of the bucket, or the final level of a regressive burn [%].
    var throttlePercent: Double = 70
    var bucketStartSeconds: Double = 45
    var bucketEndSeconds: Double = 75

    /// Pc / Pc_design at time t (smooth start-up and shutdown ramps).
    func fraction(at t: Double) -> Double {
        let burn = max(0.1, burnSeconds)
        guard t >= 0, t <= burn else { return 0 }
        func smooth(_ x: Double) -> Double { let c = min(1, max(0, x)); return c * c * (3 - 2 * c) }
        let rampUp = startupSeconds > 0 ? smooth(t / startupSeconds) : 1
        let rampDown = shutdownSeconds > 0 ? smooth((burn - t) / shutdownSeconds) : 1
        let level = min(1, max(0.05, throttlePercent / 100))
        let shape: Double
        switch kind {
        case .constant:
            shape = 1
        case .throttleBucket:
            let edge = max(1, 0.15 * max(0, bucketEndSeconds - bucketStartSeconds))
            let into = smooth((t - bucketStartSeconds) / edge)
            let out = smooth((bucketEndSeconds - t) / edge)
            shape = 1 - (1 - level) * min(into, out)
        case .regressive:
            shape = 1 - (1 - level) * (t / burn)
        }
        return rampUp * rampDown * shape
    }
}

extension RocketBurnProfile {
    /// Missing keys (older projects) keep their defaults.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try c.decodeIfPresent(RocketBurnProfileKind.self, forKey: .kind) { kind = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .burnSeconds) { burnSeconds = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .startupSeconds) { startupSeconds = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .shutdownSeconds) { shutdownSeconds = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .throttlePercent) { throttlePercent = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .bucketStartSeconds) { bucketStartSeconds = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .bucketEndSeconds) { bucketEndSeconds = v }
    }
}

/// Persisted inputs of the thrust-curve box (saved with the project).
struct RocketFlightCurvesSettings: Equatable, Codable, Sendable {
    var profile = RocketBurnProfile()
    /// Expansion ratios to compare, as typed ("8; 16; 34"); empty = defaults around the design ε.
    var expansionRatiosText = ""
    var designAltitudeKilometres = 10.0
    var maximumAltitudeKilometres = 80.0
}

extension RocketFlightCurvesSettings {
    /// Missing keys (older projects) keep their defaults.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try c.decodeIfPresent(RocketBurnProfile.self, forKey: .profile) { profile = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .expansionRatiosText) { expansionRatiosText = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .designAltitudeKilometres) { designAltitudeKilometres = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .maximumAltitudeKilometres) { maximumAltitudeKilometres = v }
    }
}

struct RocketTimePoint: Equatable, Sendable {
    var time: Double
    var pressureFraction: Double
    var chamberPressurePa: Double
    var massFlowKgS: Double
    var thrustNewtons: Double
    var propellantUsedKg: Double
    var separationLikely: Bool
}

struct RocketAltitudePoint: Equatable, Sendable {
    var altitudeMetres: Double
    var ambientPressurePa: Double
    var thrustNewtons: Double
    var ispSeconds: Double
    var separationLikely: Bool
}

struct RocketNozzleVariant: Equatable, Sendable, Identifiable {
    var expansionRatio: Double
    var isOptimum: Bool
    var points: [RocketAltitudePoint]
    /// Lowest altitude with pe ≥ 0.4 p∞ (full flowing nozzle).
    var safeAltitudeMetres: Double
    var exitPressurePa: Double

    var id: Double { expansionRatio }
}

/// Thrust over burn time, thrust and Isp over altitude, nozzle variants.
/// All points use the same frozen γ / c* ideal 1D model as the sizing.
enum RocketFlightCurves {
    /// Sizing settings with the evaluated chamber pressure fixed (thrust from Pc).
    static func base(_ settings: RocketEngineSettings, _ p: RocketPerformanceResult) -> RocketEngineSettings {
        var s = settings
        s.chamberPressureBar = p.chamberPressurePa / 1e5
        s.expansionRatio = p.expansionRatio
        s.solveTarget = .thrustFromPc
        return s
    }

    static func evaluate(_ base: RocketEngineSettings, pressureFraction f: Double = 1,
                         ambient pa: Double, expansionRatio eps: Double? = nil) -> RocketPerformanceResult {
        var s = base
        s.chamberPressureBar = base.chamberPressureBar * f
        s.ambientPressurePa = max(0, pa)
        if let eps { s.expansionRatio = eps }
        return RocketIdealPerformance.evaluate(settings: s)
    }

    /// Thrust, Pc and mass flow over the burn at the design ambient pressure.
    static func timeCurve(settings: RocketEngineSettings, performance p: RocketPerformanceResult,
                          profile: RocketBurnProfile, samples: Int = 241) -> [RocketTimePoint] {
        let base = base(settings, p)
        let n = max(2, samples)
        var used = 0.0
        var previous: (t: Double, mdot: Double)?
        return (0..<n).map { k in
            let t = profile.burnSeconds * Double(k) / Double(n - 1)
            let f = profile.fraction(at: t)
            let r = f > 1e-6 ? evaluate(base, pressureFraction: f, ambient: settings.ambientPressurePa) : nil
            let mdot = r?.massFlowKgS ?? 0
            if let previous { used += 0.5 * (previous.mdot + mdot) * (t - previous.t) }
            previous = (t, mdot)
            return RocketTimePoint(
                time: t, pressureFraction: f, chamberPressurePa: (r?.chamberPressurePa ?? 0),
                massFlowKgS: mdot, thrustNewtons: max(0, r?.thrustNewtons ?? 0), propellantUsedKg: used,
                separationLikely: r.map { RocketSeparation.isLikely(exitPressure: $0.exitPressurePa, ambient: settings.ambientPressurePa) } ?? false
            )
        }
    }

    /// Total impulse [N·s] by the trapezoidal rule.
    static func totalImpulse(_ points: [RocketTimePoint]) -> Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + 0.5 * ($1.0.thrustNewtons + $1.1.thrustNewtons) * ($1.1.time - $1.0.time) }
    }

    static func altitudeCurve(settings: RocketEngineSettings, performance p: RocketPerformanceResult,
                              expansionRatio eps: Double? = nil, maximumAltitudeMetres: Double = 80_000,
                              samples: Int = 81) -> [RocketAltitudePoint] {
        let base = base(settings, p)
        let n = max(2, samples)
        return (0..<n).map { k in
            let h = maximumAltitudeMetres * Double(k) / Double(n - 1)
            let pa = StandardAtmosphere.pressure(altitudeMetres: h)
            let r = evaluate(base, ambient: pa, expansionRatio: eps)
            return RocketAltitudePoint(altitudeMetres: h, ambientPressurePa: pa, thrustNewtons: r.thrustNewtons,
                                       ispSeconds: r.ispSeaLevelSeconds,
                                       separationLikely: RocketSeparation.isLikely(exitPressure: r.exitPressurePa, ambient: pa))
        }
    }

    /// Expansion ratio with pe = p∞ at the design altitude (ideal optimum).
    static func optimumExpansionRatio(settings: RocketEngineSettings, performance p: RocketPerformanceResult,
                                      designAltitudeMetres h: Double) -> Double {
        let pa = StandardAtmosphere.pressure(altitudeMetres: h)
        return min(400, RocketIdealPerformance.expansionRatio(gamma: settings.propellant.gamma,
                                                              pressureRatio: pa / p.chamberPressurePa))
    }

    static func variants(settings: RocketEngineSettings, performance p: RocketPerformanceResult,
                         expansionRatios: [Double], designAltitudeMetres: Double,
                         maximumAltitudeMetres: Double = 80_000) -> [RocketNozzleVariant] {
        let optimum = optimumExpansionRatio(settings: settings, performance: p, designAltitudeMetres: designAltitudeMetres)
        var ratios = expansionRatios.filter { $0.isFinite && $0 > 1.05 }.map { min(400, $0) }
        ratios.append(optimum)
        var seen: [Double] = []
        for eps in ratios.sorted() where !seen.contains(where: { abs($0 - eps) / eps < 0.01 }) { seen.append(eps) }
        let base = base(settings, p)
        return seen.map { eps in
            let pe = evaluate(base, ambient: 0, expansionRatio: eps).exitPressurePa
            return RocketNozzleVariant(
                expansionRatio: eps, isOptimum: abs(eps - optimum) / optimum < 0.01,
                points: altitudeCurve(settings: settings, performance: p, expansionRatio: eps,
                                      maximumAltitudeMetres: maximumAltitudeMetres),
                safeAltitudeMetres: RocketSeparation.safeAltitude(exitPressure: pe),
                exitPressurePa: pe
            )
        }
    }
}
