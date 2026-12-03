//
//  MissionPlanningModel.swift
//  Kernfield - Open Engineering Workbench
//
//  Data model and ideal ascent/transfer mechanics for multi-stage mission
//  planning. Pure Foundation on purpose: no SwiftUI, no L() — the future UI
//  layer owns all user-facing strings, and these files stay compilable and
//  testable on their own. Specification: docs/MISSION_PLANNING.md.
//

import Foundation

/// Physical constants. g0 is identical to the propulsion module's private g0
/// so that Isp values convert to exhaust velocity the same way everywhere.
enum MissionConstants {
    /// Standard gravity [m/s²].
    static let g0 = 9.80665
}

/// A central body with the properties the impulse / patched-conic model needs.
struct CelestialBody: Equatable, Codable, Sendable, Identifiable {
    var id: String
    var name: String
    /// Gravitational parameter µ = G·M [m³/s²].
    var gravitationalParameterMu: Double
    /// Equatorial radius [m].
    var equatorialRadiusMetres: Double
    /// Sidereal rotation period [s]; ≤ 0 means non-rotating.
    var siderealRotationPeriodSeconds: Double
    /// Atmospheric scale height [m]; 0 = airless.
    var atmosphereScaleHeightMetres: Double
    /// Sea-level density [kg/m³]; 0 = airless.
    var seaLevelDensityKgM3: Double

    var surfaceGravityMps2: Double {
        gravitationalParameterMu / (equatorialRadiusMetres * equatorialRadiusMetres)
    }

    /// Local gravity at an altitude above the surface [m/s²] (spherical body).
    func gravity(altitudeMetres h: Double) -> Double {
        let r = equatorialRadiusMetres + max(0, h)
        return gravitationalParameterMu / (r * r)
    }

    /// Eastward surface speed from rotation [m/s] at a given latitude [°].
    func surfaceRotationSpeed(latitudeDegrees: Double) -> Double {
        guard siderealRotationPeriodSeconds > 0 else { return 0 }
        let lat = min(90, max(-90, latitudeDegrees)) * .pi / 180
        return 2 * .pi * equatorialRadiusMetres * cos(lat) / siderealRotationPeriodSeconds
    }

    static let earth = CelestialBody(
        id: "earth", name: "Earth",
        gravitationalParameterMu: 3.986004418e14, equatorialRadiusMetres: 6_378_137.0,
        siderealRotationPeriodSeconds: 86_164.0905, atmosphereScaleHeightMetres: 8_500,
        seaLevelDensityKgM3: 1.225)
    static let moon = CelestialBody(
        id: "moon", name: "Moon",
        gravitationalParameterMu: 4.9048695e12, equatorialRadiusMetres: 1_737_400.0,
        siderealRotationPeriodSeconds: 2_360_591.6, atmosphereScaleHeightMetres: 0,
        seaLevelDensityKgM3: 0)
    static let mars = CelestialBody(
        id: "mars", name: "Mars",
        gravitationalParameterMu: 4.282837e13, equatorialRadiusMetres: 3_389_500.0,
        siderealRotationPeriodSeconds: 88_642.7, atmosphereScaleHeightMetres: 11_100,
        seaLevelDensityKgM3: 0.020)
    static let venus = CelestialBody(
        id: "venus", name: "Venus",
        gravitationalParameterMu: 3.24858599e14, equatorialRadiusMetres: 6_051_800.0,
        siderealRotationPeriodSeconds: -1.0047e7, atmosphereScaleHeightMetres: 15_900,
        seaLevelDensityKgM3: 65.0)

    static let all: [CelestialBody] = [.earth, .moon, .mars, .venus]
    static func named(_ id: String) -> CelestialBody? { all.first { $0.id == id } }
}

/// A launch site on a body: position plus the rotation assist it provides.
struct LaunchSite: Equatable, Codable, Sendable, Identifiable {
    var id: String
    var name: String
    var bodyId: String
    /// Latitude [°], −90…90.
    var latitudeDegrees: Double
    /// Longitude [°], −180…180 (provenance / map display in v1).
    var longitudeDegrees: Double
    /// Altitude above the reference radius [m].
    var altitudeMetres: Double

    func surfaceRotationSpeed(body: CelestialBody) -> Double {
        body.surfaceRotationSpeed(latitudeDegrees: latitudeDegrees)
    }

    static let kennedy = LaunchSite(id: "ksc", name: "Kennedy Space Center", bodyId: "earth",
                                    latitudeDegrees: 28.5729, longitudeDegrees: -80.6490, altitudeMetres: 3)
    static let baikonur = LaunchSite(id: "baikonur", name: "Baikonur Cosmodrome", bodyId: "earth",
                                     latitudeDegrees: 45.9650, longitudeDegrees: 63.3050, altitudeMetres: 90)
    static let kourou = LaunchSite(id: "kourou", name: "Guiana Space Centre", bodyId: "earth",
                                   latitudeDegrees: 5.2394, longitudeDegrees: -52.7682, altitudeMetres: 13)
    static let vandenberg = LaunchSite(id: "vandenberg", name: "Vandenberg SFB", bodyId: "earth",
                                       latitudeDegrees: 34.7330, longitudeDegrees: -120.5770, altitudeMetres: 110)

    static let all: [LaunchSite] = [.kennedy, .baikonur, .kourou, .vandenberg]
    static func named(_ id: String) -> LaunchSite? { all.first { $0.id == id } }
}

enum OrbitTargetKind: String, Codable, Sendable, CaseIterable {
    /// Circular orbit at the periapsis altitude.
    case circular
    /// Elliptical orbit with periapsis and apoapsis altitudes.
    case elliptical
    /// Departure from a circular parking orbit onto a hyperbola with the
    /// given C3 (interplanetary transfer or escape).
    case interplanetary
}

/// The mission goal. All altitudes are above the body's reference radius.
struct OrbitTarget: Equatable, Codable, Sendable {
    var kind: OrbitTargetKind
    /// Central body of the target orbit (the launch body for interplanetary).
    var bodyId: String
    var periapsisAltitudeMetres: Double
    /// Elliptical only: apoapsis altitude [m].
    var apoapsisAltitudeMetres: Double
    /// Interplanetary only: altitude of the circular parking orbit [m].
    var parkingOrbitAltitudeMetres: Double
    /// Interplanetary only: required C3 [m²/s²]; negative values are lunar-type transfers.
    var c3Metres2PerS2: Double
    /// Interplanetary only: destination body id (provenance / display in v1).
    var targetBodyId: String?

    func periapsisRadius(body: CelestialBody) -> Double {
        body.equatorialRadiusMetres + max(0, periapsisAltitudeMetres)
    }

    func apoapsisRadius(body: CelestialBody) -> Double {
        body.equatorialRadiusMetres + max(0, apoapsisAltitudeMetres)
    }

    /// Semi-major axis radius [m] of the target orbit.
    func semiMajorAxisRadius(body: CelestialBody) -> Double {
        switch kind {
        case .circular: return periapsisRadius(body: body)
        case .elliptical: return (periapsisRadius(body: body) + apoapsisRadius(body: body)) / 2
        case .interplanetary: return body.equatorialRadiusMetres + max(0, parkingOrbitAltitudeMetres)
        }
    }
}

/// Two-body impulse mechanics (vis-viva, Hohmann, hyperbolic departure).
enum OrbitMechanics {
    static func circularSpeed(mu: Double, radius: Double) -> Double {
        sqrt(mu / max(1, radius))
    }

    static func visViva(mu: Double, radius: Double, semiMajorAxis: Double) -> Double {
        sqrt(mu * (2 / max(1, radius) - 1 / max(1, semiMajorAxis)))
    }

    /// Two-impulse Hohmann transfer between circular orbits r1 → r2 [m].
    static func hohmannDeltaV(mu: Double, from r1: Double, to r2: Double) -> (dv1: Double, dv2: Double, total: Double) {
        let a = (r1 + r2) / 2
        let v1 = circularSpeed(mu: mu, radius: r1)
        let v2 = circularSpeed(mu: mu, radius: r2)
        let vPeri = visViva(mu: mu, radius: r1, semiMajorAxis: a)
        let vApo = visViva(mu: mu, radius: r2, semiMajorAxis: a)
        let dv1 = abs(vPeri - v1)
        let dv2 = abs(v2 - vApo)
        return (dv1, dv2, dv1 + dv2)
    }

    /// Departure burn from a circular parking orbit of radius rPark [m] onto a
    /// hyperbola with excess speed squared c3 [m²/s²]: v_peri² = c3 + 2µ/r.
    static func departureDeltaV(mu: Double, parkingRadius rPark: Double, c3: Double) -> Double {
        let vPeriSquared = c3 + 2 * mu / max(1, rPark)
        guard vPeriSquared > 0 else { return .nan }
        return sqrt(vPeriSquared) - circularSpeed(mu: mu, radius: rPark)
    }
}

/// One engine in the user's own engine library. Values are plain data so a
/// mission can be built without running the sizing model; the UI can derive
/// them from `RocketPerformanceResult` (see docs/MISSION_PLANNING.md).
struct MissionEngine: Equatable, Codable, Sendable, Identifiable {
    var id: String
    var name: String
    /// Free text, e.g. "LOX/LCH4".
    var propellant: String
    var thrustVacuumNewtons: Double
    var thrustSeaLevelNewtons: Double
    var ispVacuumSeconds: Double
    var ispSeaLevelSeconds: Double
    /// Engine hardware mass [kg], counted in the stage dry mass.
    var dryMassKg: Double
    /// Lowest throttle setting as a fraction of full thrust, 0…1 (0 = fixed).
    var minThrottleFraction: Double

    var exhaustVelocityVacuumMps: Double { ispVacuumSeconds * MissionConstants.g0 }
    var exhaustVelocitySeaLevelMps: Double { ispSeaLevelSeconds * MissionConstants.g0 }

    func massFlowKgS(thrustNewtons: Double, ispSeconds: Double) -> Double {
        thrustNewtons / (ispSeconds * MissionConstants.g0)
    }

    /// Public-data presets mirroring `RocketReferenceEngines` (estimates as noted there).
    static let rs25 = MissionEngine(
        id: "rs25", name: "RS-25 (SSME)", propellant: "LOX/LH2",
        thrustVacuumNewtons: 2_279_000, thrustSeaLevelNewtons: 1_860_000,
        ispVacuumSeconds: 452.3, ispSeaLevelSeconds: 366, dryMassKg: 3_527, minThrottleFraction: 0.65)
    static let raptor3 = MissionEngine(
        id: "raptor3", name: "Raptor 3", propellant: "LOX/LCH4",
        thrustVacuumNewtons: 2_942_000, thrustSeaLevelNewtons: 2_700_000,
        ispVacuumSeconds: 380, ispSeaLevelSeconds: 347, dryMassKg: 1_630, minThrottleFraction: 0.40)
    static let merlin1D = MissionEngine(
        id: "merlin1d", name: "Merlin 1D", propellant: "LOX/RP-1",
        thrustVacuumNewtons: 981_000, thrustSeaLevelNewtons: 845_000,
        ispVacuumSeconds: 311, ispSeaLevelSeconds: 282, dryMassKg: 470, minThrottleFraction: 0.40)

    static let library: [MissionEngine] = [.rs25, .raptor3, .merlin1D]
    static func named(_ id: String) -> MissionEngine? { library.first { $0.id == id } }
}

/// One rocket stage. `stages` in a plan are ordered bottom stage first.
struct MissionStage: Equatable, Codable, Sendable, Identifiable {
    var id: String
    var name: String
    var engine: MissionEngine
    var engineCount: Int
    var propellantMassKg: Double
    /// Structure + engine mass [kg].
    var dryMassKg: Double
    /// Reference area for the drag estimate [m²].
    var referenceAreaM2: Double
    var dragCoefficient: Double
    /// Optional measured burn time [s]; otherwise derived from propellant / mass flow.
    var burnTimeSeconds: Double?
}

/// A complete mission: vehicle (stages + payload), site, target, launch azimuth.
struct MissionPlan: Equatable, Codable, Sendable {
    var name: String
    var bodyId: String
    var launchSiteId: String
    var target: OrbitTarget
    var payloadMassKg: Double
    /// Bottom (booster) stage first.
    var stages: [MissionStage]
    /// Launch azimuth from north [°]; 90 = due east (maximum rotation assist).
    var launchAzimuthDegrees: Double = 90
    /// Seconds of vertical ascent before pitch-over; gravity loss is only
    /// integrated inside this window (documented approximation).
    var pitchOverSeconds: Double = 60
}

enum MissionIssueSeverity: String, Codable, Sendable {
    case warning, error
}

/// A validation finding. Messages are plain English literals on purpose: the
/// UI layer localizes them; this model must not touch Localizable.xcstrings.
struct MissionIssue: Equatable, Codable, Sendable {
    var severity: MissionIssueSeverity
    var message: String
}

struct MissionStageResult: Equatable, Sendable {
    var stageIndex: Int
    var initialMassKg: Double
    var finalMassKg: Double
    var thrustNewtons: Double
    /// Sea-level value for the booster stage, vacuum for upper stages.
    var exhaustVelocityMps: Double
    var burnTimeSeconds: Double
    /// Tsiolkovsky Δv of this stage [m/s].
    var deltaVMps: Double
    var gravityLossMps: Double
    var dragLossMps: Double
}

struct MissionAnalysis: Equatable, Sendable {
    /// Ideal Δv from the surface to the target, after the rotation assist [m/s].
    var idealDeltaVMps: Double
    var rotationAssistMps: Double
    var gravityLossMps: Double
    var dragLossMps: Double
    /// ideal + gravity + drag losses [m/s].
    var requiredDeltaVMps: Double
    /// Sum of the stage Tsiolkovsky Δv [m/s].
    var availableDeltaVMps: Double
    var marginMps: Double
    var stages: [MissionStageResult]
    var issues: [MissionIssue]

    var isFeasible: Bool {
        marginMps >= 0 && !issues.contains { $0.severity == .error }
    }
}

/// Analysis and validation of a `MissionPlan`. Pure functions, deterministic.
enum MissionPlanning {
    static let maxStages = 8
    /// Below this structural mass ratio (mf/m0) a stage is flagged.
    static let minStructuralRatio = 0.08
    /// Periapsis below this altitude on a body with atmosphere decays.
    static let decayWarningAltitudeMetres = 100_000.0

    /// Tsiolkovsky rocket equation.
    static func stageDeltaV(exhaustVelocityMps ve: Double, initialMassKg m0: Double, finalMassKg mf: Double) -> Double {
        guard mf > 0, m0 > mf else { return 0 }
        return ve * log(m0 / mf)
    }

    static func validate(_ plan: MissionPlan, body: CelestialBody?, site: LaunchSite?) -> [MissionIssue] {
        var issues: [MissionIssue] = []
        func error(_ m: String) { issues.append(.init(severity: .error, message: m)) }
        func warning(_ m: String) { issues.append(.init(severity: .warning, message: m)) }

        if body == nil { error("Unknown celestial body '\(plan.bodyId)'.") }
        if site == nil {
            error("Unknown launch site '\(plan.launchSiteId)'.")
        } else if let site, site.bodyId != plan.bodyId {
            error("Launch site '\(site.name)' is not on body '\(plan.bodyId)'.")
        }
        if plan.stages.isEmpty { error("Mission needs at least one stage.") }
        if plan.stages.count > maxStages { error("More than \(maxStages) stages are not supported.") }
        if plan.payloadMassKg < 0 { error("Payload mass must not be negative.") }
        if plan.launchAzimuthDegrees < 0 || plan.launchAzimuthDegrees > 360 {
            error("Launch azimuth must be within 0…360°.")
        }
        if plan.pitchOverSeconds < 0 { error("Pitch-over time must not be negative.") }
        if let site, abs(site.latitudeDegrees) > 90 {
            error("Launch site latitude must be within ±90°.")
        }

        // Mass chain for the structural-ratio check (bottom stage first).
        var upperMass = max(0, plan.payloadMassKg)
        var ratios: [Double] = []
        for stage in plan.stages.reversed() {
            let mf = stage.dryMassKg + upperMass
            let m0 = mf + stage.propellantMassKg
            if m0 > 0 { ratios.append(mf / m0) }
            upperMass = m0
        }
        ratios.reverse()

        for (i, stage) in plan.stages.enumerated() {
            let label = "Stage \(i + 1) '\(stage.name)'"
            if stage.propellantMassKg <= 0 { error("\(label): propellant mass must be positive.") }
            if stage.dryMassKg <= 0 { error("\(label): dry mass must be positive.") }
            if stage.engineCount < 1 { error("\(label): needs at least one engine.") }
            if stage.referenceAreaM2 < 0 { error("\(label): reference area must not be negative.") }
            if stage.dragCoefficient < 0 { error("\(label): drag coefficient must not be negative.") }
            if let burn = stage.burnTimeSeconds, burn <= 0 { error("\(label): burn time must be positive.") }
            let e = stage.engine
            if e.thrustVacuumNewtons <= 0 || e.thrustSeaLevelNewtons <= 0 {
                error("\(label): engine '\(e.name)' needs positive thrust (vacuum and sea level).")
            }
            if e.ispVacuumSeconds <= 0 || e.ispSeaLevelSeconds <= 0 {
                error("\(label): engine '\(e.name)' needs positive Isp (vacuum and sea level).")
            }
            if e.dryMassKg <= 0 { error("\(label): engine dry mass must be positive.") }
            if e.minThrottleFraction < 0 || e.minThrottleFraction > 1 {
                error("\(label): engine minimum throttle must be within 0…1.")
            }
            if i < ratios.count, ratios[i] < minStructuralRatio {
                warning("\(label): structural mass ratio \(String(format: "%.1f", ratios[i] * 100)) % is below \(Int(minStructuralRatio * 100)) % — check tank/structure mass.")
            }
        }

        let t = plan.target
        if body == nil || CelestialBody.named(t.bodyId) == nil {
            error("Unknown target body '\(t.bodyId)'.")
        }
        if let body, CelestialBody.named(t.bodyId)?.id == body.id {
            if t.periapsisAltitudeMetres < 0 { error("Target periapsis altitude must not be negative.") }
            if t.kind == .elliptical && t.apoapsisAltitudeMetres < t.periapsisAltitudeMetres {
                error("Target apoapsis must not be below the periapsis.")
            }
            if body.seaLevelDensityKgM3 > 0, t.kind != .interplanetary,
               t.periapsisAltitudeMetres < decayWarningAltitudeMetres {
                warning("Target periapsis is inside the atmosphere — the orbit will decay.")
            }
            if t.kind == .interplanetary {
                if t.parkingOrbitAltitudeMetres < 0 { error("Parking orbit altitude must not be negative.") }
                let rPark = body.equatorialRadiusMetres + max(0, t.parkingOrbitAltitudeMetres)
                if t.c3Metres2PerS2 + 2 * body.gravitationalParameterMu / rPark <= 0 {
                    error("C3 is below the escape limit of the parking orbit (C3 ≥ −2µ/r).")
                }
            }
        }
        return issues
    }

    /// Full analysis. `body` and `site` must resolve; unknown ids produce issues.
    static func analyze(_ plan: MissionPlan) -> MissionAnalysis {
        analyze(plan, body: CelestialBody.named(plan.bodyId), site: LaunchSite.named(plan.launchSiteId))
    }

    static func analyze(_ plan: MissionPlan, body: CelestialBody?, site: LaunchSite?) -> MissionAnalysis {
        var issues = validate(plan, body: body, site: site)
        guard let body, let site else {
            return MissionAnalysis(idealDeltaVMps: 0, rotationAssistMps: 0, gravityLossMps: 0,
                                   dragLossMps: 0, requiredDeltaVMps: 0, availableDeltaVMps: 0,
                                   marginMps: 0, stages: [], issues: issues)
        }

        // Mass chain: bottom stage carries everything above it.
        var stageMasses: [(m0: Double, mf: Double)] = []
        var upperMass = max(0, plan.payloadMassKg)
        for stage in plan.stages.reversed() {
            let mf = stage.dryMassKg + upperMass
            let m0 = mf + stage.propellantMassKg
            stageMasses.append((m0, mf))
            upperMass = m0
        }
        stageMasses.reverse()

        let assist = site.surfaceRotationSpeed(body: body)
            * sin(min(360, max(0, plan.launchAzimuthDegrees)) * .pi / 180)

        let mu = body.gravitationalParameterMu
        let t = plan.target
        let vNeeded: Double
        switch t.kind {
        case .circular, .elliptical:
            vNeeded = OrbitMechanics.visViva(mu: mu, radius: t.periapsisRadius(body: body),
                                             semiMajorAxis: t.semiMajorAxisRadius(body: body))
        case .interplanetary:
            let rPark = body.equatorialRadiusMetres + max(0, t.parkingOrbitAltitudeMetres)
            let vPark = OrbitMechanics.circularSpeed(mu: mu, radius: rPark)
            let dvDep = OrbitMechanics.departureDeltaV(mu: mu, parkingRadius: rPark, c3: t.c3Metres2PerS2)
            vNeeded = vPark + (dvDep.isNaN ? 0 : dvDep)
        }
        let ideal = max(0, vNeeded - assist)

        // Losses. Gravity loss is integrated only inside the pitch-over window,
        // consumed by the lowest stage first. Drag uses a constant characteristic
        // dynamic pressure q(0.5·v_ref) per stage: Δv_drag,i = q·Cd·A/m0,i.
        let g = body.gravity(altitudeMetres: site.altitudeMetres)
        let vRef = OrbitMechanics.circularSpeed(mu: mu, radius: t.periapsisRadius(body: body))
        let q = 0.5 * body.seaLevelDensityKgM3 * pow(0.5 * vRef, 2)
        var remainingWindow = max(0, plan.pitchOverSeconds)
        var gravityLoss = 0.0
        var dragLoss = 0.0
        var results: [MissionStageResult] = []
        var available = 0.0

        for (i, stage) in plan.stages.enumerated() {
            let (m0, mf) = stageMasses.indices.contains(i) ? stageMasses[i] : (0, 0)
            let seaLevel = i == 0
            let perEngineThrust = seaLevel ? stage.engine.thrustSeaLevelNewtons : stage.engine.thrustVacuumNewtons
            let isp = seaLevel ? stage.engine.ispSeaLevelSeconds : stage.engine.ispVacuumSeconds
            let thrust = perEngineThrust * Double(max(1, stage.engineCount))
            let ve = isp * MissionConstants.g0
            let mdot = stage.engine.massFlowKgS(thrustNewtons: perEngineThrust, ispSeconds: isp)
                * Double(max(1, stage.engineCount))
            let burn = stage.burnTimeSeconds ?? (mdot > 0 ? stage.propellantMassKg / mdot : 0)
            let dv = stageDeltaV(exhaustVelocityMps: ve, initialMassKg: m0, finalMassKg: mf)
            available += dv
            let vertical = min(max(0, burn), remainingWindow)
            remainingWindow -= vertical
            let gLoss = g * vertical
            let dLoss = m0 > 0 ? q * stage.dragCoefficient * stage.referenceAreaM2 / m0 : 0
            gravityLoss += gLoss
            dragLoss += dLoss
            results.append(MissionStageResult(
                stageIndex: i, initialMassKg: m0, finalMassKg: mf, thrustNewtons: thrust,
                exhaustVelocityMps: ve, burnTimeSeconds: burn, deltaVMps: dv,
                gravityLossMps: gLoss, dragLossMps: dLoss))
        }

        let required = ideal + gravityLoss + dragLoss
        let margin = available - required
        if margin < 0 {
            issues.append(.init(severity: .error,
                                message: "Required Δv \(String(format: "%.0f", required)) m/s exceeds available Δv \(String(format: "%.0f", available)) m/s."))
        }
        return MissionAnalysis(
            idealDeltaVMps: ideal, rotationAssistMps: assist,
            gravityLossMps: gravityLoss, dragLossMps: dragLoss,
            requiredDeltaVMps: required, availableDeltaVMps: available, marginMps: margin,
            stages: results, issues: issues)
    }
}
