//
//  RocketReferenceEngines.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Public reference data for plausibility checks of the sizing and the bell
/// length. Values marked as estimates are not published by the manufacturer.
///
/// Sources (checked 2026-10):
/// - RS-25 / SSME: throat Ø 10.3 in, exit Ø 90.7 in, nozzle length 121 in
///   (throat → exit) and ε = 77.5 (US patent 7,823,376 description; NASA
///   NTRS 19860012108). The current L3Harris spec sheet lists ε = 69 for the
///   large-throat variant. Pc 2994 psia ≈ 206 bar at 109 % RPL.
/// - Raptor 3: SpaceX quotes ≈ 350 bar chamber pressure and ≈ 2.5–2.75 MN
///   sea-level thrust (sources differ). ε ≈ 34 is the Raptor 2 sea-level
///   value; throat Ø is back-calculated from thrust (estimate).
/// - Merlin 1D: ε = 16, Pc ≈ 97 bar (unofficial), ≈ 845 kN sea level;
///   throat Ø back-calculated (estimate).
struct RocketReferenceEngine: Identifiable, Sendable {
    var id: String
    var name: String
    var cycle: RocketCycleType
    var propellant: RocketPropellantPair
    var chamberPressureBar: Double
    var throatDiameterMillimetres: Double
    var expansionRatio: Double
    var chamberTemperatureKelvin: Double
    var seaLevelThrustNewtons: Double
    /// Published throat → exit nozzle length [mm], if known.
    var publishedNozzleLengthMillimetres: Double?
    /// Published exit diameter [mm], if known.
    var publishedExitDiameterMillimetres: Double?
    var isEstimate: Bool

    static let rs25 = RocketReferenceEngine(
        id: "rs25", name: "RS-25 (SSME)", cycle: .stagedCombustion, propellant: .lo2Lh2,
        chamberPressureBar: 206.4, throatDiameterMillimetres: 261.6, expansionRatio: 77.5,
        chamberTemperatureKelvin: 3_600, seaLevelThrustNewtons: 1_860_000,
        publishedNozzleLengthMillimetres: 3_073, publishedExitDiameterMillimetres: 2_304,
        isEstimate: false
    )

    static let raptor3 = RocketReferenceEngine(
        id: "raptor3", name: "Raptor 3", cycle: .fullFlowStaged, propellant: .lo2Lch4,
        chamberPressureBar: 350, throatDiameterMillimetres: 240, expansionRatio: 34.34,
        chamberTemperatureKelvin: 3_600, seaLevelThrustNewtons: 2_700_000,
        publishedNozzleLengthMillimetres: nil, publishedExitDiameterMillimetres: nil,
        isEstimate: true
    )

    static let merlin1D = RocketReferenceEngine(
        id: "merlin1d", name: "Merlin 1D", cycle: .gasGenerator, propellant: .lo2Rp1,
        chamberPressureBar: 97, throatDiameterMillimetres: 262, expansionRatio: 16,
        chamberTemperatureKelvin: 3_600, seaLevelThrustNewtons: 845_000,
        publishedNozzleLengthMillimetres: nil, publishedExitDiameterMillimetres: nil,
        isEstimate: true
    )

    static let all: [RocketReferenceEngine] = [.rs25, .raptor3, .merlin1D]

    var sourceNote: String {
        switch id {
        case "rs25": return L("RS-25: Dt 10.3 in, De 90.7 in, nozzle length 121 in, ε 77.5 (NASA/Rocketdyne). Current spec sheet: ε 69 (large throat).")
        case "raptor3": return L("Raptor 3: Pc ≈ 350 bar and thrust per SpaceX; ε 34.34 from Raptor 2 sea level; throat Ø back-calculated from thrust. Estimates only.")
        default: return L("Merlin 1D: ε 16, Pc ≈ 97 bar (unofficial); throat Ø back-calculated from ≈ 845 kN sea-level thrust. Estimates only.")
        }
    }

    var menuTitle: String {
        isEstimate ? String(format: L("%@ (public estimates)"), name) : name
    }

    /// Applies the reference design to the settings (80 % Rao bell, sea level).
    func apply(to settings: inout RocketEngineSettings) {
        settings.cycle = cycle
        settings.propellant = propellant
        settings.chamberPressureBar = chamberPressureBar
        settings.throatDiameterMillimetres = throatDiameterMillimetres
        settings.expansionRatio = expansionRatio
        settings.chamberTemperatureKelvin = chamberTemperatureKelvin
        settings.targetThrustNewtons = seaLevelThrustNewtons
        settings.ambientPressurePa = 101_325
        settings.solveTarget = .thrustFromPc
        settings.nozzleContourKind = .parabolicBell
        settings.bellLengthFraction = 0.8
        settings.bellAnglesAutomatic = true
        settings.nozzleLengthOverrideMillimetres = 0
    }
}
