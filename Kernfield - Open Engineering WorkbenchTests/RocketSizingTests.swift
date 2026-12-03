import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class RocketSizingTests: XCTestCase {
    func testTargetThrustClosesWithSameNozzleEquation() {
        var s = RocketEngineSettings.standard
        s.solveTarget = .pcFromThrust
        s.targetThrustNewtons = 50_000
        s.throatDiameterMillimetres = 60
        let result = RocketIdealPerformance.evaluate(settings: s)
        XCTAssertEqual(result.thrustNewtons, 50_000, accuracy: 1)
        XCTAssertGreaterThan(result.chamberPressurePa, 0)
    }

    func testSupersonicAreaPressureClosure() {
        let s = RocketEngineSettings.standard
        let result = RocketIdealPerformance.evaluate(settings: s)
        XCTAssertEqual(RocketIdealPerformance.areaRatio(gamma: s.propellant.gamma, mach: result.exitMach),
                       result.expansionRatio, accuracy: 1e-8)
        XCTAssertEqual(RocketIdealPerformance.exitPressure(gamma: s.propellant.gamma,
                                                           pc: result.chamberPressurePa,
                                                           expansionRatio: result.expansionRatio),
                       result.exitPressurePa, accuracy: 0.01)
        XCTAssertGreaterThan(result.exitVelocityMPS, 0)
        XCTAssertGreaterThan(result.exitTemperatureKelvin, 0)
    }

    func testAmbientMatchedExpansionAndBellShape() {
        var s = RocketEngineSettings.standard
        s.solveTarget = .expansionFromAltitude
        let result = RocketIdealPerformance.evaluate(settings: s)
        XCTAssertEqual(result.exitPressurePa, s.ambientPressurePa, accuracy: 1)

        s.solveTarget = .thrustFromPc
        let short = RocketNozzleContourBuilder.build(settings: s, performance: nil, kind: .parabolicBell)
        s.bellLengthFraction = 1.1
        let long = RocketNozzleContourBuilder.build(settings: s, performance: nil, kind: .parabolicBell)
        XCTAssertGreaterThan(long.lengthMillimetres, short.lengthMillimetres)
        XCTAssertTrue(long.points.allSatisfy { $0.rMillimetres >= long.throatRadiusMillimetres - 1e-6 })
        let throatIndex = long.points.firstIndex { abs($0.rMillimetres - long.throatRadiusMillimetres) < 1e-7 }!
        let divergent = Array(long.points[throatIndex...])
        XCTAssertTrue(zip(divergent, divergent.dropFirst()).allSatisfy { $0.xMillimetres < $1.xMillimetres && $0.rMillimetres <= $1.rMillimetres + 1e-7 })
        let slopes = zip(divergent, divergent.dropFirst()).map { ($1.rMillimetres - $0.rMillimetres) / ($1.xMillimetres - $0.xMillimetres) }
        XCTAssertGreaterThan(slopes.max() ?? 0, slopes.last ?? 0)
    }

    func testPlumeAndSweepHaveExportablePhysicalUnits() {
        let s = RocketEngineSettings.standard
        let p = RocketIdealPerformance.evaluate(settings: s)
        let plume = RocketNozzleFlow2D.sketch(performance: p, settings: s)
        XCTAssertEqual(plume.samples.count, plume.columns * plume.rows)
        XCTAssertTrue(plume.samples.allSatisfy { $0.pressurePa > 0 && $0.velocityMPS >= 0 && $0.temperatureKelvin > 0 })
        XCTAssertTrue(RocketNozzleFlow2D.csv(plume).hasPrefix("x_m,r_m,pressure_pa,velocity_m_s,temperature_k"))
        let sweep = RocketParameterSweep.evaluate(settings: s, parameter: .expansionRatio, start: 5, end: 40, samples: 9)
        XCTAssertEqual(sweep.count, 9)
        XCTAssertGreaterThan(Set(sweep.map { Int($0.performance.thrustNewtons.rounded()) }).count, 1)
        XCTAssertEqual(RocketParameterSweep.csv(sweep, parameter: .expansionRatio).split(separator: "\n").count, 10)
    }

    // MARK: Bell length

    /// Test-17 showed "L≈562.6 mm" for a "10 %" bell: the fraction was silently
    /// clamped to 45 % and L also contained the chamber. The divergent length
    /// is now exactly the fraction of the 15° reference cone, and an
    /// out-of-range fraction is limited with a visible hint.
    func testBellLengthIsFractionOfFifteenDegreeCone() throws {
        var s = RocketEngineSettings.standard
        s.throatDiameterMillimetres = 100
        s.expansionRatio = 20
        let p = RocketIdealPerformance.evaluate(settings: s)
        let cone = RocketNozzleContourBuilder.referenceConeLength(throatRadius: 50, expansionRatio: 20)
        // (Rt(√ε−1) + 0.382 Rt (sec 15° − 1)) / tan 15°
        XCTAssertEqual(cone, (50 * (sqrt(20) - 1) + 0.382 * 50 * (1 / cos(Double.pi / 12) - 1)) / tan(Double.pi / 12), accuracy: 1e-9)
        var lengths: [Double] = []
        for fraction in [0.6, 0.8, 1.0] {
            s.bellLengthFraction = fraction
            let c = RocketNozzleContourBuilder.build(settings: s, performance: p, kind: .parabolicBell)
            XCTAssertEqual(c.divergentLengthMillimetres, fraction * cone, accuracy: 1e-9)
            XCTAssertEqual(c.points.last!.xMillimetres - c.throatXMillimetres, fraction * cone, accuracy: 1e-6)
            XCTAssertEqual(c.lengthFractionOfCone, fraction, accuracy: 1e-9)
            XCTAssertEqual(c.exitRadiusMillimetres, 50 * sqrt(20), accuracy: 1e-6)
            XCTAssertEqual(c.lengthMillimetres, c.chamberAndConvergentLengthMillimetres + c.divergentLengthMillimetres, accuracy: 1e-6)
            XCTAssertTrue(c.hints.isEmpty, "\(fraction): \(c.hints)")
            assertSmoothMonotonicBell(c)
            lengths.append(c.divergentLengthMillimetres)
        }
        XCTAssertEqual(lengths, lengths.sorted())
        XCTAssertEqual(lengths[1], 520.3, accuracy: 0.5, "80 % bell for Rt = 50 mm, ε = 20")

        s.bellLengthFraction = 0.1
        let limited = RocketNozzleContourBuilder.build(settings: s, performance: p, kind: .parabolicBell)
        XCTAssertEqual(limited.lengthFractionOfCone, RocketNozzleContourBuilder.fractionRange.lowerBound, accuracy: 1e-9)
        XCTAssertFalse(limited.hints.isEmpty, "a clamped fraction must be reported")
    }

    func testFixedLengthOverrideAndManualAngles() {
        var s = RocketEngineSettings.standard
        s.throatDiameterMillimetres = 100
        s.expansionRatio = 20
        s.nozzleLengthOverrideMillimetres = 400
        let c = RocketNozzleContourBuilder.build(settings: s, performance: nil, kind: .parabolicBell)
        XCTAssertEqual(c.divergentLengthMillimetres, 400, accuracy: 1e-9)
        XCTAssertEqual(c.lengthFractionOfCone, 400 / c.referenceConeLengthMillimetres, accuracy: 1e-9)
        assertSmoothMonotonicBell(c)

        s.nozzleLengthOverrideMillimetres = 0
        s.bellAnglesAutomatic = false
        s.bellStartAngleDegrees = 12 // too flat to reach Re within 80 %
        s.bellExitAngleDegrees = 5
        let corrected = RocketNozzleContourBuilder.build(settings: s, performance: nil, kind: .parabolicBell)
        XCTAssertGreaterThan(corrected.inflectionAngleDegrees, 12)
        XCTAssertFalse(corrected.hints.isEmpty)
        assertSmoothMonotonicBell(corrected)
    }

    func testRaoAngleChartInterpolation() {
        let a80 = RocketRaoAngles.angles(expansionRatio: 20, lengthFraction: 0.8)
        XCTAssertEqual(a80.inflection, 28, accuracy: 1e-9)
        XCTAssertEqual(a80.exit, 9, accuracy: 1e-9)
        let a60 = RocketRaoAngles.angles(expansionRatio: 20, lengthFraction: 0.6)
        let a100 = RocketRaoAngles.angles(expansionRatio: 20, lengthFraction: 1.0)
        XCTAssertGreaterThan(a60.inflection, a80.inflection)
        XCTAssertGreaterThan(a80.inflection, a100.inflection)
        XCTAssertGreaterThan(a60.exit, a100.exit)
        let mid = RocketRaoAngles.angles(expansionRatio: 15, lengthFraction: 0.85)
        XCTAssertTrue((23.5...28).contains(mid.inflection))
    }

    /// Comparison with public engine data (see RocketReferenceEngines.swift).
    ///
    /// | Engine      | Rt [mm] | ε     | Re model / published [mm] | L bell 80 % model / published [mm] |
    /// |-------------|---------|-------|---------------------------|------------------------------------|
    /// | RS-25       | 130.8   | 77.5  | 1151.6 / 1152 (90.7 in)   | ≈ 3054 / 3073 (121 in)             |
    /// | Raptor 3    | 120 est.| 34.34 | ≈ 703 / —                 | ≈ 1744 / — (L/De ≈ 1.24)           |
    /// | Merlin 1D   | 131 est.| 16    | 524 / —                   | ≈ 1478 / — (L/De ≈ 1.41)           |
    ///
    /// Thrust uses placeholder γ / c* tables, so only a bracket is checked.
    func testReferenceEnginesAgainstPublicData() throws {
        var s = RocketEngineSettings.standard
        RocketReferenceEngine.rs25.apply(to: &s)
        let p = RocketIdealPerformance.evaluate(settings: s)
        let rs25 = RocketNozzleContourBuilder.build(settings: s, performance: p, kind: .parabolicBell)
        XCTAssertEqual(2 * rs25.exitRadiusMillimetres, 2_304, accuracy: 0.01 * 2_304)
        XCTAssertEqual(rs25.divergentLengthMillimetres, 3_073, accuracy: 0.02 * 3_073,
                       "an 80 % Rao bell reproduces the published RS-25 nozzle length")
        XCTAssertEqual(p.thrustNewtons, RocketReferenceEngine.rs25.seaLevelThrustNewtons,
                       accuracy: 0.15 * RocketReferenceEngine.rs25.seaLevelThrustNewtons)

        for engine in [RocketReferenceEngine.raptor3, .merlin1D] {
            var e = RocketEngineSettings.standard
            engine.apply(to: &e)
            let ep = RocketIdealPerformance.evaluate(settings: e)
            let c = RocketNozzleContourBuilder.build(settings: e, performance: ep, kind: .parabolicBell)
            let lOverDe = c.divergentLengthMillimetres / (2 * c.exitRadiusMillimetres)
            XCTAssertTrue((1.0...1.6).contains(lOverDe), "\(engine.name) L/De \(lOverDe)")
            XCTAssertEqual(ep.thrustNewtons, engine.seaLevelThrustNewtons, accuracy: 0.2 * engine.seaLevelThrustNewtons,
                           "\(engine.name) thrust \(ep.thrustNewtons)")
            XCTAssertTrue(c.hints.isEmpty, "\(engine.name): \(c.hints)")
            assertSmoothMonotonicBell(c)
        }
    }

    func testNewNozzleSettingsRoundTripAndDefaultForOldProjects() throws {
        var s = RocketEngineSettings.standard
        s.bellAnglesAutomatic = false
        s.nozzleLengthOverrideMillimetres = 1234
        let decoded = try JSONDecoder().decode(RocketEngineSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded, s)
        let old = try JSONDecoder().decode(RocketEngineSettings.self, from: Data(#"{"bellLengthFraction":0.1}"#.utf8))
        XCTAssertTrue(old.bellAnglesAutomatic)
        XCTAssertEqual(old.nozzleLengthOverrideMillimetres, 0)
    }

    private func assertSmoothMonotonicBell(_ c: RocketNozzleContour, file: StaticString = #filePath, line: UInt = #line) {
        let divergent = c.points.filter { $0.xMillimetres >= c.throatXMillimetres - 1e-9 }
        for (a, b) in zip(divergent, divergent.dropFirst()) {
            XCTAssertLessThan(a.xMillimetres, b.xMillimetres, file: file, line: line)
            XCTAssertLessThanOrEqual(a.rMillimetres, b.rMillimetres + 1e-7, file: file, line: line)
        }
        XCTAssertEqual(c.points.last!.rMillimetres, c.exitRadiusMillimetres, accuracy: 1e-9, file: file, line: line)
    }
}
