//
//  RocketJetViscosityTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class RocketJetViscosityTests: XCTestCase {
    /// The inviscid path must stay bit-identical to the solver before the
    /// viscous terms were added (hashes recorded from that version).
    func testInviscidResultIsUnchanged() throws {
        let engine = RocketEngineSettings.standard
        let performance = RocketIdealPerformance.evaluate(settings: engine)
        var settings = RocketJetSimulationSettings()
        XCTAssertEqual(settings.flowModel, .inviscid, "default stays inviscid")
        settings.resolution = .coarse
        settings.automaticDomain = false
        settings.runUntilConverged = false
        settings.domainLengthExitDiameters = 4
        settings.domainRadiusExitDiameters = 2
        settings.frameCount = 3
        settings.automaticTiming = false
        settings.rampStartMilliseconds = 0.02
        settings.rampMilliseconds = 0.05
        settings.durationMilliseconds = 0.2
        let expected: [Bool: (steps: Int, hash: UInt64)] = [
            false: (230, 12_527_217_677_881_947_149),
            true: (47, 9_735_828_499_374_899_708),
        ]
        for interior in [false, true] {
            settings.simulatesEngineInterior = interior
            let result = try RocketJetSimulation.run(settings: settings, engine: engine, performance: performance,
                                                     progress: { _, _ in }, isCancelled: { false })
            let last = try XCTUnwrap(result.frames.last)
            var hash: UInt64 = 1_469_598_103_934_665_603
            for byte in last.fields + last.interiorFields { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
            XCTAssertEqual(result.steps, expected[interior]!.steps, "interior \(interior)")
            XCTAssertEqual(hash, expected[interior]!.hash, "interior \(interior)")
        }
    }

    // MARK: Planar shear layer (uniform in x, so the inviscid solution is steady)

    private let cell = 1e-5
    private let rows = 48
    private let speed: Float = 30
    private let air = RocketJetState(rho: 1.1614, u: 0, v: 0, p: 100_000, exhaust: 0, igniter: 0) // 300 K

    private var kinematicViscosity: Double {
        Double(RocketJetEulerSolver.sutherlandViscosity(300)) / Double(air.rho)
    }

    /// erf shear layer of the diffusion solution at "age" t0, centred at row 24.
    private func shearLayer(_ model: RocketJetViscosityModel, t0: Double) -> RocketJetEulerSolver {
        let solver = RocketJetEulerSolver(
            config: .init(nx: 4, nr: rows, cellSize: cell, gamma: 1.4, axisymmetric: false,
                          ambient: air, inflowRows: 0, zeroGradientTop: true, farFieldLeftBoundary: true,
                          viscosity: model, gasConstant: 287),
            initial: air
        )
        let width = 2 * (kinematicViscosity * t0).squareRoot()
        for j in 0..<rows {
            let y = (Double(j) + 0.5 - 24) * cell
            var s = air
            s.u = speed * Float(erf(y / width))
            for i in 0..<4 { solver.setConserved(i, j, s) }
        }
        return solver
    }

    private func maximumShear(_ solver: RocketJetEulerSolver) -> Double {
        (1..<rows).map { j in
            abs(Double(solver.state(1, j).u - solver.state(1, j - 1).u)) / cell
        }.max()!
    }

    private func run(_ solver: RocketJetEulerSolver, until end: Double) {
        while solver.time < end - 1e-15 {
            XCTAssertGreaterThan(solver.step(maxDt: end - solver.time), 0)
        }
    }

    func testViscosityThickensShearLayerLikeTheDiffusionSolution() {
        let t0 = 2e-5, t = 4e-5
        let inviscid = shearLayer(.inviscid, t0: t0)
        let laminar = shearLayer(.laminar, t0: t0)
        let start = maximumShear(laminar)
        run(inviscid, until: t)
        run(laminar, until: t)
        XCTAssertEqual(maximumShear(inviscid), start, accuracy: 1e-6 * start, "Euler keeps a parallel shear layer")
        // Exact: maximum shear ∝ 1/√(t0 + t).
        let expected = start * (t0 / (t0 + t)).squareRoot()
        XCTAssertEqual(maximumShear(laminar), expected, accuracy: 0.05 * expected)
        XCTAssertLessThan(maximumShear(laminar), 0.7 * start, "viscosity damps the shear layer")
    }

    func testSubgridModelsInPureShear() {
        let t0 = 2e-5, t = 2e-5
        let laminar = shearLayer(.laminar, t0: t0)
        let smagorinsky = shearLayer(.smagorinsky, t0: t0)
        let wale = shearLayer(.wale, t0: t0)
        for solver in [laminar, smagorinsky, wale] { run(solver, until: t) }
        XCTAssertLessThan(maximumShear(smagorinsky), 0.98 * maximumShear(laminar), "Smagorinsky adds subgrid dissipation")
        XCTAssertGreaterThan(smagorinsky.meanEddyViscosityRatio, 0)
        // WALE is built to vanish in pure shear: it behaves like the laminar case.
        XCTAssertEqual(maximumShear(wale), maximumShear(laminar), accuracy: 0.01 * maximumShear(laminar))
        XCTAssertLessThan(wale.meanEddyViscosityRatio, 1e-3)
    }

    func testLESJetRunStaysFinite() throws {
        let engine = RocketEngineSettings.standard
        let performance = RocketIdealPerformance.evaluate(settings: engine)
        var settings = RocketJetSimulationSettings()
        settings.resolution = .coarse
        settings.automaticDomain = false
        settings.runUntilConverged = false
        settings.domainLengthExitDiameters = 4
        settings.domainRadiusExitDiameters = 2
        settings.frameCount = 3
        settings.automaticTiming = false
        settings.rampStartMilliseconds = 0.02
        settings.rampMilliseconds = 0.05
        settings.durationMilliseconds = 0.2
        settings.flowModel = .smagorinsky
        let result = try RocketJetSimulation.run(settings: settings, engine: engine, performance: performance,
                                                 progress: { _, _ in }, isCancelled: { false })
        XCTAssertGreaterThan(result.steps, 10)
        XCTAssertTrue(result.notes.contains(RocketJetViscosityModel.smagorinsky.title))
        XCTAssertNotNil(RocketJetComposite.image(frame: result.frames.last!, result: result, mode: .schlieren, scale: 1))
        XCTAssertGreaterThan(RocketJetSimulation.exitCellReynoldsNumber(performance: performance, cellSize: 0.009,
                                                                        gamma: engine.propellant.gamma), 1e4,
                             "engine-scale cells are far above the viscous scale")
    }
}
