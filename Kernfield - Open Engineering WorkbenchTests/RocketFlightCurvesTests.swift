//
//  RocketFlightCurvesTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class RocketFlightCurvesTests: XCTestCase {
    func testStandardAtmosphereMatchesTabulatedValues() {
        // U.S. Standard Atmosphere 1976 (geometric altitude).
        let table: [(h: Double, p: Double)] = [
            (0, 101_325), (5_000, 54_048), (11_000, 22_700), (20_000, 5_529.3),
            (32_000, 889.06), (50_000, 79.779), (80_000, 1.0524),
        ]
        for row in table {
            XCTAssertEqual(StandardAtmosphere.pressure(altitudeMetres: row.h), row.p, accuracy: 0.01 * row.p, "h = \(row.h)")
        }
        XCTAssertEqual(StandardAtmosphere.altitude(forPressure: 22_700), 11_000, accuracy: 30)
        XCTAssertEqual(StandardAtmosphere.altitude(forPressure: 200_000), 0)
    }

    func testBurnProfilesAndIntegrals() {
        var profile = RocketBurnProfile()
        profile.burnSeconds = 100
        XCTAssertEqual(profile.fraction(at: -1), 0)
        XCTAssertEqual(profile.fraction(at: 0), 0)
        XCTAssertEqual(profile.fraction(at: 50), 1, accuracy: 1e-12)
        XCTAssertEqual(profile.fraction(at: 100), 0)
        profile.kind = .throttleBucket
        profile.throttlePercent = 65
        profile.bucketStartSeconds = 40
        profile.bucketEndSeconds = 70
        XCTAssertEqual(profile.fraction(at: 55), 0.65, accuracy: 1e-9)
        XCTAssertEqual(profile.fraction(at: 20), 1, accuracy: 1e-9)
        profile.kind = .regressive
        XCTAssertEqual(profile.fraction(at: 50), 1 - 0.35 * 0.5, accuracy: 1e-9)

        // Constant burn: impulse = F·t and propellant = ṁ·t minus the ramps.
        let settings = RocketEngineSettings.standard
        let p = RocketIdealPerformance.evaluate(settings: settings)
        var constant = RocketBurnProfile()
        constant.burnSeconds = 100
        constant.startupSeconds = 0
        constant.shutdownSeconds = 0
        let points = RocketFlightCurves.timeCurve(settings: settings, performance: p, profile: constant, samples: 401)
        let interior = points.dropFirst().dropLast()
        XCTAssertTrue(interior.allSatisfy { abs($0.thrustNewtons - p.thrustNewtons) < 1e-6 * p.thrustNewtons })
        XCTAssertEqual(RocketFlightCurves.totalImpulse(points), p.thrustNewtons * 100, accuracy: 0.01 * p.thrustNewtons * 100)
        XCTAssertEqual(points.last!.propellantUsedKg, p.massFlowKgS * 100, accuracy: 0.01 * p.massFlowKgS * 100)
        // Throttling deeply at sea level drops pe below 0.4·p∞ and is flagged.
        var deep = constant
        deep.kind = .throttleBucket
        deep.throttlePercent = 20
        let throttled = RocketFlightCurves.timeCurve(settings: settings, performance: p, profile: deep)
        XCTAssertTrue(throttled.contains(where: \.separationLikely))
    }

    func testAltitudeCurveRisesTowardsVacuum() {
        let settings = RocketEngineSettings.standard
        let p = RocketIdealPerformance.evaluate(settings: settings)
        let curve = RocketFlightCurves.altitudeCurve(settings: settings, performance: p, maximumAltitudeMetres: 100_000)
        XCTAssertEqual(curve.first!.thrustNewtons, RocketFlightCurves.evaluate(RocketFlightCurves.base(settings, p), ambient: 101_325).thrustNewtons,
                       accuracy: 1e-6 * p.thrustNewtons)
        XCTAssertTrue(zip(curve, curve.dropFirst()).allSatisfy { $0.thrustNewtons <= $1.thrustNewtons + 1e-6 })
        XCTAssertEqual(curve.last!.ispSeconds, p.ispVacuumSeconds, accuracy: 0.002 * p.ispVacuumSeconds)
        // With solve mode "Pc from thrust" the curve uses the solved Pc.
        var solved = settings
        solved.solveTarget = .pcFromThrust
        let ps = RocketIdealPerformance.evaluate(settings: solved)
        let base = RocketFlightCurves.base(solved, ps)
        XCTAssertEqual(base.chamberPressureBar * 1e5, ps.chamberPressurePa, accuracy: 1e-6)
    }

    func testNozzleVariantsMarkOptimumAndSeparation() throws {
        let settings = RocketEngineSettings.standard
        let p = RocketIdealPerformance.evaluate(settings: settings)
        let variants = RocketFlightCurves.variants(settings: settings, performance: p,
                                                   expansionRatios: [5, 20, 80, 160], designAltitudeMetres: 10_000)
        let optimum = try XCTUnwrap(variants.first(where: \.isOptimum))
        // pe = p∞ at the design altitude.
        let paDesign = StandardAtmosphere.pressure(altitudeMetres: 10_000)
        XCTAssertEqual(optimum.exitPressurePa, paDesign, accuracy: 0.01 * paDesign)
        // At the design altitude no other variant beats the optimum (ideal expansion maximises thrust).
        let base = RocketFlightCurves.base(settings, p)
        let best = RocketFlightCurves.evaluate(base, ambient: paDesign, expansionRatio: optimum.expansionRatio).thrustNewtons
        for variant in variants where !variant.isOptimum {
            XCTAssertLessThanOrEqual(RocketFlightCurves.evaluate(base, ambient: paDesign, expansionRatio: variant.expansionRatio).thrustNewtons,
                                     best + 1e-6 * best, "ε \(variant.expansionRatio)")
        }
        // Large ε separate at sea level, small ε do not.
        let small = try XCTUnwrap(variants.first { $0.expansionRatio == 5 })
        let large = try XCTUnwrap(variants.first { $0.expansionRatio == 160 })
        XCTAssertEqual(small.safeAltitudeMetres, 0)
        XCTAssertGreaterThan(large.safeAltitudeMetres, 0)
        XCTAssertTrue(large.points.first!.separationLikely)
        XCTAssertFalse(large.points.last!.separationLikely)
        // Summerfield boundary: pa(safe altitude) = pe / 0.4.
        XCTAssertEqual(StandardAtmosphere.pressure(altitudeMetres: large.safeAltitudeMetres), large.exitPressurePa / 0.4,
                       accuracy: 0.001 * large.exitPressurePa / 0.4)
        XCTAssertEqual(Set(variants.map(\.expansionRatio)).count, variants.count)
    }

    func testRatioInputParsing() {
        XCTAssertEqual(RocketFlightCurvesView.parseRatios("8; 16,5 34.2\n80; x; 1"), [8, 16.5, 34.2, 80])
        XCTAssertEqual(RocketFlightCurvesView.parseRatios(RocketFlightCurvesView.defaultRatios(20)).count, 4)
    }
}
