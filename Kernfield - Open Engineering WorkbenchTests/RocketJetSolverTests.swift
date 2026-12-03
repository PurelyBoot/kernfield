//
//  RocketJetSolverTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import AppKit
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class RocketJetSolverTests: XCTestCase {
    func testAxisymmetricStillAirStaysStill() {
        let air = RocketJetState(rho: 1.2, u: 0, v: 0, p: 101_325, exhaust: 0, igniter: 0)
        let solver = RocketJetEulerSolver(config: .init(
            nx: 16, nr: 16, cellSize: 0.01, gamma: 1.4, ambient: air, inflowRows: 0
        ))
        for _ in 0..<50 { solver.step() }
        var worst: Float = 0
        solver.forEachCell { _, _, s in
            worst = max(worst, abs(s.u), abs(s.v), abs(s.p - air.p) / air.p * 100)
        }
        XCTAssertLessThan(worst, 1e-2, "the cylindrical source term must balance the pressure flux")
    }

    func testPlanarSodShockTube() {
        let right = RocketJetState(rho: 0.125, u: 0, v: 0, p: 0.1, exhaust: 0, igniter: 0)
        let left = RocketJetState(rho: 1, u: 0, v: 0, p: 1, exhaust: 1, igniter: 0)
        let nx = 200
        let solver = RocketJetEulerSolver(
            config: .init(nx: nx, nr: 4, cellSize: 1 / Double(nx), gamma: 1.4, axisymmetric: false,
                          ambient: right, inflowRows: 0, reflectiveLeftBoundary: true, zeroGradientTop: true),
            initial: right
        )
        for j in 0..<4 {
            for i in 0..<(nx / 2) { solver.setConserved(i, j, left) }
        }
        while solver.time < 0.2 - 1e-9 {
            XCTAssertGreaterThan(solver.step(maxDt: 0.2 - solver.time), 0)
        }
        func rho(atX x: Double) -> Float { solver.state(Int(x * Double(nx)), 1).rho }
        // Exact solution at t = 0.2: plateau 0.426 left of the contact (x≈0.685),
        // 0.266 between contact and shock (x≈0.850), 0.125 ahead of the shock.
        XCTAssertEqual(rho(atX: 0.60), 0.426, accuracy: 0.03)
        XCTAssertEqual(rho(atX: 0.78), 0.266, accuracy: 0.03)
        XCTAssertEqual(rho(atX: 0.95), 0.125, accuracy: 0.005)
        XCTAssertGreaterThan(solver.state(Int(0.6 * Double(nx)), 1).exhaust, 0.95, "tracer stays left of the contact")
        XCTAssertLessThan(solver.state(Int(0.78 * Double(nx)), 1).exhaust, 0.05)
    }

    func testStartUpSchedule() {
        let timing = RocketJetTiming(igniterEnd: 1e-3, rampStart: 1e-3, rampEnd: 3e-3, end: 8e-3)
        XCTAssertEqual(timing.pressureFraction(at: 0), RocketJetTiming.initialPressureFraction)
        XCTAssertEqual(timing.pressureFraction(at: 5e-3), 1)
        XCTAssertLessThan(timing.pressureFraction(at: 1.5e-3), timing.pressureFraction(at: 2.5e-3))
        XCTAssertEqual(timing.igniterFraction(at: 0.5e-3, enabled: true), 1)
        XCTAssertEqual(timing.igniterFraction(at: 6e-3, enabled: true), 0)
        XCTAssertEqual(timing.igniterFraction(at: 0, enabled: false), 0)
    }

    func testDefaultJetUsesLongRunWithoutSeparateIgniterGas() {
        let settings = RocketJetSimulationSettings()
        let engine = RocketEngineSettings.standard
        let performance = RocketIdealPerformance.evaluate(settings: engine)
        let plan = RocketJetSimulation.plan(settings: settings, performance: performance, gamma: engine.propellant.gamma)
        let flowThrough = Double(plan.nx) * plan.cellSize / performance.exitVelocityMPS

        XCTAssertFalse(settings.simulatesIgniter)
        XCTAssertEqual(plan.timing.end, 20 * flowThrough, accuracy: 1e-9)
        XCTAssertEqual(plan.timing.igniterFraction(at: 0, enabled: settings.simulatesIgniter), 0)
        XCTAssertGreaterThan(plan.timing.end - plan.timing.rampEnd, 15 * flowThrough)
    }

    func testOpticalPaletteRespondsToFuelAndMixtureRatio() {
        func colour(_ fuel: RocketPropellantPair, _ of: Double, _ mode: RocketJetDisplayMode = .visual) -> (UInt8, UInt8, UInt8) {
            RocketJetRenderer.color(
                temperature: 0.8, exhaust: 0.5, igniter: 0, schlieren: 0.5,
                velocity: 0.5, pressure: 0.5, mode: mode,
                palette: RocketJetRenderer.visualPalette(propellant: fuel, mixtureRatio: of)
            )
        }
        let richMethane = colour(.lo2Lch4, 2.0)
        let oxygenRichMethane = colour(.lo2Lch4, 4.5)
        let kerosene = colour(.lo2Rp1, 2.6)
        let hydrogen = colour(.lo2Lh2, 6.0)

        XCTAssertGreaterThan(oxygenRichMethane.2, richMethane.2)
        XCTAssertLessThan(oxygenRichMethane.0, richMethane.0)
        XCTAssertGreaterThan(kerosene.0, kerosene.2)
        XCTAssertNotEqual(hydrogen.2, kerosene.2)
        let fuels = RocketPropellantPair.allCases.map { colour($0, 3.0) }
        XCTAssertEqual(Set(fuels.map { [$0.0, $0.1, $0.2] }).count, fuels.count)
        XCTAssertEqual(colour(.lo2Lch4, 2.0, .pressure).0, colour(.lo2Rp1, 3.0, .pressure).0)
    }

    func testAutomaticRunFillsDomainWithoutIgniterTracer() throws {
        let engine = RocketEngineSettings.standard
        let performance = RocketIdealPerformance.evaluate(settings: engine)
        var settings = RocketJetSimulationSettings()
        settings.resolution = .coarse
        settings.automaticDomain = false
        settings.simulatesEngineInterior = false
        settings.runUntilConverged = false
        settings.domainLengthExitDiameters = 3
        settings.domainRadiusExitDiameters = 1
        settings.frameCount = 20

        let result = try RocketJetSimulation.run(
            settings: settings, engine: engine, performance: performance,
            progress: { _, _ in }, isCancelled: { false }
        )
        let last = try XCTUnwrap(result.frames.last)
        let plane = result.nx * result.nr
        XCTAssertGreaterThan(last.fields[plane + result.nx * 9 / 10], 128,
                             "the developed jet should reach the downstream domain")
        XCTAssertTrue(last.fields[(2 * plane)..<(3 * plane)].allSatisfy { $0 == 0 },
                      "methane/LOX should have no separate igniter tracer by default")
    }

    func testShortJetRunProducesFramesAndImages() throws {
        var engine = RocketEngineSettings.standard
        engine.ambientPressurePa = 101_325
        let performance = RocketIdealPerformance.evaluate(settings: engine)
        var settings = RocketJetSimulationSettings()
        settings.resolution = .coarse
        settings.automaticDomain = false
        settings.simulatesEngineInterior = false
        settings.runUntilConverged = false
        settings.domainLengthExitDiameters = 6
        settings.domainRadiusExitDiameters = 2
        settings.frameCount = 8
        let automatic = RocketJetSimulation.plan(settings: settings, performance: performance, gamma: engine.propellant.gamma)
        let flowThrough = Double(automatic.nx) * automatic.cellSize / performance.exitVelocityMPS
        settings.automaticTiming = false
        settings.igniterMilliseconds = 0.5 * flowThrough * 1000
        settings.rampStartMilliseconds = 0.3 * flowThrough * 1000
        settings.rampMilliseconds = 0.6 * flowThrough * 1000
        settings.durationMilliseconds = 1.6 * flowThrough * 1000

        let result = try RocketJetSimulation.run(
            settings: settings, engine: engine, performance: performance,
            progress: { _, _ in }, isCancelled: { false }
        )
        XCTAssertGreaterThanOrEqual(result.frames.count, 8)
        XCTAssertGreaterThan(result.steps, 10)
        let last = try XCTUnwrap(result.frames.last)
        let plane = result.nx * result.nr
        // The exhaust has left the nozzle and travelled downstream along the axis.
        // The head of a hot, light jet moves well below the exit velocity.
        let exhaustOnAxis = (0..<result.nx).map { last.fields[plane + $0] }
        XCTAssertEqual(exhaustOnAxis.first, 255)
        XCTAssertGreaterThan(exhaustOnAxis[result.nx / 6], 200)
        XCTAssertEqual(exhaustOnAxis.last, 0, "ambient air ahead of the jet head")
        XCTAssertNotNil(RocketJetRenderer.image(frame: last, result: result, mode: .visual))
        XCTAssertNotNil(RocketJetRenderer.image(frame: last, result: result, mode: .schlieren))
        XCTAssertGreaterThan(result.thrust(at: last), 0)
    }

    func testCancellationStopsTheRun() {
        let engine = RocketEngineSettings.standard
        let performance = RocketIdealPerformance.evaluate(settings: engine)
        var settings = RocketJetSimulationSettings()
        settings.resolution = .coarse
        settings.automaticDomain = false
        settings.simulatesEngineInterior = false
        settings.runUntilConverged = false
        XCTAssertThrowsError(try RocketJetSimulation.run(
            settings: settings, engine: engine, performance: performance,
            progress: { _, _ in }, isCancelled: { true }
        )) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    /// Start-up transient: frames advance in time, the exhaust front travels
    /// downstream, the legend maps the quantized planes to physical units and
    /// the video frames have H.264-compatible sizes.
    func testTransientStartUpEvolvesAndExportsVideoFrames() throws {
        let engine = RocketEngineSettings.standard
        let performance = RocketIdealPerformance.evaluate(settings: engine)
        var settings = RocketJetSimulationSettings()
        settings.resolution = .coarse
        settings.automaticDomain = false
        settings.simulatesEngineInterior = false
        settings.runUntilConverged = false
        settings.domainLengthExitDiameters = 6
        settings.domainRadiusExitDiameters = 2
        settings.frameCount = 6
        let automatic = RocketJetSimulation.plan(settings: settings, performance: performance, gamma: engine.propellant.gamma)
        let flowThrough = Double(automatic.nx) * automatic.cellSize / performance.exitVelocityMPS
        settings.automaticTiming = false
        settings.igniterMilliseconds = 0.3 * flowThrough * 1000
        settings.rampStartMilliseconds = 0.2 * flowThrough * 1000
        settings.rampMilliseconds = 0.5 * flowThrough * 1000
        settings.durationMilliseconds = 1.4 * flowThrough * 1000
        let result = try RocketJetSimulation.run(
            settings: settings, engine: engine, performance: performance,
            progress: { _, _ in }, isCancelled: { false }
        )
        XCTAssertTrue(zip(result.frames, result.frames.dropFirst()).allSatisfy { $0.time < $1.time })
        let plane = result.nx * result.nr
        func exhaustCells(_ frame: RocketJetFrame) -> Int {
            frame.fields[plane..<(2 * plane)].filter { $0 > 128 }.count
        }
        let early = result.frames[1], late = try XCTUnwrap(result.frames.last)
        XCTAssertGreaterThan(exhaustCells(late), exhaustCells(early), "the jet grows during start-up")
        XCTAssertLessThan(early.pressureFraction, late.pressureFraction)
        XCTAssertTrue(result.isCurrent(for: performance, engine: engine))
        var changed = engine
        changed.expansionRatio = 30
        XCTAssertFalse(result.isCurrent(for: RocketIdealPerformance.evaluate(settings: changed), engine: changed))
        changed = engine
        changed.mixtureRatio += 0.5
        XCTAssertFalse(result.isCurrent(for: performance, engine: changed))

        let pressure = try XCTUnwrap(result.scale(for: .pressure))
        XCTAssertEqual(pressure.midpoint, result.ambientPressurePa / 1e5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(result.scale(for: .velocity)).upper, 1.2 * performance.exitVelocityMPS, accuracy: 1e-6)
        XCTAssertGreaterThan(try XCTUnwrap(result.scale(for: .temperature)).upper, performance.exitTemperatureKelvin)
        XCTAssertNil(result.scale(for: .visual))

        let image = try XCTUnwrap(RocketJetVideo.image(frame: late, result: result, mode: .velocity))
        let rep = try XCTUnwrap(image.representations.first)
        XCTAssertEqual(rep.pixelsWide % 2, 0)
        XCTAssertEqual(rep.pixelsHigh % 2, 0)
        XCTAssertGreaterThanOrEqual(rep.pixelsWide, 1000)
        XCTAssertEqual(RocketJetVideo.images(result: result, mode: .visual).count, result.frames.count)
    }

    func testLegendNumbersStayCompact() {
        let english = Locale(identifier: "en_US"), german = Locale(identifier: "de_DE")
        XCTAssertEqual(RocketFieldScale.format(3157.5, locale: english), "3158")
        XCTAssertEqual(RocketFieldScale.format(12_345.6, locale: english), "12346")
        XCTAssertEqual(RocketFieldScale.format(1.01325, locale: german), "1,01")
        XCTAssertEqual(RocketFieldScale.format(0.0633, locale: english), "0.063")
        XCTAssertEqual(RocketFieldScale.format(0, locale: english), "0")
    }

    // MARK: Plume framing and convergence

    func testPlumeEstimateFramesTheWholePlume() {
        let engine = RocketEngineSettings.standard
        let p = RocketIdealPerformance.evaluate(settings: engine)
        let g = engine.propellant.gamma
        let seaLevel = RocketPlumeEstimate.estimate(performance: p, gamma: g, ambientPressurePa: 101_325)
        let mj = seaLevel.fullyExpandedMach
        XCTAssertEqual(RocketIdealPerformance.pressureRatio(gamma: g, mach: mj), 101_325 / p.chamberPressurePa, accuracy: 1e-9)
        XCTAssertEqual(seaLevel.shockCellLengthMetres, 1.306 * sqrt(mj * mj - 1) * seaLevel.jetDiameterMetres, accuracy: 1e-12)
        XCTAssertGreaterThanOrEqual(seaLevel.supersonicLengthMetres, 4 * seaLevel.shockCellLengthMetres - 1e-12)
        // Over-expanded at sea level (pe < p∞): the fully expanded jet is narrower than the exit.
        XCTAssertLessThan(seaLevel.jetDiameterMetres, seaLevel.exitDiameterMetres)

        let altitude = RocketPlumeEstimate.estimate(performance: p, gamma: g, ambientPressurePa: 5_000)
        XCTAssertGreaterThan(altitude.supersonicLengthMetres, seaLevel.supersonicLengthMetres)
        XCTAssertGreaterThan(altitude.maximumRadiusMetres, seaLevel.maximumRadiusMetres)

        var settings = RocketJetSimulationSettings()
        settings.resolution = .medium
        for (pa, estimate) in [(101_325.0, seaLevel), (5_000.0, altitude)] {
            let plan = RocketJetSimulation.plan(settings: settings, performance: p, gamma: g, ambientPressurePa: pa)
            let length = Double(plan.nx) * plan.cellSize, radius = Double(plan.nr) * plan.cellSize
            let maxLength = RocketPlumeEstimate.lengthRangeExitDiameters.upperBound * estimate.exitDiameterMetres
            XCTAssertGreaterThanOrEqual(length, min(maxLength, 1.2 * estimate.supersonicLengthMetres), "whole plume in view at p∞ = \(pa)")
            XCTAssertGreaterThanOrEqual(radius, estimate.maximumRadiusMetres)
            XCTAssertLessThanOrEqual(plan.cellCount, Int(1.1 * Double(RocketJetResolution.medium.maximumAutomaticCells)))
            XCTAssertGreaterThanOrEqual(plan.cellsPerExitRadius, 6)
        }
        settings.automaticDomain = false
        settings.simulatesEngineInterior = false
        let manual = RocketJetSimulation.plan(settings: settings, performance: p, gamma: g)
        XCTAssertEqual(manual.domainLengthExitDiameters, settings.domainLengthExitDiameters)
        XCTAssertEqual(manual.cellsPerExitRadius, RocketJetResolution.medium.cellsPerExitRadius)
    }

    func testConvergenceMonitorUsesSlidingWindow() {
        let n = 200, cell = 0.01
        func profile(phase: Double, noise: Double = 0) -> [Float] {
            (0..<n).map { i in
                let x = Double(i) * cell
                return Float(3 + 0.4 * cos(2 * .pi * (x - phase) / 0.3) * exp(-x / 2) + noise * sin(Double(i) * 1.7 + phase * 50))
            }
        }
        let peaks = RocketJetConvergenceMonitor.shockCellPositions(axisMach: profile(phase: 0), cellSize: cell, limit: 5)
        XCTAssertEqual(peaks.count, 5)
        XCTAssertEqual(peaks[1] - peaks[0], 0.3, accuracy: 2 * cell, "peak spacing = shock-cell length")

        var steady = RocketJetConvergenceMonitor(tolerance: 0.02, cellLength: 0.3, cellSize: cell, evaluatedCells: n)
        for k in 0..<7 { steady.add(time: Double(k), axisMach: profile(phase: 0)) }
        XCTAssertNil(steady.windowedChange, "needs two full windows")
        steady.add(time: 7, axisMach: profile(phase: 0))
        XCTAssertEqual(steady.windowedChange ?? 1, 0, accuracy: 1e-9)
        XCTAssertTrue(steady.isConverged)
        XCTAssertEqual(steady.lastPeaks.count, RocketJetConvergenceMonitor.trackedShockCells)

        // Shock cells still moving downstream: not steady.
        var moving = RocketJetConvergenceMonitor(tolerance: 0.02, cellLength: 0.3, cellSize: cell, evaluatedCells: n)
        for k in 0..<10 { moving.add(time: Double(k), axisMach: profile(phase: 0.03 * Double(k))) }
        XCTAssertFalse(moving.isConverged)
        XCTAssertGreaterThan(moving.windowedChange ?? 0, 0.02)

        // Fluctuations around a fixed pattern average out over the window.
        var flickering = RocketJetConvergenceMonitor(tolerance: 0.02, cellLength: 0.3, cellSize: cell, evaluatedCells: n)
        for k in 0..<12 { flickering.add(time: Double(k), axisMach: profile(phase: 0, noise: k % 2 == 0 ? 0.05 : -0.05)) }
        XCTAssertTrue(flickering.isConverged, "\(flickering.windowedChange ?? -1)")

        // A late disturbance inside the newest window keeps the run going.
        var late = RocketJetConvergenceMonitor(tolerance: 0.02, cellLength: 0.3, cellSize: cell, evaluatedCells: n)
        for k in 0..<10 { late.add(time: Double(k), axisMach: profile(phase: 0)) }
        late.add(time: 10, axisMach: profile(phase: 0, noise: 1.0))
        late.add(time: 11, axisMach: profile(phase: 0))
        XCTAssertFalse(late.isConverged)
        XCTAssertEqual(late.history.count, 5)
    }

    func testRunStopsAtConvergenceOrMaximumTime() throws {
        let engine = RocketEngineSettings.standard
        let performance = RocketIdealPerformance.evaluate(settings: engine)
        var settings = RocketJetSimulationSettings()
        settings.resolution = .coarse
        settings.automaticDomain = false
        settings.simulatesEngineInterior = false
        settings.domainLengthExitDiameters = 6
        settings.domainRadiusExitDiameters = 2
        settings.frameCount = 10
        settings.runUntilConverged = true
        settings.maximumFlowThroughs = 5
        settings.averagingFlowThroughs = 1
        let flowThrough = RocketJetSimulation.plan(settings: settings, performance: performance, gamma: engine.propellant.gamma).flowThroughTime
        settings.automaticTiming = false
        settings.rampStartMilliseconds = 0.2 * flowThrough * 1000
        settings.rampMilliseconds = 0.5 * flowThrough * 1000
        settings.durationMilliseconds = 1.5 * flowThrough * 1000

        // Unreachable tolerance: the safety limit ends the run.
        settings.convergenceTolerancePercent = 1e-6
        let plan = RocketJetSimulation.plan(settings: settings, performance: performance, gamma: engine.propellant.gamma)
        let limited = try RocketJetSimulation.run(settings: settings, engine: engine, performance: performance,
                                                  progress: { _, _ in }, isCancelled: { false })
        let report = try XCTUnwrap(limited.convergence)
        XCTAssertEqual(report.stopReason, .maximumTime)
        XCTAssertEqual(limited.timing.end, plan.maximumTime, accuracy: 1e-9)
        XCTAssertGreaterThan(plan.maximumTime, plan.timing.rampEnd)
        XCTAssertFalse(report.history.isEmpty)
        XCTAssertTrue(report.history.allSatisfy { $0.time > plan.timing.rampEnd })
        XCTAssertLessThanOrEqual(limited.frames.count, 2 * settings.frameCount)
        XCTAssertTrue(zip(limited.frames, limited.frames.dropFirst()).allSatisfy { $0.time < $1.time })

        // Generous tolerance: stops as soon as the window is calm, before the limit.
        settings.convergenceTolerancePercent = 50
        let steady = try RocketJetSimulation.run(settings: settings, engine: engine, performance: performance,
                                                 progress: { _, _ in }, isCancelled: { false })
        let steadyReport = try XCTUnwrap(steady.convergence)
        XCTAssertEqual(steadyReport.stopReason, .converged)
        XCTAssertLessThan(steady.timing.end, plan.maximumTime)
        XCTAssertLessThan(try XCTUnwrap(steadyReport.finalChange), 0.5)

        settings.runUntilConverged = false
        let fixed = RocketJetSimulation.plan(settings: settings, performance: performance, gamma: engine.propellant.gamma)
        XCTAssertEqual(fixed.maximumTime, fixed.timing.end)
    }

    func testChamberAndNozzleAreDrawnUpstreamOfTheField() throws {
        let engine = RocketEngineSettings.standard
        let performance = RocketIdealPerformance.evaluate(settings: engine)
        var settings = RocketJetSimulationSettings()
        settings.resolution = .coarse
        settings.automaticDomain = false
        settings.simulatesEngineInterior = false
        settings.runUntilConverged = false
        settings.domainLengthExitDiameters = 6
        settings.domainRadiusExitDiameters = 2
        settings.frameCount = 4
        let flowThrough = RocketJetSimulation.plan(settings: settings, performance: performance, gamma: engine.propellant.gamma).flowThroughTime
        settings.automaticTiming = false
        settings.rampStartMilliseconds = 0.1 * flowThrough * 1000
        settings.rampMilliseconds = 0.2 * flowThrough * 1000
        settings.durationMilliseconds = 0.5 * flowThrough * 1000
        let result = try RocketJetSimulation.run(settings: settings, engine: engine, performance: performance,
                                                 progress: { _, _ in }, isCancelled: { false })
        // The wall ends at the exit plane with the exit radius of the jet inflow.
        let exit = try XCTUnwrap(result.engineWall.last)
        XCTAssertEqual(exit.x, 0, accuracy: 1e-12)
        XCTAssertEqual(exit.y, result.exitRadius, accuracy: 1e-6 * result.exitRadius)
        let contour = RocketNozzleContourBuilder.build(settings: engine, performance: performance, kind: engine.nozzleContourKind)
        XCTAssertEqual(-result.engineWall[0].x, contour.lengthMillimetres / 1000, accuracy: 1e-9)

        let engineCells = RocketJetComposite.engineCells(result)
        XCTAssertGreaterThan(Double(engineCells) * result.cellSize, contour.lengthMillimetres / 1000)
        let frame = try XCTUnwrap(result.frames.last)
        for scale in [1, 3] {
            let image = try XCTUnwrap(RocketJetComposite.image(frame: frame, result: result, mode: .visual, scale: scale))
            XCTAssertEqual(image.width, (result.nx + engineCells) * scale)
            XCTAssertEqual(image.height, 2 * result.nr * scale)
        }
        XCTAssertEqual(RocketJetComposite.aspectRatio(result), CGFloat(result.nx + engineCells) / CGFloat(2 * result.nr))

        // The video frame contains the engine strip and keeps even dimensions.
        let video = try XCTUnwrap(RocketJetVideo.image(frame: frame, result: result, mode: .schlieren))
        let rep = try XCTUnwrap(video.representations.first)
        XCTAssertEqual(rep.pixelsWide % 2, 0)
        XCTAssertGreaterThanOrEqual(rep.pixelsWide, (result.nx + engineCells) * RocketJetVideo.scale(for: result) - 1)
        XCTAssertEqual(RocketJetPlaybackView.framesPerSecond(speed: 1), 25)
        XCTAssertEqual(RocketJetPlaybackView.framesPerSecond(speed: 0.1), 3)
        XCTAssertEqual(RocketJetPlaybackView.framesPerSecond(speed: 4), 60)

        if let png = NSBitmapImageRep(cgImage: try XCTUnwrap(RocketJetComposite.image(frame: frame, result: result, mode: .visual, scale: 3)))
            .representation(using: .png, properties: [:]),
           let dir = ProcessInfo.processInfo.environment["KERNFIELD_SNAPSHOT_DIR"] {
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("engine-composite.png"))
        }
    }

    // MARK: Chamber, nozzle and outer flow

    func testEmbeddedWallKeepsStillAirStill() {
        let air = RocketJetState(rho: 1.2, u: 0, v: 0, p: 101_325, exhaust: 0, igniter: 0)
        let solver = RocketJetEulerSolver(config: .init(nx: 24, nr: 16, cellSize: 0.01, gamma: 1.4, ambient: air, inflowRows: 0))
        for i in 8..<14 { for j in 0..<6 { solver.setSolid(i, j) } }
        for _ in 0..<60 { solver.step() }
        var worst: Float = 0
        solver.forEachCell { i, j, s in
            guard solver.cellKind(i, j) == .fluid else { return }
            worst = max(worst, abs(s.u), abs(s.v), abs(s.p - air.p) / air.p * 100)
        }
        XCTAssertLessThan(worst, 1e-2, "slip walls must not create flow in still air")
    }

    /// Validation: the chamber / nozzle grid alone, started into a low back
    /// pressure, reaches the 1D isentropic exit Mach number and mass flow.
    func testNozzleGridReproducesIdealExitState() throws {
        let engine = RocketEngineSettings.standard
        let p = RocketIdealPerformance.evaluate(settings: engine)
        let g = engine.propellant.gamma
        let wall = RocketJetSimulation.engineWall(engine: engine, performance: p)
        let re = sqrt(p.exitAreaM2 / .pi)
        let plan = try XCTUnwrap(RocketEngineInteriorPlan.make(wall: wall, exitRadius: re, jetCellSize: re / 10, resolution: .coarse))
        let gasR = p.exitVelocityMPS * p.exitVelocityMPS / (p.exitMach * p.exitMach * g * p.exitTemperatureKelvin)
        let t0 = p.exitTemperatureKelvin * (1 + (g - 1) / 2 * p.exitMach * p.exitMach)
        let back = 0.5 * p.exitPressurePa
        let ambient = RocketJetState(rho: Float(back / (gasR * 300)), u: 0, v: 0, p: Float(back), exhaust: 0, igniter: 0)
        let interior = plan.makeInteriorSolver(gamma: g, ambient: ambient)
        let length = -plan.x0
        // Long enough for the chamber to fill (≈ volume·ρ0 / ṁ) and the nozzle to settle.
        while interior.time < 20 * length / p.exitVelocityMPS {
            plan.updateReservoir(interior, p0: p.chamberPressurePa, t0: t0, gasConstant: gasR, gamma: g)
            XCTAssertGreaterThan(interior.step(), 0)
        }
        let chamber = interior.state(plan.nx / 8, 0)
        XCTAssertEqual(Double(chamber.p), p.chamberPressurePa, accuracy: 0.05 * p.chamberPressurePa, "chamber filled")
        let i = plan.nx - 1
        let axis = interior.state(i, 0)
        let mach = Double((axis.u * axis.u + axis.v * axis.v).squareRoot() / (Float(g) * axis.p / axis.rho).squareRoot())
        XCTAssertEqual(mach, p.exitMach, accuracy: 0.08 * p.exitMach, "axis exit Mach vs 1D")
        var massFlow = 0.0
        for j in 0..<plan.nr where interior.cellKind(i, j) == .fluid {
            let s = interior.state(i, j)
            let r0 = Double(j) * plan.cellSize, r1 = r0 + plan.cellSize
            massFlow += Double(s.rho * s.u) * .pi * (r1 * r1 - r0 * r0)
        }
        XCTAssertEqual(massFlow, p.massFlowKgS, accuracy: 0.15 * p.massFlowKgS, "mass flow vs Pc·At/c*")
    }

    func testCoupledRunFeedsJetFromNozzleAndResolvesOuterFlow() throws {
        let engine = RocketEngineSettings.standard
        let performance = RocketIdealPerformance.evaluate(settings: engine)
        var settings = RocketJetSimulationSettings()
        settings.resolution = .coarse
        settings.automaticDomain = false
        settings.runUntilConverged = false
        settings.domainLengthExitDiameters = 6
        settings.domainRadiusExitDiameters = 2
        settings.frameCount = 6
        let plan = RocketJetSimulation.plan(settings: settings, performance: performance, gamma: engine.propellant.gamma,
                                            engine: engine)
        let interiorPlan = try XCTUnwrap(plan.interior)
        XCTAssertLessThan(interiorPlan.cellSize, plan.cellSize, "the throat needs a finer grid than the jet")
        XCTAssertGreaterThan(Double(plan.upstreamCells) * plan.cellSize, -interiorPlan.throatX, "outer flow reaches past the throat")
        settings.automaticTiming = false
        settings.rampStartMilliseconds = 0.2 * plan.flowThroughTime * 1000
        settings.rampMilliseconds = 0.3 * plan.flowThroughTime * 1000
        settings.durationMilliseconds = 1.2 * plan.flowThroughTime * 1000
        let result = try RocketJetSimulation.run(settings: settings, engine: engine, performance: performance,
                                                 progress: { _, _ in }, isCancelled: { false })
        XCTAssertNotNil(result.interior)
        let last = try XCTUnwrap(result.frames.last)
        XCTAssertEqual(last.interiorFields.count, interiorPlan.cellCount * RocketJetResult.fieldCount)
        let plane = result.nx * result.nr
        // Exhaust left the nozzle and fills the jet just downstream of the exit plane.
        XCTAssertGreaterThan(last.fields[plane + result.upstreamCells + 1], 128)
        // Upstream of the exit, outside the bell, there is still ambient air (no exhaust).
        let outsideRow = result.nr - 2
        XCTAssertLessThan(last.fields[plane + outsideRow * result.nx + 1], 30)
        // The video / view composite contains the interior image.
        XCTAssertNotNil(RocketJetRenderer.interiorImage(frame: last, result: result, mode: .temperature))
        XCTAssertNotNil(RocketJetComposite.image(frame: last, result: result, mode: .visual, scale: 2))
        if let png = NSBitmapImageRep(cgImage: try XCTUnwrap(RocketJetComposite.image(frame: last, result: result, mode: .temperature, scale: 3)))
            .representation(using: .png, properties: [:]),
           let dir = ProcessInfo.processInfo.environment["KERNFIELD_SNAPSHOT_DIR"] {
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("engine-interior.png"))
        }
    }
}
