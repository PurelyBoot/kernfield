//
//  RocketEngineSettings.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum PropulsionWorkbenchStep: Int, CaseIterable, Identifiable, Hashable {
    case cycle = 0
    case sizing = 1
    case nozzle = 2
    case results = 3
    case jet = 4

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .cycle: return L("Cycle")
        case .sizing: return L("Sizing")
        case .nozzle: return L("Nozzle / plume")
        case .results: return L("Results")
        case .jet: return L("Jet simulation")
        }
    }
}

enum RocketCycleType: String, CaseIterable, Identifiable, Codable, Sendable {
    case pressureFed
    case gasGenerator
    case stagedCombustion
    case fullFlowStaged
    case expander

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pressureFed: return L("Pressure-fed")
        case .gasGenerator: return L("Gas-generator")
        case .stagedCombustion: return L("Staged combustion")
        case .fullFlowStaged: return L("Full-flow staged")
        case .expander: return L("Expander")
        }
    }

    var blurb: String {
        switch self {
        case .pressureFed: return L("Tank pressure drives injectors; simple, limited Pc.")
        case .gasGenerator: return L("Separate GG drives turbines; exhaust dumped overboard.")
        case .stagedCombustion: return L("Preburner gas drives turbines then burns in the chamber.")
        case .fullFlowStaged: return L("Fuel-rich + oxidizer-rich preburners; all mass through chamber.")
        case .expander: return L("Regenerative heat drives the turbine (typically LH2).")
        }
    }
}

enum RocketPropellantPair: String, CaseIterable, Identifiable, Codable, Sendable {
    case lo2Lch4
    case lo2Lh2
    case lo2Rp1
    case n2o4Mmh

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lo2Lch4: return "LOX / LCH₄"
        case .lo2Lh2: return "LOX / LH₂"
        case .lo2Rp1: return "LOX / RP-1"
        case .n2o4Mmh: return "N₂O₄ / MMH"
        }
    }

    /// Rough vacuum γ for ideal nozzle sizing (placeholder).
    var gamma: Double {
        switch self {
        case .lo2Lh2: return 1.20
        case .lo2Lch4: return 1.23
        case .lo2Rp1: return 1.22
        case .n2o4Mmh: return 1.25
        }
    }

    /// Rough characteristic velocity c* [m/s] at reference Pc (placeholder table).
    var characteristicVelocity: Double {
        switch self {
        case .lo2Lh2: return 2400
        case .lo2Lch4: return 1850
        case .lo2Rp1: return 1780
        case .n2o4Mmh: return 1650
        }
    }
}

enum RocketSolveTarget: String, CaseIterable, Identifiable, Codable, Sendable {
    case thrustFromPc
    case pcFromThrust
    case expansionFromAltitude

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thrustFromPc: return L("Thrust from Pc + Ae/At")
        case .pcFromThrust: return L("Pc from target thrust")
        case .expansionFromAltitude: return L("ε from ambient pressure")
        }
    }
}

struct RocketEngineSettings: Equatable, Codable, Sendable {
    var cycle: RocketCycleType
    var propellant: RocketPropellantPair
    var chamberPressureBar: Double
    var throatDiameterMillimetres: Double
    var expansionRatio: Double
    var mixtureRatio: Double
    var targetThrustNewtons: Double
    var ambientPressurePa: Double
    var solveTarget: RocketSolveTarget
    /// When true, build a coarse 2D axisymmetric plume sketch (shock placeholders).
    var enablePlumeSketch2D: Bool
    /// Meridional wall family used for CAD / CSV export after sizing.
    var nozzleContourKind: RocketNozzleContourKind
    /// Temperature scale for the illustrative plume; γ and c* remain fixed inputs.
    var chamberTemperatureKelvin: Double
    var bellLengthFraction: Double
    var bellStartAngleDegrees: Double
    var bellExitAngleDegrees: Double
    /// When true, inflection/exit angles follow the approximate Rao charts for ε and length.
    var bellAnglesAutomatic: Bool
    /// Direct throat→exit length of the divergent bell [mm]; 0 = use `bellLengthFraction`.
    var nozzleLengthOverrideMillimetres: Double

    static let standard = RocketEngineSettings(
        cycle: .gasGenerator,
        propellant: .lo2Lch4,
        chamberPressureBar: 80,
        throatDiameterMillimetres: 40,
        expansionRatio: 20,
        mixtureRatio: 3.5,
        targetThrustNewtons: 50_000,
        ambientPressurePa: 101_325,
        solveTarget: .thrustFromPc,
        enablePlumeSketch2D: true,
        nozzleContourKind: .parabolicBell
    )

    var chamberPressurePa: Double { chamberPressureBar * 1e5 }

    var throatAreaM2: Double {
        let d = throatDiameterMillimetres / 1000
        return .pi * d * d / 4
    }

    var exitAreaM2: Double { throatAreaM2 * max(expansionRatio, 1) }

    enum CodingKeys: String, CodingKey {
        case cycle, propellant, chamberPressureBar, throatDiameterMillimetres
        case expansionRatio, mixtureRatio, targetThrustNewtons, ambientPressurePa
        case solveTarget, enablePlumeSketch2D, nozzleContourKind
        case chamberTemperatureKelvin, bellLengthFraction, bellStartAngleDegrees, bellExitAngleDegrees
        case bellAnglesAutomatic, nozzleLengthOverrideMillimetres
    }

    init(
        cycle: RocketCycleType,
        propellant: RocketPropellantPair,
        chamberPressureBar: Double,
        throatDiameterMillimetres: Double,
        expansionRatio: Double,
        mixtureRatio: Double,
        targetThrustNewtons: Double,
        ambientPressurePa: Double,
        solveTarget: RocketSolveTarget,
        enablePlumeSketch2D: Bool,
        nozzleContourKind: RocketNozzleContourKind = .parabolicBell,
        chamberTemperatureKelvin: Double = 3_400,
        bellLengthFraction: Double = 0.8,
        bellStartAngleDegrees: Double = 30,
        bellExitAngleDegrees: Double = 7.5,
        bellAnglesAutomatic: Bool = true,
        nozzleLengthOverrideMillimetres: Double = 0
    ) {
        self.cycle = cycle
        self.propellant = propellant
        self.chamberPressureBar = chamberPressureBar
        self.throatDiameterMillimetres = throatDiameterMillimetres
        self.expansionRatio = expansionRatio
        self.mixtureRatio = mixtureRatio
        self.targetThrustNewtons = targetThrustNewtons
        self.ambientPressurePa = ambientPressurePa
        self.solveTarget = solveTarget
        self.enablePlumeSketch2D = enablePlumeSketch2D
        self.nozzleContourKind = nozzleContourKind
        self.chamberTemperatureKelvin = chamberTemperatureKelvin
        self.bellLengthFraction = bellLengthFraction
        self.bellStartAngleDegrees = bellStartAngleDegrees
        self.bellExitAngleDegrees = bellExitAngleDegrees
        self.bellAnglesAutomatic = bellAnglesAutomatic
        self.nozzleLengthOverrideMillimetres = nozzleLengthOverrideMillimetres
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cycle = try c.decodeIfPresent(RocketCycleType.self, forKey: .cycle) ?? .gasGenerator
        propellant = try c.decodeIfPresent(RocketPropellantPair.self, forKey: .propellant) ?? .lo2Lch4
        chamberPressureBar = try c.decodeIfPresent(Double.self, forKey: .chamberPressureBar) ?? 80
        throatDiameterMillimetres = try c.decodeIfPresent(Double.self, forKey: .throatDiameterMillimetres) ?? 40
        expansionRatio = try c.decodeIfPresent(Double.self, forKey: .expansionRatio) ?? 20
        mixtureRatio = try c.decodeIfPresent(Double.self, forKey: .mixtureRatio) ?? 3.5
        targetThrustNewtons = try c.decodeIfPresent(Double.self, forKey: .targetThrustNewtons) ?? 50_000
        ambientPressurePa = try c.decodeIfPresent(Double.self, forKey: .ambientPressurePa) ?? 101_325
        solveTarget = try c.decodeIfPresent(RocketSolveTarget.self, forKey: .solveTarget) ?? .thrustFromPc
        enablePlumeSketch2D = try c.decodeIfPresent(Bool.self, forKey: .enablePlumeSketch2D) ?? true
        nozzleContourKind = try c.decodeIfPresent(RocketNozzleContourKind.self, forKey: .nozzleContourKind) ?? .parabolicBell
        chamberTemperatureKelvin = try c.decodeIfPresent(Double.self, forKey: .chamberTemperatureKelvin) ?? 3_400
        bellLengthFraction = try c.decodeIfPresent(Double.self, forKey: .bellLengthFraction) ?? 0.8
        bellStartAngleDegrees = try c.decodeIfPresent(Double.self, forKey: .bellStartAngleDegrees) ?? 30
        bellExitAngleDegrees = try c.decodeIfPresent(Double.self, forKey: .bellExitAngleDegrees) ?? 7.5
        bellAnglesAutomatic = try c.decodeIfPresent(Bool.self, forKey: .bellAnglesAutomatic) ?? true
        nozzleLengthOverrideMillimetres = try c.decodeIfPresent(Double.self, forKey: .nozzleLengthOverrideMillimetres) ?? 0
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(cycle, forKey: .cycle)
        try c.encode(propellant, forKey: .propellant)
        try c.encode(chamberPressureBar, forKey: .chamberPressureBar)
        try c.encode(throatDiameterMillimetres, forKey: .throatDiameterMillimetres)
        try c.encode(expansionRatio, forKey: .expansionRatio)
        try c.encode(mixtureRatio, forKey: .mixtureRatio)
        try c.encode(targetThrustNewtons, forKey: .targetThrustNewtons)
        try c.encode(ambientPressurePa, forKey: .ambientPressurePa)
        try c.encode(solveTarget, forKey: .solveTarget)
        try c.encode(enablePlumeSketch2D, forKey: .enablePlumeSketch2D)
        try c.encode(nozzleContourKind, forKey: .nozzleContourKind)
        try c.encode(chamberTemperatureKelvin, forKey: .chamberTemperatureKelvin)
        try c.encode(bellLengthFraction, forKey: .bellLengthFraction)
        try c.encode(bellStartAngleDegrees, forKey: .bellStartAngleDegrees)
        try c.encode(bellExitAngleDegrees, forKey: .bellExitAngleDegrees)
        try c.encode(bellAnglesAutomatic, forKey: .bellAnglesAutomatic)
        try c.encode(nozzleLengthOverrideMillimetres, forKey: .nozzleLengthOverrideMillimetres)
    }
}
