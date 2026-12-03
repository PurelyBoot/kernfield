//
//  RocketEngineInterior.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

extension RocketJetResolution {
    /// Cells across the throat radius on the chamber / nozzle grid.
    var cellsPerThroatRadius: Int {
        switch self {
        case .coarse: return 6
        case .medium: return 8
        case .fine: return 12
        }
    }
}

/// Geometry of the chamber + nozzle grid and of the nozzle body in the jet grid.
///
/// Two coupled grids: a fine one inside chamber and nozzle (the throat needs
/// several cells across its radius) and the coarser jet grid, which now starts
/// upstream of the throat so that ambient air can flow along the outside of the
/// bell. They exchange states at the exit plane every jet step.
struct RocketEngineInteriorPlan: Equatable, Sendable {
    /// Inner wall (x ≤ 0 from the exit plane, radius) in metres.
    var wall: [SIMD2<Double>]
    /// Nozzle wall thickness used for the body in the jet grid and for drawing [m].
    var wallThickness: Double
    var throatX: Double
    var throatRadius: Double
    /// Interior grid: square cells, left face at `x0`, right face at the exit plane.
    var cellSize: Double
    var nx: Int
    var nr: Int
    var x0: Double { -Double(nx) * cellSize }
    /// Jet-grid columns upstream of the exit plane (outer flow along the bell).
    var upstreamCells: Int

    var cellCount: Int { nx * nr }

    static func make(
        wall: [SIMD2<Double>], exitRadius: Double, jetCellSize: Double, resolution: RocketJetResolution
    ) -> RocketEngineInteriorPlan? {
        guard wall.count > 3, let head = wall.first?.x, head < 0 else { return nil }
        let throat = wall.min { $0.y < $1.y }!
        let rt = max(throat.y, 1e-6)
        let cell = rt / Double(resolution.cellsPerThroatRadius)
        let nx = max(8, Int((-head / cell).rounded(.up)))
        let maxRadius = wall.map(\.y).max() ?? exitRadius
        let nr = max(6, Int((maxRadius / cell).rounded(.up)) + 2)
        // The outer flow reaches back past the throat by one exit radius.
        let upstreamLength = min(-head, -throat.x + exitRadius)
        let upstream = max(2, Int((upstreamLength / jetCellSize).rounded(.up)))
        return RocketEngineInteriorPlan(
            wall: wall, wallThickness: max(0.1 * exitRadius, 1.6 * jetCellSize),
            throatX: throat.x, throatRadius: rt, cellSize: cell, nx: nx, nr: nr, upstreamCells: upstream
        )
    }

    /// Inner wall radius at axial station x (clamped to the contour ends).
    func wallRadius(at x: Double) -> Double {
        guard let first = wall.first, let last = wall.last else { return 0 }
        if x <= first.x { return first.y }
        if x >= last.x { return last.y }
        var lo = 0, hi = wall.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if wall[mid].x <= x { lo = mid } else { hi = mid }
        }
        let a = wall[lo], b = wall[hi]
        let t = (x - a.x) / max(b.x - a.x, 1e-12)
        return a.y + (b.y - a.y) * t
    }

    // MARK: Grid setup

    /// Interior solver: walls as solid cells, first fluid column as reservoir.
    func makeInteriorSolver(
        gamma: Double, ambient: RocketJetState,
        viscosity: RocketJetViscosityModel = .inviscid, gasConstant: Double = 287
    ) -> RocketJetEulerSolver {
        let solver = RocketJetEulerSolver(config: .init(
            nx: nx, nr: nr, cellSize: cellSize, gamma: gamma,
            ambient: ambient, inflowRows: 0, reflectiveLeftBoundary: true,
            viscosity: viscosity, gasConstant: gasConstant
        ))
        for i in 0..<nx {
            let x = x0 + (Double(i) + 0.5) * cellSize
            let radius = wallRadius(at: x)
            for j in 0..<nr where (Double(j) + 0.5) * cellSize > radius {
                solver.setSolid(i, j)
            }
        }
        return solver
    }

    /// Subsonic total-condition inflow at the chamber head: p₀ and T₀ are held,
    /// the velocity comes from the neighbouring cell, p and T follow isentropically.
    func updateReservoir(_ solver: RocketJetEulerSolver, p0: Double, t0: Double, gasConstant r: Double,
                         gamma g: Double, exhaust: Float = 1, igniter: Float = 0) {
        let cp = g * r / (g - 1)
        for j in reservoirRows {
            let neighbour = solver.state(1, j)
            // Clamp to a low Mach number: the chamber inflow is always subsonic.
            let u = min(max(0, Double(neighbour.u)), 0.5 * sqrt(g * r * t0))
            let t = t0 - u * u / (2 * cp)
            let pressure = p0 * pow(t / t0, g / (g - 1))
            solver.setFixed(0, j, RocketJetState(rho: Float(pressure / (r * t)), u: Float(u), v: 0,
                                                 p: Float(pressure), exhaust: exhaust, igniter: igniter))
        }
    }

    /// Fluid rows of the reservoir column (chamber head).
    var reservoirRows: Range<Int> {
        0..<max(1, min(nr, Int((wallRadius(at: x0 + 0.5 * cellSize) / cellSize).rounded(.down))))
    }

    /// Marks the nozzle body (wall + inside) solid in the jet grid; returns the
    /// rows of the inflow column (exit plane, r < Re) that the interior feeds.
    func embedBody(in jet: RocketJetEulerSolver, jetCellSize h: Double, exitRadius: Double) -> Range<Int> {
        for i in 0..<upstreamCells {
            let x = (Double(i - upstreamCells) + 0.5) * h
            let outer = wallRadius(at: x) + wallThickness
            for j in 0..<jet.config.nr where (Double(j) + 0.5) * h < outer {
                jet.setSolid(i, j)
            }
        }
        return 0..<max(1, Int((exitRadius / h).rounded()))
    }

    /// r-weighted mean of the interior exit column over [r0, r1).
    func exitState(of interior: RocketJetEulerSolver, from r0: Double, to r1: Double) -> RocketJetState {
        let i = nx - 1
        var weight = 0.0
        var sum = (rho: 0.0, u: 0.0, v: 0.0, p: 0.0, ex: 0.0, ig: 0.0)
        var nearest: RocketJetState?
        for j in 0..<nr {
            let rc = (Double(j) + 0.5) * cellSize
            guard interior.cellKind(i, j) != .solid else { continue }
            nearest = interior.state(i, j)
            guard rc >= r0, rc < r1 else { continue }
            let s = interior.state(i, j)
            let w = rc
            weight += w
            sum.rho += w * Double(s.rho); sum.u += w * Double(s.u); sum.v += w * Double(s.v)
            sum.p += w * Double(s.p); sum.ex += w * Double(s.exhaust); sum.ig += w * Double(s.igniter)
        }
        guard weight > 0 else { return nearest ?? interior.state(i, 0) }
        return RocketJetState(rho: Float(sum.rho / weight), u: Float(sum.u / weight), v: Float(sum.v / weight),
                              p: Float(sum.p / weight), exhaust: Float(sum.ex / weight), igniter: Float(sum.ig / weight))
    }
}
