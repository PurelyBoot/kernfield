//
//  GearLoadCapacityTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class GearLoadCapacityTests: XCTestCase {
    private let alpha20 = 20.0 * .pi / 180

    /// Textbook value (Roloff/Matek, Niemann): 20/20 teeth, αn = 20°, x = 0 → εα = 1.557.
    func testContactRatioOfEqualSpurGears() {
        let eps = GearLoadCapacity.contactRatio(pinionTeeth: 20, gearTeeth: 20, normalModule: 1, pressureAngle: alpha20)
        XCTAssertEqual(eps, 1.557, accuracy: 0.002)
        // Contact ratio does not depend on the module.
        XCTAssertEqual(GearLoadCapacity.contactRatio(pinionTeeth: 20, gearTeeth: 20, normalModule: 3, pressureAngle: alpha20), eps, accuracy: 1e-9)
        // Internal meshes have a larger contact ratio than external ones.
        XCTAssertGreaterThan(GearLoadCapacity.contactRatio(pinionTeeth: 20, gearTeeth: -60, normalModule: 1, pressureAngle: alpha20), eps)
    }

    /// ISO 6336-2: Z_H = 2.495 for spur gears with αn = 20°, x = 0.
    func testZoneFactor() {
        XCTAssertEqual(GearLoadCapacity.zoneFactor(pressureAngle: alpha20), 2.495, accuracy: 0.001)
    }

    /// Without the contact-ratio factor the ISO flank stress equals Hertz line
    /// contact at the pitch point (ρ = r·sin α, E = 206 GPa, ν = 0.3).
    func testContactStressMatchesHertzAtThePitchPoint() {
        var settings = GearSizingSettings.standard
        settings.normalModuleMM = 2
        settings.faceWidthMM = 20
        settings.helixAngleDegrees = 0
        var load = GearLoadSettings.standard
        load.applicationFactor = 1
        let ft = 2000.0
        let mesh = GearLoadCapacity.mesh(title: "t", pinionTeeth: 20, gearTeeth: 40, tangentialForce: ft, gear: settings, load: load)
        let epsAlpha = mesh.contactRatio
        let zEps = sqrt((4 - epsAlpha) / 3)
        let iso = mesh.contactStressMPa / zEps

        let r1 = 20.0, r2 = 40.0
        let rho = 1 / (1 / (r1 * sin(alpha20)) + 1 / (r2 * sin(alpha20)))
        let normalForcePerWidth = ft / cos(alpha20) / 20
        let eStar = 206_000 / (2 * (1 - 0.09))
        let hertz = sqrt(normalForcePerWidth * eStar / (.pi * rho))
        XCTAssertEqual(iso, hertz, accuracy: hertz * 0.005)
    }

    /// σF = Ft / (b·mn) · Y_FS · Yε · K_A with Y_FS = 3.4 + 13.2/z (DIN 3990).
    func testRootStressAndSafety() {
        var settings = GearSizingSettings.standard
        settings.normalModuleMM = 2
        settings.faceWidthMM = 20
        settings.helixAngleDegrees = 0
        var load = GearLoadSettings.standard
        load.applicationFactor = 1.25
        let mesh = GearLoadCapacity.mesh(title: "t", pinionTeeth: 20, gearTeeth: 40, tangentialForce: 2000, gear: settings, load: load)
        let expected = 2000.0 / 40 * (3.4 + 13.2 / 20) * (0.25 + 0.75 / mesh.contactRatio) * 1.25
        XCTAssertEqual(mesh.bendingStressMPa, expected, accuracy: 1e-9)
        XCTAssertEqual(mesh.bendingSafety, 2 * 430 / expected, accuracy: 1e-9)
    }

    /// Planetary torque split: input on the sun, ring fixed → sun carries the full
    /// torque; input on the carrier → the sun carries zS/(zS+zR) of it.
    func testPlanetaryTorqueSplitFollowsWillis() {
        let stage = GearStageCandidate(z1: 20, z2: 20, z3: nil, ring: 60, ratio: 4, centerMM: 20, d1MM: 20, d2MM: 20,
                                       d3MM: nil, ringDiameterMM: 60, planetClearanceMM: 1, warnings: "")
        XCTAssertEqual(GearLoadCapacity.sunTorqueFactor(stage: stage, kind: .planetary, connection: .init(input: .sun, output: .carrier)), 1, accuracy: 1e-12)
        XCTAssertEqual(GearLoadCapacity.sunTorqueFactor(stage: stage, kind: .planetary, connection: .init(input: .carrier, output: .sun)), 0.25, accuracy: 1e-12)

        var settings = GearSizingSettings.standard
        settings.kind = .planetary
        settings.planetCount = 3
        settings.connections = [.init(input: .sun, output: .carrier)]
        var load = GearLoadSettings.standard
        load.inputTorqueNm = 30
        load.loadSharingFactor = 1
        let result = GearLoadCapacity.evaluate(.init(stages: [stage]), gear: settings, load: load)
        // Ft = 2T / d / planets = 2000·30 / 20 / 3 = 1000 N on every mesh.
        XCTAssertEqual(result[0].meshes.map(\.tangentialForceN), [1000, 1000])
    }

    /// ISO 6336-3: Y_β = 1 − ε_β·β/120° with ε_β ≤ 1 and β ≤ 30°.
    /// β = 35°, ε_β = 0.73 gives 1 − 0.73·30/120 = 0.8175 (uncapped β: 0.787).
    func testHelixFactorCapsHelixAngleAtThirtyDegrees() {
        XCTAssertEqual(GearLoadCapacity.helixFactor(overlapRatio: 0.73, helixDegrees: 35), 0.8175, accuracy: 1e-12)
        XCTAssertEqual(GearLoadCapacity.helixFactor(overlapRatio: 0.73, helixDegrees: 20), 1 - 0.73 * 20 / 120, accuracy: 1e-12)
        XCTAssertEqual(GearLoadCapacity.helixFactor(overlapRatio: 2, helixDegrees: 30), 0.75, accuracy: 1e-12)
        XCTAssertEqual(GearLoadCapacity.helixFactor(overlapRatio: 0, helixDegrees: 0), 1, accuracy: 1e-12)
    }

    /// Both members see the same Ft, so the root with the larger Y_FS governs.
    /// Sun 40 / planet 18: Y_FS(planet) = 3.4 + 13.2/18 = 4.133 vs. 3.73 for the
    /// sun — checking only the `pinionTeeth` side was ≈ 10 % non-conservative.
    func testRootStressUsesTheWeakerToothOfThePair() {
        var settings = GearSizingSettings.standard
        settings.normalModuleMM = 2
        settings.faceWidthMM = 20
        settings.helixAngleDegrees = 0
        var load = GearLoadSettings.standard
        load.applicationFactor = 1
        let sunLarger = GearLoadCapacity.mesh(title: "t", pinionTeeth: 40, gearTeeth: 18, tangentialForce: 2000, gear: settings, load: load)
        let expected = 2000.0 / 40 * (3.4 + 13.2 / 18) * (0.25 + 0.75 / sunLarger.contactRatio)
        XCTAssertEqual(sunLarger.bendingStressMPa, expected, accuracy: 1e-9)
        // Order of the members must not change the result.
        let swapped = GearLoadCapacity.mesh(title: "t", pinionTeeth: 18, gearTeeth: 40, tangentialForce: 2000, gear: settings, load: load)
        XCTAssertEqual(swapped.bendingStressMPa, sunLarger.bendingStressMPa, accuracy: 1e-9)
        XCTAssertEqual(swapped.contactStressMPa, sunLarger.contactStressMPa, accuracy: 1e-9)
        // Internal mesh: the ring (Y_FS = 3.4) is never weaker than the planet.
        let ring = GearLoadCapacity.mesh(title: "t", pinionTeeth: 20, gearTeeth: -60, tangentialForce: 2000, gear: settings, load: load)
        XCTAssertEqual(ring.bendingStressMPa, 2000.0 / 40 * (3.4 + 13.2 / 20) * (0.25 + 0.75 / ring.contactRatio), accuracy: 1e-9)
    }

    /// Units: Ft = 2000·T/d₁ with T in N·m and d in mm gives N; σ in MPa = N/mm².
    /// Doubling the module at equal torque halves Ft and the root stress drops by 4.
    func testStressesScaleWithModuleAsTheFormulasRequire() {
        var settings = GearSizingSettings.standard
        settings.helixAngleDegrees = 0
        settings.faceWidthMM = 20
        let load = GearLoadSettings.standard
        settings.normalModuleMM = 1
        let small = GearLoadCapacity.mesh(title: "t", pinionTeeth: 20, gearTeeth: 40, tangentialForce: 2000 * 10 / 20.0, gear: settings, load: load)
        settings.normalModuleMM = 2
        let large = GearLoadCapacity.mesh(title: "t", pinionTeeth: 20, gearTeeth: 40, tangentialForce: 2000 * 10 / 40.0, gear: settings, load: load)
        XCTAssertEqual(small.bendingStressMPa / large.bendingStressMPa, 4, accuracy: 1e-9)
        // σH ∝ √(Ft/d₁) → factor √(2·2) = 2.
        XCTAssertEqual(small.contactStressMPa / large.contactStressMPa, 2, accuracy: 1e-9)
    }

    func testOldProjectsDecodeWithoutLoadSettings() throws {
        var old = GearSizingSettings.standard
        old.load = nil
        let data = try JSONEncoder().encode(old)
        let decoded = try JSONDecoder().decode(GearSizingSettings.self, from: data)
        XCTAssertNil(decoded.load)
        XCTAssertEqual(decoded.loadOrStandard, .standard)
    }
}
