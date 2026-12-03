//
//  RocketValidationTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Reference cases of the Rocket module (listed in docs/VALIDATION.md).
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class RocketValidationTests: XCTestCase {
    // MARK: R1 · isentropic flow tables

    /// NACA Report 1135 (γ = 1.4): A/A* and p/p0 at M = 1.5, 2, 3. Tolerance 0.05 %.
    func testIsentropicRelationsMatchNACA1135() {
        let rows: [(mach: Double, area: Double, pressure: Double)] = [
            (1.5, 1.1762, 0.27240), (2.0, 1.6875, 0.12780), (3.0, 4.2346, 0.027224),
        ]
        for row in rows {
            XCTAssertEqual(RocketIdealPerformance.areaRatio(gamma: 1.4, mach: row.mach), row.area, accuracy: 5e-4 * row.area)
            XCTAssertEqual(RocketIdealPerformance.pressureRatio(gamma: 1.4, mach: row.mach), row.pressure, accuracy: 5e-4 * row.pressure)
            // Inverse relations used by the sizing.
            XCTAssertEqual(RocketIdealPerformance.supersonicMach(gamma: 1.4, expansionRatio: row.area), row.mach, accuracy: 5e-4 * row.mach)
            XCTAssertEqual(RocketIdealPerformance.expansionRatio(gamma: 1.4, pressureRatio: row.pressure), row.area, accuracy: 1e-3 * row.area)
        }
    }

    // MARK: R2 · ideal Isp against published theoretical performance

    /// Theoretical sea-level Isp at Pc = 68 atm (1000 psia), optimum expansion to
    /// 1 atm, from R. A. Braeunig, "Rocket Propellants" (equilibrium calculation):
    /// LOX/LH2 381 s (O/F 5.0), LOX/CH4 299 s (2.77), LOX/kerosene 289 s (2.29).
    /// Kernfield uses one frozen γ / c* per pair, so the tolerance is 4 %.
    func testIdealIspMatchesPublishedTheoreticalPerformance() {
        let cases: [(RocketPropellantPair, Double)] = [(.lo2Lh2, 381), (.lo2Lch4, 299), (.lo2Rp1, 289)]
        for (propellant, reference) in cases {
            var s = RocketEngineSettings.standard
            s.propellant = propellant
            s.chamberPressureBar = 68 * 1.01325
            s.ambientPressurePa = 101_325
            s.solveTarget = .expansionFromAltitude
            let p = RocketIdealPerformance.evaluate(settings: s)
            XCTAssertEqual(p.exitPressurePa, 101_325, accuracy: 1, "optimum expansion")
            XCTAssertEqual(p.ispSeaLevelSeconds, reference, accuracy: 0.04 * reference, "\(propellant)")
        }
    }

    // MARK: R3 · known engine

    /// RS-25 (109 % RPL): 452.3 s vacuum, 366 s sea level (NASA / L3Harris data).
    /// The ideal model has no losses, so it must lie above and within 6 %.
    func testRS25IdealIspBoundsPublishedValues() {
        var s = RocketEngineSettings.standard
        RocketReferenceEngine.rs25.apply(to: &s)
        let p = RocketIdealPerformance.evaluate(settings: s)
        for (ideal, published) in [(p.ispVacuumSeconds, 452.3), (p.ispSeaLevelSeconds, 366.0)] {
            XCTAssertGreaterThanOrEqual(ideal, published, "ideal is an upper bound")
            XCTAssertLessThanOrEqual(ideal, 1.06 * published)
        }
    }

    // MARK: R4 · shock-cell spacing of an under-expanded jet

    /// Cold under-expanded air jet (γ 1.4, Me = 2, pe/p∞ = 1.3) on the jet
    /// solver. Spacing of the first shock cells on the axis against Pack's
    /// relation Lcell = 1.306·√(Mj² − 1)·Dj. Tolerance 15 %.
    func testShockCellSpacingMatchesPack() {
        let g = 1.4, r = 287.0, t0 = 300.0, me = 2.0
        let pa = 101_325.0, pe = 1.3 * pa
        let te = t0 / (1 + (g - 1) / 2 * me * me)
        let ue = me * (g * r * te).squareRoot()
        let exitRadius = 0.01, cellsPerRadius = 8
        let h = exitRadius / Double(cellsPerRadius)
        let nx = 9 * 2 * cellsPerRadius, nr = Int(2.5 * 2 * Double(cellsPerRadius))
        let ambient = RocketJetState(rho: Float(pa / (r * 288)), u: 0, v: 0, p: Float(pa), exhaust: 0, igniter: 0)
        let solver = RocketJetEulerSolver(config: .init(nx: nx, nr: nr, cellSize: h, gamma: g,
                                                       ambient: ambient, inflowRows: cellsPerRadius))
        solver.inflow = RocketJetState(rho: Float(pe / (r * te)), u: Float(ue), v: 0, p: Float(pe), exhaust: 1, igniter: 0)
        let flowThrough = Double(nx) * h / ue
        var mean = [Double](repeating: 0, count: nx)
        var samples = 0
        while solver.time < 2.5 * flowThrough {
            XCTAssertGreaterThan(solver.step(), 0)
            if solver.time > 1.8 * flowThrough, solver.steps % 10 == 0 {
                let axis = RocketJetSimulation.axisMach(solver)
                for i in 0..<nx { mean[i] += Double(axis[i]) }
                samples += 1
            }
        }
        let averaged = mean.map { Float($0 / Double(max(1, samples))) }
        let peaks = RocketJetConvergenceMonitor.shockCellPositions(axisMach: averaged, cellSize: h, limit: 4)
        XCTAssertGreaterThanOrEqual(peaks.count, 2, "shock cells on the axis")
        guard peaks.count >= 2 else { return }
        let spacing = (peaks[min(2, peaks.count - 1)] - peaks[0]) / Double(min(2, peaks.count - 1))

        // Fully expanded state from the stagnation pressure.
        let p0 = pe * pow(1 + (g - 1) / 2 * me * me, g / (g - 1))
        let mj = (2 / (g - 1) * (pow(p0 / pa, (g - 1) / g) - 1)).squareRoot()
        let dj = 2 * exitRadius * (RocketIdealPerformance.areaRatio(gamma: g, mach: mj) / RocketIdealPerformance.areaRatio(gamma: g, mach: me)).squareRoot()
        let pack = 1.306 * (mj * mj - 1).squareRoot() * dj
        XCTAssertEqual(spacing, pack, accuracy: 0.15 * pack, "measured \(spacing) m vs Pack \(pack) m")
    }

    // MARK: R5 · open boundaries hold the ambient pressure

    /// The still air around a free jet stays at p∞ (it only drifts by the
    /// jet's entrainment, a few per cent). With zero-gradient outflow faces
    /// the air of a 4-diameter domain rose to 1.3–1.6 p∞ and squeezed the jet.
    func testAmbientAroundAJetStaysAtAmbientPressure() {
        let g = 1.4, r = 287.0, t0 = 300.0, me = 2.0
        let pa = 101_325.0, pe = 1.3 * pa
        let te = t0 / (1 + (g - 1) / 2 * me * me)
        let ue = me * (g * r * te).squareRoot()
        let cellsPerRadius = 6, h = 0.01 / Double(cellsPerRadius)
        let nx = 16 * cellsPerRadius, nr = 4 * cellsPerRadius
        let ambient = RocketJetState(rho: Float(pa / (r * 288)), u: 0, v: 0, p: Float(pa), exhaust: 0, igniter: 0)
        let solver = RocketJetEulerSolver(config: .init(nx: nx, nr: nr, cellSize: h, gamma: g,
                                                       ambient: ambient, inflowRows: cellsPerRadius))
        solver.inflow = RocketJetState(rho: Float(pe / (r * te)), u: Float(ue), v: 0, p: Float(pe), exhaust: 1, igniter: 0)
        let flowThrough = Double(nx) * h / ue
        var sum = 0.0, count = 0
        while solver.time < 12 * flowThrough {
            XCTAssertGreaterThan(solver.step(), 0)
            guard solver.time > 6 * flowThrough, solver.steps % 5 == 0 else { continue }
            solver.forEachCell { _, j, s in
                if j >= 2 * cellsPerRadius, s.exhaust < 0.01 { sum += Double(s.p); count += 1 }
            }
        }
        let mean = sum / Double(max(1, count)) / pa
        XCTAssertEqual(mean, 1, accuracy: 0.05, "mean pressure of the still air: \(mean) p∞")
    }

    // MARK: Invalid input

    func testInvalidInputsGiveClearMessages() throws {
        func errors(_ edit: (inout RocketEngineSettings) -> Void) -> [String] {
            var s = RocketEngineSettings.standard
            edit(&s)
            return RocketInputValidation.engine(s).filter(\.isError).map(\.message)
        }
        XCTAssertTrue(errors { _ in }.isEmpty, "the default design is valid")
        XCTAssertFalse(errors { $0.chamberPressureBar = 0 }.isEmpty)
        XCTAssertFalse(errors { $0.throatDiameterMillimetres = -5 }.isEmpty)
        XCTAssertFalse(errors { $0.expansionRatio = 0.8 }.isEmpty)
        XCTAssertFalse(errors { $0.expansionRatio = .nan }.isEmpty)
        XCTAssertFalse(errors { $0.chamberTemperatureKelvin = 9_000 }.isEmpty)
        XCTAssertFalse(errors { $0.solveTarget = .pcFromThrust; $0.targetThrustNewtons = 0 }.isEmpty)
        XCTAssertFalse(errors { $0.solveTarget = .expansionFromAltitude; $0.ambientPressurePa = 60e5 }.isEmpty,
                       "p∞ above the critical pressure cannot give a supersonic nozzle")
        XCTAssertTrue(errors { $0.solveTarget = .pcFromThrust; $0.chamberPressureBar = 0 }.isEmpty,
                      "Pc is an output in this mode")

        var curves = RocketFlightCurvesSettings()
        XCTAssertTrue(RocketInputValidation.curves(curves).isEmpty)
        curves.profile.burnSeconds = 0
        XCTAssertTrue(RocketInputValidation.curves(curves).contains(where: \.isError))
        curves = RocketFlightCurvesSettings()
        curves.expansionRatiosText = "abc; 0.5"
        XCTAssertTrue(RocketInputValidation.curves(curves).contains(where: \.isError))
        curves.expansionRatiosText = "8; x; 16"
        XCTAssertEqual(RocketInputValidation.curves(curves).map(\.isError), [false], "ignored entries are a warning")

        var jet = RocketJetSimulationSettings()
        XCTAssertTrue(RocketInputValidation.jet(jet).isEmpty)
        jet.automaticTiming = false
        jet.durationMilliseconds = 1
        jet.rampStartMilliseconds = 1
        XCTAssertTrue(RocketInputValidation.jet(jet).contains(where: \.isError))
        // The solver refuses instead of running a meaningless case.
        let engine = RocketEngineSettings.standard
        XCTAssertThrowsError(try RocketJetSimulation.run(
            settings: jet, engine: engine, performance: RocketIdealPerformance.evaluate(settings: engine),
            progress: { _, _ in }, isCancelled: { false }
        )) { error in
            XCTAssertEqual(error.localizedDescription, RocketInputValidation.jet(jet).first(where: \.isError)?.message)
        }
    }

    /// Summerfield warning: LOX/CH4 (γ 1.23) at 80 bar and ε 20 gives pe ≈ 0.38 bar
    /// at sea level (37 % of p∞), so the nozzle separates; ε ≈ 18.6 is the limit
    /// and ε ≈ 9.3 expands exactly to p∞.
    func testStrongOverexpansionIsAWarningWithSaferExpansionRatios() throws {
        var s = RocketEngineSettings.standard
        s.propellant = .lo2Lch4
        s.chamberPressureBar = 80
        s.expansionRatio = 20
        s.ambientPressurePa = 101_325
        s.solveTarget = .thrustFromPc
        let issue = try XCTUnwrap(RocketInputValidation.overexpansion(s))
        XCTAssertFalse(issue.isError, "a warning: the run is still allowed")
        XCTAssertTrue(RocketInputValidation.engine(s).contains(issue))
        XCTAssertTrue(issue.message.contains("18.6"), issue.message)
        XCTAssertTrue(issue.message.contains("9.3"), issue.message)

        s.expansionRatio = 12
        XCTAssertNil(RocketInputValidation.overexpansion(s), "pe above 0.4 p∞")
        s.expansionRatio = 20
        s.ambientPressurePa = 0
        XCTAssertNil(RocketInputValidation.overexpansion(s), "vacuum never separates")
    }

    // MARK: Persistence

    func testRocketStateRoundTripsThroughProjectConfiguration() throws {
        var jet = RocketJetSimulationSettings()
        jet.flowModel = .wale
        jet.resolution = .fine
        jet.convergenceTolerancePercent = 3
        var curves = RocketFlightCurvesSettings()
        curves.profile.kind = .throttleBucket
        curves.profile.throttlePercent = 62
        curves.expansionRatiosText = "8; 16; 34"
        curves.designAltitudeKilometres = 12
        XCTAssertEqual(try ProjectModuleConfiguration(jet).decode(RocketJetSimulationSettings.self), jet)
        XCTAssertEqual(try ProjectModuleConfiguration(curves).decode(RocketFlightCurvesSettings.self), curves)
        // Projects saved before these settings existed open with the defaults.
        let empty = Data("{}".utf8)
        XCTAssertEqual(try JSONDecoder().decode(RocketJetSimulationSettings.self, from: empty), RocketJetSimulationSettings())
        XCTAssertEqual(try JSONDecoder().decode(RocketFlightCurvesSettings.self, from: empty), RocketFlightCurvesSettings())
        let partial = Data(#"{"flowModel":"smagorinsky"}"#.utf8)
        XCTAssertEqual(try JSONDecoder().decode(RocketJetSimulationSettings.self, from: partial).flowModel, .smagorinsky)
    }
}
