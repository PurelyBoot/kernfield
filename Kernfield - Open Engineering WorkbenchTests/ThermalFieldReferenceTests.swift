//
//  ThermalFieldReferenceTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  The 3D thermal reference cases (docs/VALIDATION.md) through the app
//  pipeline: STL → face picks → voxel mesh → heat-transfer job.inp, solved by
//  the independent reference solver instead of CalculiX.
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class ThermalFieldReferenceTests: XCTestCase {
    private func deck(_ problem: ThermalReferenceProblem) throws -> (FEMReferenceDeck, String) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ThermalReference-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (stl, settings) = try problem.prepare(in: folder)
        let caseURL = try ThermalFieldRunner.prepare(caseName: "reference", macRoot: folder.path, stlPath: stl.path,
                                                     settings: settings, material: problem.material)
        let text = try String(contentsOf: caseURL.appendingPathComponent("job.inp"), encoding: .utf8)
        return (try FEMReferenceDeck(inp: text), text)
    }

    private func check(_ id: String, file: StaticString = #filePath, line: UInt = #line) throws {
        let problem = try XCTUnwrap(ThermalReferenceProblem.all.first { $0.id == id })
        let value = try problem.evaluate(try FEMReferenceHexSolver.thermalResult(try deck(problem).0))
        XCTAssertLessThanOrEqual(abs(value - problem.expected) / abs(problem.expected), problem.tolerance,
                                 "\(id): \(value) \(problem.unit), expected \(problem.expected) ±\(problem.tolerance * 100) %",
                                 file: file, line: line)
    }

    func testWallWithFluxAndConvection() throws { try check("thermal.wall") }
    func testPinFinTipTemperature() throws { try check("thermal.fin") }
    func testVolumetricSourcePeakTemperature() throws { try check("thermal.source") }
    func testLumpedCubeCoolsWithTimeConstant() throws { try check("thermal.lumped") }
    func testRestrainedThermalExpansionStress() throws { try check("thermal.stress") }

    func testDeckUsesHeatElementsAndFilmFaces() throws {
        let problem = try XCTUnwrap(ThermalReferenceProblem.all.first { $0.id == "thermal.fin" })
        let (deck, text) = try deck(problem)
        XCTAssertTrue(text.contains("TYPE=DC3D8"))
        XCTAssertTrue(text.contains("*HEAT TRANSFER, STEADY STATE"))
        // Sides 4 × 100 × 10 faces + tip 10 × 10, 1 mm cells.
        XCTAssertEqual(deck.films.count, 4 * 100 * 10 + 10 * 10)
        XCTAssertEqual(deck.fixedTemperatures.count, 11 * 11)
    }

    func testTransientDeckAndCoupledDeck() throws {
        let lumped = try deck(try XCTUnwrap(ThermalReferenceProblem.all.first { $0.id == "thermal.lumped" })).1
        XCTAssertTrue(lumped.contains("*HEAT TRANSFER, DIRECT"))
        XCTAssertTrue(lumped.contains("*INITIAL CONDITIONS, TYPE=TEMPERATURE\nNall, 100"))
        let stress = try deck(try XCTUnwrap(ThermalReferenceProblem.all.first { $0.id == "thermal.stress" })).1
        XCTAssertTrue(stress.contains("*COUPLED TEMPERATURE-DISPLACEMENT, STEADY STATE"))
        XCTAssertTrue(stress.contains("*EXPANSION, ZERO=20"))
        XCTAssertTrue(stress.contains("TYPE=C3D8,"))
    }

    func testInvalidInputGivesMessages() throws {
        var problem = try XCTUnwrap(ThermalReferenceProblem.all.first { $0.id == "thermal.wall" })
        problem.conditions = [problem.conditions[0]]   // flux only: nothing fixes the level
        XCTAssertThrowsError(try deck(problem)) { error in
            XCTAssertEqual(error.localizedDescription, ThermalFieldError.noTemperatureReference.localizedDescription)
        }
        var noConductivity = try XCTUnwrap(ThermalReferenceProblem.all.first { $0.id == "thermal.wall" })
        noConductivity.material.thermalConductivityWPerMK = nil
        XCTAssertThrowsError(try deck(noConductivity)) { error in
            XCTAssertTrue(error.localizedDescription.contains(L("thermal conductivity k")), error.localizedDescription)
        }
        var stressWithoutClamp = try XCTUnwrap(ThermalReferenceProblem.all.first { $0.id == "thermal.source" })
        stressWithoutClamp.thermalStress = true
        stressWithoutClamp.material = ThermalReferenceProblem.steel
        XCTAssertThrowsError(try deck(stressWithoutClamp)) { error in
            XCTAssertEqual(error.localizedDescription, ThermalFieldError.noClamp.localizedDescription)
        }
    }

    func testTemperatureBlocksAreReadPerTime() throws {
        let frd = """
            2C                             2                                     1
         -1         1 0.00000E+00 0.00000E+00 0.00000E+00
         -1         2 1.00000E-01 0.00000E+00 0.00000E+00
         -3
          100CL  101 0.50000E+01         2                     2    1           1
         -4  NDTEMP      1    1
         -5  T           1    1    0    0
         -1         1 1.00000E+02
         -1         2 6.00000E+01
         -3
          100CL  102 0.10000E+02         2                     2    2           1
         -4  NDTEMP      1    1
         -5  T           1    1    0    0
         -1         1 9.00000E+01
         -1         2 4.00000E+01
         -3
        """
        let result = try ThermalFieldResult(frd: CalculiXFRDBlocks(text: frd), stress: nil, notes: "")
        XCTAssertEqual(result.frames.map(\.timeSeconds), [5, 10])
        XCTAssertEqual(result.final.temperatures, [90, 40])
        XCTAssertEqual(result.minimumCelsius, 40)
        XCTAssertTrue(result.csv().contains("T_10s [°C]"))
    }

    func testFieldSettingsRoundTrip() throws {
        var settings = ThermalAnalysisSettings.standard
        settings.mode = .transientField
        settings.field.volumetricHeatWattsPerCubicMetre = 1234
        settings.field.computeThermalStress = true
        let decoded = try JSONDecoder().decode(ThermalAnalysisSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded, settings)
    }
}

/// Fatigue references: Shigley, Mechanical Engineering Design (9th ed.), Example 6-2,
/// and the Goodman and Palmgren–Miner relations.
final class FEMFatigueReferenceTests: XCTestCase {
    /// 1050 HR steel, Sut = 90 kpsi, S'e = 45 kpsi, f = 0.86:
    /// S_f(10⁴) = 64.6 kpsi and N(55 kpsi) ≈ 77 500 cycles. Tolerance 1 %.
    func testShigleyExampleStressLife() {
        let kpsi = 6.894757e6
        let curve = FEMSNCurve(ultimatePa: 90 * kpsi, fatigueStrengthPa: 45 * kpsi, fatigueCycles: 1e6,
                               lowCycleFraction: 0.86, hasEnduranceLimit: true)
        XCTAssertEqual(curve.a / kpsi, 133.1, accuracy: 133.1 * 0.01)
        XCTAssertEqual(curve.b, -0.0785, accuracy: 0.0785 * 0.01)
        XCTAssertEqual(curve.strength(atCycles: 1e4) / kpsi, 64.6, accuracy: 64.6 * 0.01)
        XCTAssertEqual(curve.cycles(atAmplitude: 55 * kpsi), 77_500, accuracy: 77_500 * 0.01)
        XCTAssertEqual(curve.cycles(atAmplitude: 40 * kpsi), .infinity)
    }

    /// Goodman: 1/n = σa/Se + σm/Sut, and the equivalent amplitude σa/(1 − σm/Sut).
    func testGoodmanLine() {
        let curve = FEMSNCurve(ultimatePa: 600e6, fatigueStrengthPa: 200e6, fatigueCycles: 1e6,
                               lowCycleFraction: 0.9, hasEnduranceLimit: true)
        XCTAssertEqual(FEMFatigue.goodmanSafetyFactor(amplitude: 80e6, mean: 120e6, curve: curve), 1 / (0.4 + 0.2), accuracy: 1e-12)
        XCTAssertEqual(FEMFatigue.equivalentAmplitude(amplitude: 80e6, mean: 120e6, ultimate: 600e6, correction: .goodman), 100e6, accuracy: 1e-3)
        XCTAssertEqual(FEMFatigue.equivalentAmplitude(amplitude: 80e6, mean: -120e6, ultimate: 600e6, correction: .goodman), 80e6)
        XCTAssertEqual(FEMFatigue.equivalentAmplitude(amplitude: 80e6, mean: 300e6, ultimate: 600e6, correction: .gerber), 80e6 / 0.75, accuracy: 1e-3)
    }

    /// Miner: two blocks at half their lives each sum to D = 1.
    func testMinerSumOfTwoBlocks() {
        let curve = FEMSNCurve(ultimatePa: 600e6, fatigueStrengthPa: 200e6, fatigueCycles: 1e6,
                               lowCycleFraction: 0.9, hasEnduranceLimit: true)
        let n1 = curve.cycles(atAmplitude: 400e6), n2 = curve.cycles(atAmplitude: 300e6)
        let blocks = [FEMFatigueBlock(name: "a", amplitudeFactor: 4, meanFactor: 0, cycles: n1 / 2),
                      FEMFatigueBlock(name: "b", amplitudeFactor: 3, meanFactor: 0, cycles: n2 / 2),
                      FEMFatigueBlock(name: "c", amplitudeFactor: 1, meanFactor: 0, cycles: 1e9)]
        XCTAssertEqual(FEMFatigue.damage(stress: 100e6, blocks: blocks, curve: curve, correction: .goodman), 1, accuracy: 1e-9)
    }

    func testMaterialWithoutDataGivesAMessage() {
        let plastic = EngineeringMaterial(name: "Plastic", category: .plasticsConventional, family: "PA",
                                          densityKgM3: 1100, youngsModulusPa: 2e9, poissonsRatio: 0.4, ultimateTensileStrengthPa: 60e6)
        XCTAssertThrowsError(try FEMSNCurve(material: plastic)) { error in
            XCTAssertTrue(error.localizedDescription.contains("σ_W"), error.localizedDescription)
        }
        let steel = EngineeringMaterial(name: "Steel", category: .metals, family: "Steel", densityKgM3: 7850,
                                        youngsModulusPa: 210e9, poissonsRatio: 0.3, ultimateTensileStrengthPa: 500e6)
        let estimated = try? FEMSNCurve(material: steel)
        XCTAssertEqual(estimated?.fatigueStrengthPa ?? 0, 250e6, accuracy: 1)
        XCTAssertEqual(estimated?.isEstimated, true)
    }

    /// Al 6061-T6 catalog: N_e = 5·10⁸. The (f·Sut)²/S_e shortcut only fits N_e = 10⁶;
    /// the general a = f·Sut / (10³)^b must put S_f(10³) = f·Sut and N(S_e) = N_e.
    func testAluminiumSNCurveUsesGeneralIntercept() {
        let curve = FEMSNCurve(ultimatePa: 310e6, fatigueStrengthPa: 96.5e6, fatigueCycles: 5e8,
                               lowCycleFraction: 0.9, hasEnduranceLimit: false)
        XCTAssertEqual(curve.strength(atCycles: 1e3), 0.9 * 310e6, accuracy: 1)
        XCTAssertEqual(curve.cycles(atAmplitude: 96.5e6), 5e8, accuracy: 5e8 * 0.01)
        // Shortcut a = (f·Sut)²/S_e would put S_f(10³) ≈ 461 MPa (~65 % too high).
        let shortcut = pow(0.9 * 310e6, 2) / 96.5e6
        XCTAssertGreaterThan(abs(curve.a - shortcut) / shortcut, 0.2)
    }
}
