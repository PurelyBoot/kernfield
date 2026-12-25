//
//  GearLoadCapacity.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Gear steels with typical ISO 6336-5 endurance limits (quality MQ).
enum GearMaterial: String, Codable, CaseIterable, Identifiable, Sendable {
    case caseHardened16MnCr5
    case nitrided31CrMoV9
    case throughHardened42CrMo4

    var id: String { rawValue }

    var title: String {
        switch self {
        case .caseHardened16MnCr5: return L("16MnCr5, case-hardened")
        case .nitrided31CrMoV9: return L("31CrMoV9, nitrided")
        case .throughHardened42CrMo4: return L("42CrMo4, through-hardened")
        }
    }

    /// Contact endurance limit σHlim [MPa].
    var contactLimit: Double {
        switch self {
        case .caseHardened16MnCr5: return 1500
        case .nitrided31CrMoV9: return 1250
        case .throughHardened42CrMo4: return 770
        }
    }

    /// Nominal bending endurance limit σFlim [MPa] (σFE = 2·σFlim).
    var bendingLimit: Double {
        switch self {
        case .caseHardened16MnCr5: return 430
        case .nitrided31CrMoV9: return 420
        case .throughHardened42CrMo4: return 320
        }
    }
}

/// Load inputs for the strength check; optional in the settings so projects
/// saved before the check decode unchanged.
struct GearLoadSettings: Codable, Equatable, Sendable {
    /// Torque at the input member of the first stage [N·m].
    var inputTorqueNm = 20.0
    /// Application factor KA (1.0 uniform … 1.75 heavy shocks).
    var applicationFactor = 1.25
    /// Planet load-sharing factor Kγ (unequal sharing between planets).
    var loadSharingFactor = 1.15
    var material: GearMaterial = .caseHardened16MnCr5
    /// Material of the library with own endurance limits; replaces `material`.
    var libraryMaterial: GearLibraryMaterial?
    /// Minimum safety factors (ISO 6336 recommendation for industrial gears).
    var minimumBendingSafety = 1.4
    var minimumContactSafety = 1.0

    var contactLimit: Double { libraryMaterial?.contactLimit ?? material.contactLimit }
    var bendingLimit: Double { libraryMaterial?.bendingLimit ?? material.bendingLimit }

    static let standard = GearLoadSettings()
}

/// Endurance limits [MPa] taken from the material library.
struct GearLibraryMaterial: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var contactLimit: Double
    var bendingLimit: Double

    init?(_ material: EngineeringMaterial) {
        guard let contact = material.gearContactLimitPa, let bending = material.gearBendingLimitPa, contact > 0, bending > 0 else { return nil }
        id = material.id
        name = material.name
        contactLimit = contact / 1e6
        bendingLimit = bending / 1e6
    }
}

/// Simplified ISO 6336 method B for unshifted standard gearing (x = 0,
/// hₐ* = 1): dynamic and face-load factors are 1, the combined tooth-form
/// factor follows DIN 3990 (Y_FS ≈ 3.4 + 13.2 / zₙ), steel/steel Z_E = 189.8.
/// A pre-sizing check; final designs need a full ISO 6336 calculation.
enum GearLoadCapacity {
    static let elasticityFactor = 189.8

    struct Mesh: Equatable, Sendable {
        var title: String
        var pinionTeeth: Int
        /// Teeth of the mating gear; negative for an internal gear (ring).
        var gearTeeth: Int
        var tangentialForceN: Double
        var contactRatio: Double
        var bendingStressMPa: Double
        var contactStressMPa: Double
        var bendingSafety: Double
        var contactSafety: Double
    }

    struct Stage: Equatable, Sendable {
        var meshes: [Mesh]
        var inputTorqueNm: Double
        var minimumBendingSafety: Double { meshes.map(\.bendingSafety).min() ?? .infinity }
        var minimumContactSafety: Double { meshes.map(\.contactSafety).min() ?? .infinity }
    }

    // MARK: Geometry factors

    static func transversePressureAngle(normal alphaN: Double, helix beta: Double) -> Double {
        atan(tan(alphaN) / cos(beta))
    }

    /// Transverse contact ratio εα for x = 0; `gearTeeth` < 0 is an internal gear.
    static func contactRatio(pinionTeeth z1: Int, gearTeeth z2: Int, normalModule mn: Double,
                             pressureAngle alphaN: Double, helix beta: Double = 0) -> Double {
        let alphaT = transversePressureAngle(normal: alphaN, helix: beta)
        let mt = mn / cos(beta)
        let r1 = mt * Double(z1) / 2, r2 = mt * Double(abs(z2)) / 2
        let rb1 = r1 * cos(alphaT), rb2 = r2 * cos(alphaT)
        let pitch = Double.pi * mt * cos(alphaT)
        let path1 = sqrt(max(pow(r1 + mn, 2) - rb1 * rb1, 0))
        if z2 > 0 {
            let path2 = sqrt(max(pow(r2 + mn, 2) - rb2 * rb2, 0))
            return (path1 + path2 - (r1 + r2) * sin(alphaT)) / pitch
        }
        // Internal gear: tip circle lies inside the pitch circle.
        let path2 = sqrt(max(pow(r2 - mn, 2) - rb2 * rb2, 0))
        return (path1 - path2 + (r2 - r1) * sin(alphaT)) / pitch
    }

    /// Zone factor Z_H at the pitch point (x = 0).
    static func zoneFactor(pressureAngle alphaN: Double, helix beta: Double = 0) -> Double {
        let alphaT = transversePressureAngle(normal: alphaN, helix: beta)
        let betaB = atan(tan(beta) * cos(alphaT))
        return sqrt(2 * cos(betaB) / (pow(cos(alphaT), 2) * tan(alphaT)))
    }

    /// Combined tooth-form and stress-correction factor (DIN 3990, x = 0).
    static func toothFormFactor(teeth z: Int, helix beta: Double = 0) -> Double {
        let zn = Double(abs(z)) / pow(cos(beta), 3)
        return z < 0 ? 3.4 : 3.4 + 13.2 / zn
    }

    /// Helix factor Y_β (ISO 6336-3): 1 − ε_β·β/120° with ε_β ≤ 1 and β ≤ 30°.
    /// Without the β cap, helices above 30° with ε_β < 1 got a lower, unsafe Y_β.
    static func helixFactor(overlapRatio epsBeta: Double, helixDegrees beta: Double) -> Double {
        max(1 - min(max(epsBeta, 0), 1) * min(max(beta, 0), 30) / 120, 0.75)
    }

    // MARK: Stresses

    static func mesh(
        title: String, pinionTeeth z1: Int, gearTeeth z2: Int, tangentialForce ft: Double,
        gear s: GearSizingSettings, load: GearLoadSettings
    ) -> Mesh {
        let alphaN = s.pressureAngleDegrees * .pi / 180
        let beta = s.helixAngleDegrees * .pi / 180
        let mt = s.normalModuleMM / cos(beta)
        let b = s.faceWidthMM
        let d1 = mt * Double(z1)
        let epsAlpha = contactRatio(pinionTeeth: z1, gearTeeth: z2, normalModule: s.normalModuleMM, pressureAngle: alphaN, helix: beta)
        let epsBeta = b * sin(beta) / (.pi * s.normalModuleMM)
        let yEps = 0.25 + 0.75 / max(epsAlpha, 1e-6)
        let yBeta = helixFactor(overlapRatio: epsBeta, helixDegrees: s.helixAngleDegrees)
        let zEps = epsBeta < 1
            ? sqrt(max((4 - epsAlpha) / 3 * (1 - epsBeta) + epsBeta / max(epsAlpha, 1e-6), 0))
            : sqrt(1 / max(epsAlpha, 1e-6))
        let zBeta = sqrt(cos(beta))
        let u = Double(abs(z2)) / Double(z1)
        let contactTerm = z2 > 0 ? (u + 1) / u : (u - 1) / u
        let ka = load.applicationFactor

        // Both members carry the same Ft and use the same material, so the root
        // with the larger Y_FS is critical. The `pinionTeeth` side is not always
        // the smaller gear (sun larger than planet, speed-increasing pair);
        // checking only it underestimated σF by up to ~10 %.
        let yFS = max(toothFormFactor(teeth: z1, helix: beta), toothFormFactor(teeth: z2, helix: beta))
        let sigmaF = ft / (b * s.normalModuleMM) * yFS * yEps * yBeta * ka
        let sigmaH = zoneFactor(pressureAngle: alphaN, helix: beta) * elasticityFactor * zEps * zBeta
            * sqrt(ft / (d1 * b) * contactTerm * ka)
        return Mesh(
            title: title, pinionTeeth: z1, gearTeeth: z2, tangentialForceN: ft, contactRatio: epsAlpha,
            bendingStressMPa: sigmaF, contactStressMPa: sigmaH,
            bendingSafety: 2 * load.bendingLimit / max(sigmaF, 1e-9),
            contactSafety: load.contactLimit / max(sigmaH, 1e-9)
        )
    }

    /// Torque on each member per unit input torque, from the torque balance of
    /// the Willis relation (Σ T = 0, T proportional to the coefficients).
    static func sunTorqueFactor(stage g: GearStageCandidate, kind: GearTrainKind, connection c: GearStageConnection) -> Double {
        guard let ring = g.ring else { return 1 }
        let coefficient: (PlanetMember) -> Double
        if kind == .fsCompoundFixedCarrier, let z3 = g.z3 {
            let q = -Double(g.z1 * z3) / Double(g.z2 * ring)
            coefficient = { member in
                switch member { case .sun: return q; case .ring: return -1; case .carrier: return 1 - q }
            }
        } else {
            coefficient = { member in
                switch member { case .sun: return Double(g.z1); case .ring: return Double(ring); case .carrier: return -Double(g.z1 + ring) }
            }
        }
        return abs(coefficient(.sun) / coefficient(c.input))
    }

    static func evaluate(_ train: GearTrainCandidate, gear s: GearSizingSettings, load: GearLoadSettings) -> [Stage] {
        var torque = load.inputTorqueNm
        var stages: [Stage] = []
        for (index, g) in train.stages.enumerated() {
            let connection = s.connections[min(index, s.connections.count - 1)]
            var meshes: [Mesh] = []
            if let ring = g.ring {
                let planets = Double(s.planetCount)
                let sunTorque = torque * sunTorqueFactor(stage: g, kind: s.kind, connection: connection)
                let ftSun = 2000 * sunTorque / g.d1MM / planets * load.loadSharingFactor
                meshes.append(mesh(title: L("Sun–planet"), pinionTeeth: g.z1, gearTeeth: g.z2, tangentialForce: ftSun, gear: s, load: load))
                // The planet carries the same torque into the ring mesh: F₂ = F₁ · d₂ / d₃.
                let ringPlanet = g.z3 ?? g.z2
                let ftRing = ftSun * g.d2MM / (g.d3MM ?? g.d2MM)
                meshes.append(mesh(title: L("Planet–ring"), pinionTeeth: ringPlanet, gearTeeth: -ring, tangentialForce: ftRing, gear: s, load: load))
            } else {
                let ft = 2000 * torque / g.d1MM
                meshes.append(mesh(title: L("Pinion–gear"), pinionTeeth: g.z1, gearTeeth: g.z2, tangentialForce: ft, gear: s, load: load))
            }
            stages.append(Stage(meshes: meshes, inputTorqueNm: torque))
            torque *= abs(g.ratio)
        }
        return stages
    }
}
