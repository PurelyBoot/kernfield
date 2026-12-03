//
//  RocketJetSimulation.swift
//  Kernfield - Open Engineering Workbench
//

import CoreGraphics
import Foundation

enum RocketJetResolution: String, CaseIterable, Identifiable, Codable, Sendable {
    case coarse, medium, fine

    var id: String { rawValue }

    /// Cells across the nozzle exit radius.
    var cellsPerExitRadius: Int {
        switch self {
        case .coarse: return 10
        case .medium: return 16
        case .fine: return 24
        }
    }

    var title: String {
        switch self {
        case .coarse: return L("Coarse (fast)")
        case .medium: return L("Medium")
        case .fine: return L("Fine (slow)")
        }
    }
}

struct RocketJetSimulationSettings: Equatable, Codable, Sendable {
    var resolution: RocketJetResolution = .medium
    var domainLengthExitDiameters: Double = 16
    var domainRadiusExitDiameters: Double = 4
    /// Optional separate igniter-fluid tracer; the main flow needs none.
    var simulatesIgniter: Bool = false
    /// Derive the start-up timing from the flow-through time.
    var automaticTiming: Bool = true
    var igniterMilliseconds: Double = 2
    var rampStartMilliseconds: Double = 1
    var rampMilliseconds: Double = 3
    var durationMilliseconds: Double = 40
    var frameCount: Int = 240
    var ambientTemperatureKelvin: Double = 288
    /// Size the domain from the estimated plume length (whole plume in view).
    var automaticDomain: Bool = true
    /// Solve chamber and nozzle on their own grid and the outer flow along the bell.
    var simulatesEngineInterior: Bool = true
    /// Inviscid (default), laminar Navier–Stokes or LES subgrid model.
    var flowModel: RocketJetViscosityModel = .inviscid
    /// Keep solving until the shock cells on the axis are steady.
    var runUntilConverged: Bool = true
    /// Change of the window-averaged axis Mach profile that counts as steady [%].
    var convergenceTolerancePercent: Double = 5
    /// Averaging window, in domain flow-through times (two windows are compared).
    var averagingFlowThroughs: Double = 6
    /// Safety limit for `runUntilConverged`, in domain flow-through times after the ramp.
    var maximumFlowThroughs: Double = 40
}

extension RocketJetSimulationSettings {
    /// Missing keys (older projects) keep their defaults.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try c.decodeIfPresent(RocketJetResolution.self, forKey: .resolution) { resolution = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .domainLengthExitDiameters) { domainLengthExitDiameters = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .domainRadiusExitDiameters) { domainRadiusExitDiameters = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .simulatesIgniter) { simulatesIgniter = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .automaticTiming) { automaticTiming = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .igniterMilliseconds) { igniterMilliseconds = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .rampStartMilliseconds) { rampStartMilliseconds = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .rampMilliseconds) { rampMilliseconds = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .durationMilliseconds) { durationMilliseconds = v }
        if let v = try c.decodeIfPresent(Int.self, forKey: .frameCount) { frameCount = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .ambientTemperatureKelvin) { ambientTemperatureKelvin = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .automaticDomain) { automaticDomain = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .simulatesEngineInterior) { simulatesEngineInterior = v }
        if let v = try c.decodeIfPresent(RocketJetViscosityModel.self, forKey: .flowModel) { flowModel = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .runUntilConverged) { runUntilConverged = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .convergenceTolerancePercent) { convergenceTolerancePercent = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .averagingFlowThroughs) { averagingFlowThroughs = v }
        if let v = try c.decodeIfPresent(Double.self, forKey: .maximumFlowThroughs) { maximumFlowThroughs = v }
    }
}

extension RocketJetResolution {
    /// Upper cell count for the automatic domain; the grid is coarsened to fit.
    var maximumAutomaticCells: Int {
        switch self {
        case .coarse: return 120_000
        case .medium: return 260_000
        case .fine: return 520_000
        }
    }
}

/// Start-up schedule in seconds.
struct RocketJetTiming: Equatable, Sendable {
    var igniterEnd: Double
    var rampStart: Double
    var rampEnd: Double
    var end: Double

    /// Pressure fraction of the main flow before the ramp (lit, low pressure).
    static let initialPressureFraction = 0.3

    static func automatic(flowThroughTime t: Double) -> RocketJetTiming {
        RocketJetTiming(igniterEnd: 1.4 * t, rampStart: 0.9 * t, rampEnd: 2.6 * t, end: 20 * t)
    }

    /// Chamber pressure as a fraction of the design value.
    func pressureFraction(at time: Double) -> Double {
        let f0 = Self.initialPressureFraction
        guard time > rampStart else { return f0 }
        guard time < rampEnd, rampEnd > rampStart else { return 1 }
        let x = (time - rampStart) / (rampEnd - rampStart)
        return f0 + (1 - f0) * x * x * (3 - 2 * x)
    }

    /// Igniter share of the gas leaving the nozzle.
    func igniterFraction(at time: Double, enabled: Bool) -> Double {
        guard enabled else { return 0 }
        guard time > igniterEnd else { return 1 }
        let fade = max(1e-9, 0.25 * max(rampEnd - rampStart, 1e-9))
        return max(0, 1 - (time - igniterEnd) / fade)
    }

    /// Chamber temperature as a fraction of the design value.
    func temperatureFraction(at time: Double) -> Double {
        let f0 = Self.initialPressureFraction
        return 0.55 + 0.45 * (pressureFraction(at: time) - f0) / (1 - f0)
    }
}

struct RocketJetFrame: Sendable {
    var time: Double
    var pressureFraction: Double
    var igniterFraction: Double
    var temperatureFraction: Double
    /// `RocketJetResult.fieldCount` planes of nx·nr bytes (see `RocketJetField`).
    var fields: [UInt8]
    /// Same planes for the chamber / nozzle grid (empty without interior).
    var interiorFields: [UInt8] = []
}

enum RocketJetField: Int, CaseIterable, Sendable {
    case temperature, exhaust, igniter, schlieren, velocity, pressure
}

struct RocketJetResult: Sendable {
    static let fieldCount = RocketJetField.allCases.count

    var nx: Int
    var nr: Int
    var cellSize: Double
    var exitRadius: Double
    var timing: RocketJetTiming
    var frames: [RocketJetFrame]
    var chamberPressurePa: Double
    var chamberTemperatureKelvin: Double
    var exitMach: Double
    var exitVelocityMPS: Double
    var exitPressurePa: Double
    var exitTemperatureKelvin: Double
    var propellant: RocketPropellantPair
    var mixtureRatio: Double
    var ambientPressurePa: Double
    var vacuumThrustNewtons: Double
    var exitAreaM2: Double
    var gamma: Double
    var steps: Int
    var wallSeconds: Double
    var notes: String
    var convergence: RocketJetConvergenceReport? = nil
    /// Chamber and nozzle wall (x ≤ 0 from the exit plane, radius) in metres, for drawing.
    var engineWall: [SIMD2<Double>] = []
    /// Chamber / nozzle grid when the interior was simulated.
    var interior: RocketEngineInteriorPlan? = nil
    /// Jet-grid columns upstream of the exit plane (0 without interior).
    var upstreamCells: Int { interior?.upstreamCells ?? 0 }

    var domainLength: Double { Double(nx) * cellSize }
    var domainRadius: Double { Double(nr) * cellSize }

    func thrust(at frame: RocketJetFrame) -> Double {
        max(0, frame.pressureFraction * vacuumThrustNewtons - ambientPressurePa * exitAreaM2)
    }
}

enum RocketJetSimulationError: LocalizedError {
    case invalidDesign(String)

    var errorDescription: String? {
        switch self {
        case .invalidDesign(let text): return text
        }
    }
}

/// Builds the grid and start-up schedule from the 1D design and runs the
/// axisymmetric Euler solver, sampling frames for playback.
enum RocketJetSimulation {
    struct Plan: Equatable, Sendable {
        var nx: Int
        var nr: Int
        var cellSize: Double
        var exitRadius: Double
        var timing: RocketJetTiming
        var gasConstant: Double
        var estimatedSteps: Int
        var cellsPerExitRadius: Int
        var estimate: RocketPlumeEstimate
        var flowThroughTime: Double
        /// Safety limit when running until converged (otherwise `timing.end`).
        var maximumTime: Double
        var domainLengthExitDiameters: Double
        var domainRadiusExitDiameters: Double
        var interior: RocketEngineInteriorPlan? = nil

        var upstreamCells: Int { interior?.upstreamCells ?? 0 }
        var cellCount: Int { nx * nr }
    }

    /// ρ·u·Δx/μ of the nozzle exit state on a cell of the jet grid.
    static func exitCellReynoldsNumber(performance p: RocketPerformanceResult, cellSize: Double, gamma: Double) -> Double {
        let te = max(1, p.exitTemperatureKelvin)
        let r = p.exitVelocityMPS * p.exitVelocityMPS / max(1e-9, p.exitMach * p.exitMach * gamma * te)
        let rho = p.exitPressurePa / (r * te)
        return rho * p.exitVelocityMPS * cellSize / Double(RocketJetEulerSolver.sutherlandViscosity(Float(te)))
    }

    /// Back pressure used by the solver: vacuum is raised to 1000 Pa.
    static func solverAmbientPressure(_ pa: Double) -> Double { max(1_000, pa) }

    static func plan(
        settings: RocketJetSimulationSettings,
        performance p: RocketPerformanceResult,
        gamma: Double,
        ambientPressurePa: Double = 101_325,
        engine: RocketEngineSettings? = nil
    ) -> Plan {
        let exitRadius = sqrt(max(p.exitAreaM2, 1e-12) / .pi)
        let estimate = RocketPlumeEstimate.estimate(performance: p, gamma: gamma,
                                                    ambientPressurePa: solverAmbientPressure(ambientPressurePa))
        var lengthD = settings.domainLengthExitDiameters
        var radiusD = settings.domainRadiusExitDiameters
        var n = settings.resolution.cellsPerExitRadius
        if settings.automaticDomain {
            (lengthD, radiusD) = estimate.domainExitDiameters
            // Coarsen (not below 6 cells per exit radius) to keep the run affordable.
            let fit = Int((Double(settings.resolution.maximumAutomaticCells) / (4 * lengthD * radiusD)).squareRoot())
            n = max(6, min(n, fit))
        }
        let cell = exitRadius / Double(n)
        let fieldColumns = max(32, Int((lengthD * 2 * Double(n)).rounded()))
        let nr = max(8, Int((radiusD * 2 * Double(n)).rounded()))
        var interior: RocketEngineInteriorPlan?
        if settings.simulatesEngineInterior, let engine {
            interior = RocketEngineInteriorPlan.make(
                wall: engineWall(engine: engine, performance: p), exitRadius: exitRadius,
                jetCellSize: cell, resolution: settings.resolution
            )
        }
        let nx = fieldColumns + (interior?.upstreamCells ?? 0)
        let te = max(1, p.exitTemperatureKelvin)
        let gasConstant = p.exitVelocityMPS * p.exitVelocityMPS / max(1e-9, p.exitMach * p.exitMach * gamma * te)
        let flowThrough = Double(fieldColumns) * cell / max(1, p.exitVelocityMPS)
        let timing: RocketJetTiming
        if settings.automaticTiming {
            timing = .automatic(flowThroughTime: flowThrough)
        } else {
            let ms = 1e-3
            let rampStart = max(0, settings.rampStartMilliseconds) * ms
            timing = RocketJetTiming(
                igniterEnd: max(0, settings.igniterMilliseconds) * ms,
                rampStart: rampStart,
                rampEnd: rampStart + max(0, settings.rampMilliseconds) * ms,
                end: max(1e-5, settings.durationMilliseconds * ms)
            )
        }
        let exitSound = sqrt(gamma * gasConstant * te)
        var dt = 0.4 * cell / (p.exitVelocityMPS + 2 * exitSound)
        if let interior {
            // The finer interior grid sets the pace (it is sub-cycled per jet step).
            dt = min(dt, 0.4 * interior.cellSize / (p.exitVelocityMPS + 2 * exitSound))
        }
        let maximumTime = settings.runUntilConverged
            ? max(timing.end, timing.rampEnd + max(1, settings.maximumFlowThroughs) * flowThrough)
            : timing.end
        return Plan(nx: nx, nr: nr, cellSize: cell, exitRadius: exitRadius, timing: timing,
                    gasConstant: gasConstant, estimatedSteps: Int(timing.end / max(dt, 1e-12)),
                    cellsPerExitRadius: n, estimate: estimate, flowThroughTime: flowThrough,
                    maximumTime: maximumTime, domainLengthExitDiameters: lengthD,
                    domainRadiusExitDiameters: radiusD, interior: interior)
    }

    /// Mach number along the axis (first cell row) for the convergence check.
    static func axisMach(_ solver: RocketJetEulerSolver, from start: Int = 0) -> [Float] {
        let g = Float(solver.config.gamma)
        return (start..<solver.config.nx).map { i in
            let s = solver.state(i, 0)
            return (s.u * s.u + s.v * s.v).squareRoot() / (g * s.p / s.rho).squareRoot()
        }
    }

    static func run(
        settings: RocketJetSimulationSettings,
        engine: RocketEngineSettings,
        performance p: RocketPerformanceResult,
        progress: @Sendable (Double, Double) -> Void,
        convergence onConvergence: @Sendable (Double) -> Void = { _ in },
        isCancelled: @Sendable () -> Bool
    ) throws -> RocketJetResult {
        let gamma = engine.propellant.gamma
        if let issue = (RocketInputValidation.engine(engine) + RocketInputValidation.jet(settings)).first(where: \.isError) {
            throw RocketJetSimulationError.invalidDesign(issue.message)
        }
        guard p.exitMach > 1, p.exitVelocityMPS > 0, p.exitAreaM2 > 0 else {
            throw RocketJetSimulationError.invalidDesign(L("Evaluate a supersonic nozzle design before simulating the jet."))
        }
        let plan = plan(settings: settings, performance: p, gamma: gamma, ambientPressurePa: engine.ambientPressurePa,
                        engine: engine)
        let r = plan.gasConstant
        var notes: [String] = []
        var ambientPressure = engine.ambientPressurePa
        if ambientPressure < 1_000 {
            ambientPressure = 1_000
            notes.append(L("Ambient pressure raised to 1000 Pa: a vacuum jet expands beyond the domain."))
        }
        let ambientT = max(150, settings.ambientTemperatureKelvin)
        let ambient = RocketJetState(rho: Float(ambientPressure / (r * ambientT)), u: 0, v: 0,
                                     p: Float(ambientPressure), exhaust: 0, igniter: 0)
        let interiorPlan = plan.interior
        let solver = RocketJetEulerSolver(config: .init(
            nx: plan.nx, nr: plan.nr, cellSize: plan.cellSize, gamma: gamma,
            ambient: ambient, inflowRows: interiorPlan == nil ? plan.cellsPerExitRadius : 0,
            farFieldLeftBoundary: interiorPlan != nil,
            viscosity: settings.flowModel, gasConstant: r
        ))
        // Chamber + nozzle grid, coupled at the exit plane (column `upstream - 1` of the jet).
        let upstream = plan.upstreamCells
        let interior = interiorPlan?.makeInteriorSolver(gamma: gamma, ambient: ambient,
                                                        viscosity: settings.flowModel, gasConstant: r)
        let inflowRows = interiorPlan?.embedBody(in: solver, jetCellSize: plan.cellSize, exitRadius: plan.exitRadius) ?? 0..<0
        let timing = plan.timing
        let frameCount = max(2, settings.frameCount)
        var frameInterval = timing.end / Double(frameCount - 1)
        let maximumTime = plan.maximumTime
        let tolerance = max(1e-4, settings.convergenceTolerancePercent / 100)
        // The first shock cells (at most 0.6 of the supersonic length) are judged;
        // samples every quarter domain flow-through after the ramp, averaged
        // over windows of `averagingFlowThroughs`.
        let shockRegion = min(0.6 * plan.estimate.supersonicLengthMetres, 6 * plan.estimate.shockCellLengthMetres,
                              Double(plan.nx) * plan.cellSize)
        let sampleInterval = max(1e-9, 0.25 * plan.flowThroughTime)
        let windowSamples = max(2, Int((max(0.5, settings.averagingFlowThroughs) / 0.25).rounded()))
        var monitor = RocketJetConvergenceMonitor(
            tolerance: tolerance, cellLength: plan.estimate.shockCellLengthMetres,
            cellSize: plan.cellSize, evaluatedCells: min(plan.nx, Int((shockRegion / plan.cellSize).rounded())),
            window: windowSamples
        )
        var nextSample = timing.rampEnd + sampleInterval
        var stopReason: RocketJetStopReason = settings.runUntilConverged ? .maximumTime : .fixedDuration
        var frames: [RocketJetFrame] = []
        frames.reserveCapacity(frameCount)
        var nextFrame = 0.0
        var random = SplitMix64(seed: 0x4B65_726E_6669_656C)
        let started = Date()
        var lastReport = Date.distantPast

        func inflowState(at t: Double) -> RocketJetState {
            let f = timing.pressureFraction(at: t)
            let theta = timing.temperatureFraction(at: t)
            let pe = p.exitPressurePa * f
            let te = p.exitTemperatureKelvin * theta
            let ue = p.exitMach * sqrt(gamma * r * te)
            return RocketJetState(rho: Float(pe / (r * te)), u: Float(ue), v: 0, p: Float(pe), exhaust: 1,
                                  igniter: Float(timing.igniterFraction(at: t, enabled: settings.simulatesIgniter)))
        }

        let stagnationT = p.exitTemperatureKelvin * (1 + (gamma - 1) / 2 * p.exitMach * p.exitMach)

        func reservoirState(at t: Double) -> RocketJetState {
            let p0 = p.chamberPressurePa * timing.pressureFraction(at: t)
            let t0 = stagnationT * timing.temperatureFraction(at: t)
            return RocketJetState(rho: Float(p0 / (r * t0)), u: 0, v: 0, p: Float(p0), exhaust: 1,
                                  igniter: Float(timing.igniterFraction(at: t, enabled: settings.simulatesIgniter)))
        }

        func exchangeAtExitPlane(perturbation: Float) {
            guard let interior, let interiorPlan else { return }
            for j in inflowRows {
                var s = interiorPlan.exitState(of: interior, from: Double(j) * plan.cellSize, to: Double(j + 1) * plan.cellSize)
                s.v += perturbation * Float(random.nextUnit() * 2 - 1)
                solver.setFixed(upstream - 1, j, s)
            }
            interior.rightBoundaryStates = (0..<interiorPlan.nr).map { jN in
                let rc = (Double(jN) + 0.5) * interiorPlan.cellSize
                return solver.state(upstream, min(plan.nr - 1, Int(rc / plan.cellSize)))
            }
        }


        while solver.time < maximumTime {
            if isCancelled() { throw CancellationError() }
            let t = solver.time
            if t >= nextSample - 1e-15 {
                nextSample += sampleInterval
                if let change = monitor.add(time: t, axisMach: axisMach(solver, from: upstream)) {
                    onConvergence(change)
                }
                if settings.runUntilConverged, monitor.isConverged {
                    stopReason = .converged
                    break
                }
            }
            if t >= nextFrame - 1e-15 {
                frames.append(frame(from: solver, interior: interior, time: t, timing: timing, settings: settings,
                                    performance: p, ambientPressure: ambientPressure))
                nextFrame += frameInterval
                if frames.count >= 2 * frameCount {
                    // Running longer than planned: keep every other frame.
                    frames = frames.enumerated().filter { $0.offset % 2 == 0 }.map(\.element)
                    frameInterval *= 2
                    nextFrame = frames.last!.time + frameInterval
                }
            }
            let inflow = inflowState(at: t)
            if let interior, let interiorPlan {
                let chamber = reservoirState(at: t)
                interiorPlan.updateReservoir(interior, p0: Double(chamber.p), t0: Double(chamber.p / (chamber.rho * Float(r))),
                                             gasConstant: r, gamma: gamma, igniter: chamber.igniter)
                exchangeAtExitPlane(perturbation: 0.01 * inflow.u)
            } else {
                solver.inflow = inflow
                let amplitude = 0.01 * inflow.u
                for j in solver.inflowRadialPerturbation.indices {
                    solver.inflowRadialPerturbation[j] = amplitude * Float(random.nextUnit() * 2 - 1)
                }
            }
            let dt = solver.step(maxDt: max(1e-12, min(nextFrame, nextSample, maximumTime) - t))
            guard dt > 0 else {
                throw RocketJetSimulationError.invalidDesign(L("The jet solver became unstable. Try a coarser grid or a less extreme pressure ratio."))
            }
            if let interior {
                // Sub-cycle the finer chamber / nozzle grid to the jet time.
                while interior.time < solver.time - 1e-15 {
                    if isCancelled() { throw CancellationError() }
                    guard interior.step(maxDt: solver.time - interior.time) > 0 else {
                        throw RocketJetSimulationError.invalidDesign(L("The chamber / nozzle solver became unstable. Try a coarser grid."))
                    }
                }
            }
            if Date().timeIntervalSince(lastReport) > 0.2 {
                lastReport = Date()
                progress(min(1, solver.time / maximumTime), solver.time)
            }
        }
        frames.append(frame(from: solver, interior: interior, time: solver.time, timing: timing, settings: settings,
                            performance: p, ambientPressure: ambientPressure))
        progress(1, solver.time)
        if interior != nil {
            notes.append(L("Chamber and nozzle are solved on a finer grid (reservoir at Pc(t), T₀(t)), coupled to the jet at the exit plane; the jet grid extends upstream past the throat so that air flows along the outside of the bell. Inviscid: no boundary layer, so nozzle-internal flow separation is not captured."))
            if p.exitPressurePa < 0.4 * ambientPressure {
                notes.append(L("Exit pressure below 0.4 p∞ (Summerfield criterion): a real nozzle separates inside. Without a boundary layer the solver cannot place the separation exactly, but the backflow into the bell comes from this overexpansion, not from a solver fault. A smaller ε or a higher Pc avoids it."))
            }
        }

        if settings.flowModel == .inviscid {
            notes.insert(L("2D axisymmetric Euler (no viscosity, no turbulence model), one ideal gas with γ = \(String(format: "%.2f", gamma)). Shear-layer vortices are resolved Kelvin–Helmholtz instabilities. Exhaust is a passive tracer; afterburning is shown as mixing, not chemistry."), at: 0)
        } else {
            notes.insert(String(
                format: L("2D axisymmetric Navier–Stokes (%@): Sutherland viscosity, heat conduction (Pr 0.72) and tracer diffusion, one ideal gas with γ = %.2f. Turbulence is three-dimensional; in an axisymmetric model the vortex rings stay more coherent than in a real plume, and the subgrid model only adds the dissipation of the unresolved scales. Mean eddy-viscosity ratio μt/μ at the end: %.1f."),
                settings.flowModel.title, gamma, solver.meanEddyViscosityRatio
            ), at: 0)
        }
        if interior == nil {
            notes.insert(L("Inflow follows the 1D exit state scaled by the start-up ramp."), at: 1)
        }
        notes.append(String(
            format: L("Domain sized from the estimated plume: Mj %.2f, jet Ø %.2f m, shock cell ≈ %.2f m, supersonic length ≈ %.1f m (empirical, ±30 %%)."),
            plan.estimate.fullyExpandedMach, plan.estimate.jetDiameterMetres,
            plan.estimate.shockCellLengthMetres, plan.estimate.supersonicLengthMetres
        ))
        notes.append(L("Optical plume colours are illustrative and vary with fuel and O/F; flame chemistry and emission spectra are not solved."))
        return RocketJetResult(
            nx: plan.nx, nr: plan.nr, cellSize: plan.cellSize, exitRadius: plan.exitRadius,
            timing: RocketJetTiming(igniterEnd: timing.igniterEnd, rampStart: timing.rampStart,
                                    rampEnd: timing.rampEnd, end: solver.time),
            frames: frames,
            chamberPressurePa: p.chamberPressurePa,
            chamberTemperatureKelvin: max(300, engine.chamberTemperatureKelvin),
            exitMach: p.exitMach, exitVelocityMPS: p.exitVelocityMPS,
            exitPressurePa: p.exitPressurePa, exitTemperatureKelvin: p.exitTemperatureKelvin,
            propellant: engine.propellant, mixtureRatio: engine.mixtureRatio,
            ambientPressurePa: ambientPressure,
            vacuumThrustNewtons: p.thrustNewtons + engine.ambientPressurePa * p.exitAreaM2,
            exitAreaM2: p.exitAreaM2, gamma: gamma, steps: solver.steps,
            wallSeconds: Date().timeIntervalSince(started),
            notes: notes.joined(separator: " "),
            convergence: RocketJetConvergenceReport(
                stopReason: stopReason, finalChange: monitor.windowedChange, tolerance: tolerance,
                history: monitor.history, shockCellPositions: monitor.lastPeaks,
                fluctuation: monitor.fluctuation, windowDuration: Double(windowSamples) * sampleInterval,
                estimate: plan.estimate
            ),
            engineWall: engineWall(engine: engine, performance: p),
            interior: interiorPlan
        )
    }

    /// The exported CAD contour, shifted so that the nozzle exit sits at x = 0.
    static func engineWall(engine: RocketEngineSettings, performance p: RocketPerformanceResult) -> [SIMD2<Double>] {
        let contour = RocketNozzleContourBuilder.build(settings: engine, performance: p, kind: engine.nozzleContourKind)
        guard let exit = contour.points.last else { return [] }
        return contour.points.map { SIMD2(($0.xMillimetres - exit.xMillimetres) / 1000, $0.rMillimetres / 1000) }
    }

    private static func frame(
        from solver: RocketJetEulerSolver,
        interior: RocketJetEulerSolver?,
        time: Double,
        timing: RocketJetTiming,
        settings: RocketJetSimulationSettings,
        performance p: RocketPerformanceResult,
        ambientPressure: Double
    ) -> RocketJetFrame {
        let bytes = planes(from: solver, performance: p, ambientPressure: ambientPressure)
        let interiorBytes = interior.map { planes(from: $0, performance: p, ambientPressure: ambientPressure) } ?? []
        return RocketJetFrame(
            time: time,
            pressureFraction: timing.pressureFraction(at: time),
            igniterFraction: timing.igniterFraction(at: time, enabled: settings.simulatesIgniter),
            temperatureFraction: timing.temperatureFraction(at: time),
            fields: bytes,
            interiorFields: interiorBytes
        )
    }

    /// Quantized display planes (see `RocketJetField`) of one grid.
    static func planes(from solver: RocketJetEulerSolver, performance p: RocketPerformanceResult, ambientPressure: Double) -> [UInt8] {
        let nx = solver.config.nx, nr = solver.config.nr
        let plane = nx * nr
        var bytes = [UInt8](repeating: 0, count: plane * RocketJetResult.fieldCount)
        // Normalise by the chamber (stagnation) temperature implied by the exit state.
        let t0 = Float(p.exitTemperatureKelvin * (1 + (solver.config.gamma - 1) / 2 * p.exitMach * p.exitMach))
        let gasR = Float(p.exitVelocityMPS * p.exitVelocityMPS / max(1e-9, p.exitMach * p.exitMach * solver.config.gamma * max(1, p.exitTemperatureKelvin)))
        let velocityScale = Float(1.2 * p.exitVelocityMPS)
        let pa = Float(ambientPressure)
        @inline(__always) func quantize(_ x: Float) -> UInt8 {
            UInt8(max(0, min(255, (x * 255).rounded())))
        }
        bytes.withUnsafeMutableBufferPointer { out in
            for j in 0..<nr {
                for i in 0..<nx {
                    let s = solver.state(i, j)
                    let k = j * nx + i
                    let temperature = s.p / (s.rho * gasR)
                    out[k] = quantize(temperature / t0)
                    out[plane + k] = quantize(s.exhaust)
                    out[2 * plane + k] = quantize(s.igniter)
                    let g = solver.relativeDensityGradient(i, j)
                    out[3 * plane + k] = quantize(log(1 + 40 * g) / log(41))
                    out[4 * plane + k] = quantize((s.u * s.u + s.v * s.v).squareRoot() / velocityScale)
                    out[5 * plane + k] = quantize((log2(max(1e-6, s.p / pa)) + 4) / 8)
                }
            }
        }
        return bytes
    }
}

/// Thread-safe cancel flag shared between the UI and the solver loop.
final class RocketJetCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// Small deterministic generator for the inflow seed (reproducible runs).
struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func nextUnit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

// MARK: Rendering

enum RocketJetDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case visual, temperature, velocity, pressure, schlieren

    var id: String { rawValue }

    var title: String {
        switch self {
        case .visual: return L("Visual")
        case .temperature: return L("Temperature")
        case .velocity: return L("Velocity")
        case .pressure: return L("Pressure")
        case .schlieren: return L("Schlieren")
        }
    }
}

enum RocketJetRenderer {
    struct VisualPalette: Sendable {
        var core: SIMD3<Float>
        var flame: SIMD3<Float>
        var visibility: Float
    }

    /// Illustrative visible-light palette. O/F changes hue, not the Euler gas
    /// state: this solver has no species, soot or emission-spectrum model.
    static func visualPalette(propellant: RocketPropellantPair, mixtureRatio: Double) -> VisualPalette {
        let of = Float(mixtureRatio.isFinite ? max(0, mixtureRatio) : 0)
        switch propellant {
        case .lo2Lch4:
            let blue = smoothstep(2.3, 4.2, of)
            return VisualPalette(
                core: mix(.init(1.00, 0.94, 0.78), .init(0.72, 0.88, 1.00), blue),
                flame: mix(.init(1.00, 0.62, 0.25), .init(0.22, 0.53, 1.00), blue),
                visibility: 1
            )
        case .lo2Lh2:
            let oxygen = smoothstep(4.0, 8.0, of)
            return VisualPalette(
                core: mix(.init(0.90, 0.96, 1.00), .init(0.74, 0.89, 1.00), oxygen),
                flame: mix(.init(0.55, 0.71, 1.00), .init(0.35, 0.66, 1.00), oxygen),
                visibility: 0.65
            )
        case .lo2Rp1:
            let oxygen = smoothstep(1.8, 3.4, of)
            return VisualPalette(
                core: .init(1.00, 0.92, 0.72),
                flame: mix(.init(1.00, 0.38, 0.10), .init(1.00, 0.73, 0.30), oxygen),
                visibility: 1
            )
        case .n2o4Mmh:
            let oxygen = smoothstep(1.1, 2.2, of)
            return VisualPalette(
                core: .init(1.00, 0.89, 0.83),
                flame: mix(.init(0.96, 0.37, 0.32), .init(0.98, 0.63, 0.49), oxygen),
                visibility: 0.9
            )
        }
    }

    /// Mirrored (full jet) RGBA image: width nx, height 2·nr, nozzle at the left.
    static func image(frame: RocketJetFrame, result: RocketJetResult, mode: RocketJetDisplayMode) -> CGImage? {
        image(fields: frame.fields, nx: result.nx, nr: result.nr, result: result, mode: mode)
    }

    /// Mirrored image of the chamber / nozzle grid (nil without interior).
    static func interiorImage(frame: RocketJetFrame, result: RocketJetResult, mode: RocketJetDisplayMode) -> CGImage? {
        guard let interior = result.interior, !frame.interiorFields.isEmpty else { return nil }
        return image(fields: frame.interiorFields, nx: interior.nx, nr: interior.nr, result: result, mode: mode)
    }

    static func image(fields f: [UInt8], nx: Int, nr: Int, result: RocketJetResult, mode: RocketJetDisplayMode) -> CGImage? {
        let plane = nx * nr
        let height = 2 * nr
        let palette = visualPalette(propellant: result.propellant, mixtureRatio: result.mixtureRatio)
        var pixels = [UInt8](repeating: 255, count: nx * height * 4)
        guard f.count == plane * RocketJetResult.fieldCount else { return nil }
        pixels.withUnsafeMutableBufferPointer { out in
            for j in 0..<nr {
                for i in 0..<nx {
                    let k = j * nx + i
                    let rgb = color(
                        temperature: Float(f[k]) / 255,
                        exhaust: Float(f[plane + k]) / 255,
                        igniter: Float(f[2 * plane + k]) / 255,
                        schlieren: Float(f[3 * plane + k]) / 255,
                        velocity: Float(f[4 * plane + k]) / 255,
                        pressure: Float(f[5 * plane + k]) / 255,
                        mode: mode, palette: palette
                    )
                    for row in [nr - 1 - j, nr + j] {
                        let o = (row * nx + i) * 4
                        out[o] = rgb.0; out[o + 1] = rgb.1; out[o + 2] = rgb.2; out[o + 3] = 255
                    }
                }
            }
        }
        let data = Data(pixels) as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: nx, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: nx * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        )
    }

    @inline(__always)
    private static func mix(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ t: Float) -> SIMD3<Float> {
        a + (b - a) * max(0, min(1, t))
    }

    @inline(__always)
    private static func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = max(0, min(1, (x - e0) / (e1 - e0)))
        return t * t * (3 - 2 * t)
    }

    static func color(
        temperature: Float, exhaust: Float, igniter: Float, schlieren: Float,
        velocity: Float, pressure: Float, mode: RocketJetDisplayMode, palette: VisualPalette
    ) -> (UInt8, UInt8, UInt8) {
        let c: SIMD3<Float>
        switch mode {
        case .visual:
            let background = SIMD3<Float>(0.05, 0.09, 0.20)
            let igniterCore = SIMD3<Float>(0.20, 0.78, 0.62)
            let share = exhaust > 1e-3 ? min(1, igniter / exhaust) : 0
            // Core colour from the gas, flame colour where exhaust mixes with air.
            let core = mix(palette.core, igniterCore, share)
            let mixing = smoothstep(0.0, 0.75, 4 * exhaust * (1 - exhaust))
            var gas = mix(core, palette.flame, mixing * (1 - 0.65 * share))
            // Shock cells and eddy edges: brighten/darken with the density gradient.
            gas *= 0.80 + 0.35 * schlieren
            gas *= 0.55 + 0.45 * smoothstep(0.05, 0.6, temperature)
            let presence = smoothstep(0.015, 0.25, exhaust)
            c = mix(background, gas, presence * palette.visibility)
        case .temperature:
            c = ramp(temperature)
        case .velocity:
            c = ramp(velocity)
        case .pressure:
            c = diverging(pressure)
        case .schlieren:
            let s = 1 - schlieren
            c = SIMD3<Float>(repeating: s * s)
        }
        func byte(_ x: Float) -> UInt8 { UInt8(max(0, min(255, (x * 255).rounded()))) }
        return (byte(c.x), byte(c.y), byte(c.z))
    }

    /// Dark-to-bright sequential map (black → purple → orange → pale yellow).
    static func ramp(_ t: Float) -> SIMD3<Float> {
        let stops: [SIMD3<Float>] = [
            .init(0.02, 0.02, 0.06), .init(0.30, 0.07, 0.42), .init(0.75, 0.22, 0.33),
            .init(0.98, 0.55, 0.12), .init(0.99, 0.95, 0.65)
        ]
        let x = max(0, min(1, t)) * Float(stops.count - 1)
        let i = min(stops.count - 2, Int(x))
        return mix(stops[i], stops[i + 1], x - Float(i))
    }

    /// Blue → white → red around ambient pressure (0.5).
    static func diverging(_ t: Float) -> SIMD3<Float> {
        let blue = SIMD3<Float>(0.15, 0.35, 0.85), white = SIMD3<Float>(0.95, 0.95, 0.95), red = SIMD3<Float>(0.85, 0.2, 0.15)
        return t < 0.5 ? mix(blue, white, t * 2) : mix(white, red, (t - 0.5) * 2)
    }
}

extension RocketJetViscosityModel {
    var title: String {
        switch self {
        case .inviscid: return L("Inviscid (Euler, implicit LES)")
        case .laminar: return L("Viscous (laminar)")
        case .smagorinsky: return L("LES · Smagorinsky")
        case .wale: return L("LES · WALE")
        }
    }

    var blurb: String {
        switch self {
        case .inviscid:
            return L("Euler equations. The numerical dissipation of the scheme damps the smallest eddies (implicit LES). Fastest; default.")
        case .laminar:
            return L("Adds physical viscosity (Sutherland), heat conduction and tracer diffusion. At engine scale the cell Reynolds number is huge, so the result differs from inviscid only on very fine grids.")
        case .smagorinsky:
            return L("Laminar terms plus Smagorinsky subgrid viscosity (Cs 0.17): damps unresolved eddies everywhere the strain is high, including the shear layer near the lip.")
        case .wale:
            return L("Laminar terms plus WALE subgrid viscosity (Cw 0.325): reacts to rotation rather than pure strain, so it stays smaller in the young shear layer and near walls.")
        }
    }
}
