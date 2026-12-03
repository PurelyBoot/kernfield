//
//  ThermalReferenceTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class ThermalReferenceTests: XCTestCase {
    /// Composite wall: a heated plate (50 W) behind aluminium (k = 205 W/mK,
    /// 10 mm) and insulation (k = 0.04, 20 mm), A = 0.1 m², h = 10 W/m²K
    /// outside. Series resistances: ΔT = Q · Σ R (Incropera, ch. 3).
    func testCompositeWallMatchesSeriesResistances() throws {
        let area = 0.1
        let gAluminium = 205 * area / 0.010
        let gInsulation = 0.04 * area / 0.020
        let gConvection = 10 * area
        let heater = ThermalBody(heatInputWatts: 50, ambientConductanceWK: 0)
        let inner = ThermalBody(ambientConductanceWK: 0)
        let outer = ThermalBody(ambientConductanceWK: gConvection)
        let settings = ThermalAnalysisSettings(
            mode: .steadyLumped, ambientCelsius: 20, bodies: [heater, inner, outer],
            couplings: [
                ThermalCoupling(fromBodyID: heater.id, toBodyID: inner.id, conductanceWK: gAluminium),
                ThermalCoupling(fromBodyID: inner.id, toBodyID: outer.id, conductanceWK: gInsulation),
            ],
            durationSeconds: 10, timeStepSeconds: 1
        )
        let result = try ThermalNetworkSolver.solveSteady(settings: settings)
        let expected = 20 + 50 * (1 / gAluminium + 1 / gInsulation + 1 / gConvection)
        XCTAssertEqual(try XCTUnwrap(result.temperaturesCelsius[heater.id]), expected, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(result.temperaturesCelsius[outer.id]), 20 + 50 / gConvection, accuracy: 1e-9)
    }

    /// Newton cooling T(t) = T∞ + (T₀ − T∞)·e^(−t/τ), τ = C/G; the history
    /// follows it at every sample.
    func testTransientHistoryFollowsNewtonCooling() throws {
        let body = ThermalBody(temperatureCelsius: 80, thermalCapacityJK: 10, ambientConductanceWK: 2)
        let settings = ThermalAnalysisSettings(
            mode: .transientLumped, ambientCelsius: 20, bodies: [body],
            couplings: [], durationSeconds: 20, timeStepSeconds: 0.01
        )
        let result = try ThermalNetworkSolver.solveTransient(settings: settings)
        XCTAssertGreaterThan(result.history.count, 100)
        XCTAssertLessThanOrEqual(result.history.count, 402)
        XCTAssertEqual(result.history.first?.timeSeconds, 0)
        XCTAssertEqual(result.history.last?.timeSeconds ?? 0, 20, accuracy: 1e-9)
        for sample in result.history {
            let analytic = 20 + 60 * exp(-sample.timeSeconds / 5)
            XCTAssertEqual(try XCTUnwrap(sample.temperaturesCelsius[body.id]), analytic, accuracy: 0.1)
        }
        XCTAssertEqual(result.history.last?.temperaturesCelsius[body.id], result.temperaturesCelsius[body.id])
    }
}
