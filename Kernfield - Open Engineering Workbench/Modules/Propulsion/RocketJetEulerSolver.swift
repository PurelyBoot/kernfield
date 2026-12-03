//
//  RocketJetEulerSolver.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Primitive state of the jet solver: density, axial and radial velocity,
/// pressure and two passive mass fractions (exhaust, igniter gas).
struct RocketJetState: Equatable, Sendable {
    var rho: Float
    var u: Float
    var v: Float
    var p: Float
    var exhaust: Float
    var igniter: Float
}

/// Compressible Euler solver on a uniform (x, r) grid, axisymmetric by default.
///
/// Finite volumes with MUSCL reconstruction (van Leer limiter) of primitive
/// variables, HLLC fluxes and a two-stage SSP Runge–Kutta step. There is no
/// physical viscosity and no turbulence model: the shear-layer vortices form
/// from the resolved Kelvin–Helmholtz instability, as in implicit LES.
/// One calorically perfect gas is used everywhere; exhaust and igniter gas are
/// passive scalars that only colour the flow.
///
/// Boundaries: axis (symmetry), nozzle exit inflow for the lowest
/// `inflowRows` cells at x = 0, slip wall (nozzle base) above it, and open
/// far fields on the right and on top (ambient inflow, p∞ pressure outlet for
/// subsonic outflow, extrapolation for supersonic outflow). Optionally the left
/// side is an open far field, the right side takes per-row states from a
/// coupled grid, and bodies are embedded as solid cells (staircase slip walls)
/// or fixed-state cells (reservoir / inflow).
final class RocketJetEulerSolver {
    struct Configuration: Sendable {
        var nx: Int
        var nr: Int
        /// Square cell size [m].
        var cellSize: Double
        var gamma: Double
        var axisymmetric: Bool = true
        var cfl: Double = 0.4
        var ambient: RocketJetState
        /// Rows j < inflowRows at the left boundary are the nozzle exit.
        var inflowRows: Int
        /// Treat the left boundary as reflective (planar test cases).
        var reflectiveLeftBoundary: Bool = false
        /// Treat the top and right boundaries as zero-gradient (planar test cases).
        var zeroGradientTop: Bool = false
        /// Left boundary is an open ambient far field (no nozzle inflow there).
        var farFieldLeftBoundary: Bool = false
        /// Physical viscosity / subgrid model; `.inviscid` keeps the Euler path untouched.
        var viscosity: RocketJetViscosityModel = .inviscid
        /// Specific gas constant for the temperature in Sutherland's law and conduction [J/(kg·K)].
        var gasConstant: Double = 287
    }

    enum CellKind: UInt8 {
        case fluid = 0
        /// Inside a wall: reflective faces, never updated.
        case solid = 1
        /// Holds a prescribed state (reservoir, coupled inflow); never updated.
        case fixed = 2
    }

    let config: Configuration
    private(set) var time: Double = 0
    private(set) var steps = 0

    /// Exit state imposed on the inflow rows; set by the driver before each step.
    var inflow: RocketJetState
    /// Radial velocity added per inflow row (small seed for the instability).
    var inflowRadialPerturbation: [Float]
    /// Per-row states for the right ghost cells (coupled outlet); nil = zero gradient.
    var rightBoundaryStates: [RocketJetState]?
    private(set) var hasEmbeddedCells = false

    private let nx: Int
    private let nr: Int
    private let stride: Int
    private let cellCount: Int
    private let gamma: Float
    private let dx: Float

    // Conserved variables (interior used), stage copy, primitives with ghosts.
    private var u: [UnsafeMutablePointer<Float>]
    private var u0: [UnsafeMutablePointer<Float>]
    private var w: [UnsafeMutablePointer<Float>]
    private var fx: [UnsafeMutablePointer<Float>]
    private var gr: [UnsafeMutablePointer<Float>]
    private let kind: UnsafeMutablePointer<UInt8>
    /// Viscous state per padded cell: velocity gradients, effective μ and
    /// conductivity, subgrid μ and the hoop stress τθθ (axisymmetric source).
    private var visc: [UnsafeMutablePointer<Float>] = []
    private enum V { static let ux = 0, ur = 1, vx = 2, vr = 3, mu = 4, kappa = 5, muT = 6, hoop = 7, count = 8 }
    private let fxCount: Int
    private let grCount: Int
    private let rhoFloor: Float
    private let pFloor: Float

    init(config: Configuration, initial: RocketJetState? = nil) {
        precondition(config.nx >= 4 && config.nr >= 4)
        self.config = config
        nx = config.nx
        nr = config.nr
        stride = nx + 4
        cellCount = (nx + 4) * (nr + 4)
        gamma = Float(config.gamma)
        dx = Float(config.cellSize)
        fxCount = (nx + 1) * nr
        grCount = nx * (nr + 1)
        inflow = config.ambient
        inflowRadialPerturbation = Array(repeating: 0, count: max(0, config.inflowRows))
        rhoFloor = max(1e-9, config.ambient.rho * 1e-5)
        pFloor = max(1e-6, config.ambient.p * 1e-5)
        func alloc(_ n: Int) -> UnsafeMutablePointer<Float> {
            let pointer = UnsafeMutablePointer<Float>.allocate(capacity: n)
            pointer.initialize(repeating: 0, count: n)
            return pointer
        }
        let cells = cellCount
        let fxc = fxCount, grc = grCount
        u = (0..<6).map { _ in alloc(cells) }
        u0 = (0..<6).map { _ in alloc(cells) }
        w = (0..<6).map { _ in alloc(cells) }
        fx = (0..<6).map { _ in alloc(fxc) }
        gr = (0..<6).map { _ in alloc(grc) }
        kind = UnsafeMutablePointer<UInt8>.allocate(capacity: cells)
        kind.initialize(repeating: 0, count: cells)
        if config.viscosity != .inviscid {
            visc = (0..<V.count).map { _ in alloc(cells) }
        }
        let start = initial ?? config.ambient
        for j in 0..<nr {
            for i in 0..<nx { setConserved(i, j, start) }
        }
    }

    deinit {
        for set in [u, u0, w, fx, gr] {
            for pointer in set { pointer.deallocate() }
        }
        kind.deallocate()
        for pointer in visc { pointer.deallocate() }
    }

    // MARK: Access

    @inline(__always) private func index(_ i: Int, _ j: Int) -> Int { (j + 2) * stride + (i + 2) }

    func setConserved(_ i: Int, _ j: Int, _ s: RocketJetState) {
        let k = index(i, j)
        u[0][k] = s.rho
        u[1][k] = s.rho * s.u
        u[2][k] = s.rho * s.v
        u[3][k] = s.p / (gamma - 1) + 0.5 * s.rho * (s.u * s.u + s.v * s.v)
        u[4][k] = s.rho * s.exhaust
        u[5][k] = s.rho * s.igniter
    }

    /// Marks a cell as wall (slip, staircase) or back to fluid.
    func setSolid(_ i: Int, _ j: Int, _ solid: Bool = true) {
        kind[index(i, j)] = solid ? CellKind.solid.rawValue : CellKind.fluid.rawValue
        hasEmbeddedCells = true
    }

    /// Makes a cell hold `s` (reservoir or coupled inflow) until set again.
    func setFixed(_ i: Int, _ j: Int, _ s: RocketJetState) {
        kind[index(i, j)] = CellKind.fixed.rawValue
        setConserved(i, j, s)
        hasEmbeddedCells = true
    }

    func cellKind(_ i: Int, _ j: Int) -> CellKind {
        CellKind(rawValue: kind[index(i, j)]) ?? .fluid
    }

    func state(_ i: Int, _ j: Int) -> RocketJetState {
        let k = index(i, j)
        let rho = max(u[0][k], rhoFloor)
        let vx = u[1][k] / rho
        let vr = u[2][k] / rho
        let p = max(pFloor, (gamma - 1) * (u[3][k] - 0.5 * rho * (vx * vx + vr * vr)))
        return RocketJetState(
            rho: rho, u: vx, v: vr, p: p,
            exhaust: min(1, max(0, u[4][k] / rho)),
            igniter: min(1, max(0, u[5][k] / rho))
        )
    }

    // MARK: Time stepping

    /// Advances one SSP-RK2 step limited by the CFL number (and `maxDt`).
    /// Returns the step size.
    @discardableResult
    func step(maxDt: Double = .infinity) -> Double {
        let viscous = config.viscosity != .inviscid
        updatePrimitives()
        if viscous { computeViscousState() }
        var dt = Double(stableTimeStep())
        if viscous { dt = min(dt, viscousTimeStep()) }
        dt = min(dt, maxDt)
        guard dt > 0, dt.isFinite else { return 0 }
        for v in 0..<6 { u0[v].update(from: u[v], count: cellCount) }

        computeFluxes()
        if viscous { addViscousFluxes() }
        applyResidual(dt: Float(dt), blend: false)
        updatePrimitives()
        if viscous { computeViscousState() }
        computeFluxes()
        if viscous { addViscousFluxes() }
        applyResidual(dt: Float(dt), blend: true)

        time += dt
        steps += 1
        return dt
    }

    private func forEachRowChunk(_ rows: Int, _ body: (Range<Int>) -> Void) {
        let chunks = max(1, min(rows, ProcessInfo.processInfo.activeProcessorCount * 2))
        let per = (rows + chunks - 1) / chunks
        DispatchQueue.concurrentPerform(iterations: chunks) { c in
            let lo = c * per
            let hi = min(rows, lo + per)
            if lo < hi { body(lo..<hi) }
        }
    }

    /// Primitives for interior cells, then ghost cells from the boundary conditions.
    private func updatePrimitives() {
        let g = gamma, rf = rhoFloor, pf = pFloor
        let U = u, W = w, nx = nx
        forEachRowChunk(nr) { rows in
            for j in rows {
                var k = (j + 2) * self.stride + 2
                for _ in 0..<nx {
                    let rho = max(U[0][k], rf)
                    let vx = U[1][k] / rho
                    let vr = U[2][k] / rho
                    let kinetic = 0.5 * rho * (vx * vx + vr * vr)
                    var p = (g - 1) * (U[3][k] - kinetic)
                    if !(p > pf) {
                        p = pf
                        U[3][k] = p / (g - 1) + kinetic
                    }
                    if U[0][k] < rf { U[0][k] = rf }
                    W[0][k] = rho
                    W[1][k] = vx
                    W[2][k] = vr
                    W[3][k] = p
                    W[4][k] = min(1, max(0, U[4][k] / rho))
                    W[5][k] = min(1, max(0, U[5][k] / rho))
                    k += 1
                }
            }
        }
        fillGhosts()
    }

    private func writeGhost(_ k: Int, _ s: RocketJetState) {
        w[0][k] = s.rho; w[1][k] = s.u; w[2][k] = s.v; w[3][k] = s.p; w[4][k] = s.exhaust; w[5][k] = s.igniter
    }

    private func copyGhost(_ k: Int, from source: Int, negate component: Int? = nil) {
        for v in 0..<6 { w[v][k] = w[v][source] }
        if let component { w[component][k] = -w[component][k] }
    }

    /// Open far-field face: ambient gas at p∞ flows in, subsonic outflow
    /// leaves at p∞ (pressure outlet), supersonic outflow is extrapolated.
    /// `velocity` is the primitive index of the face-normal velocity and
    /// `outward` its sign for outflow. Without the fixed p∞ on subsonic
    /// outflow, zero-gradient faces let the still air drift to well above p∞
    /// and trap the pressure waves of the start-up.
    private func writeOpenGhost(_ k: Int, from interior: Int, velocity: Int, outward: Float) {
        let normal = w[velocity][interior] * outward
        if normal <= 0 {
            var s = config.ambient
            if velocity == 1 { s.u = w[1][interior] } else { s.v = w[2][interior] }
            writeGhost(k, s)
            return
        }
        copyGhost(k, from: interior)
        let sound = (gamma * max(pFloor, w[3][interior]) / max(rhoFloor, w[0][interior])).squareRoot()
        if normal < sound { w[3][k] = config.ambient.p }
    }

    private func fillGhosts() {
        // Left: nozzle inflow below the lip, wall (reflect u) above.
        for j in 0..<nr {
            for g in 1...2 {
                let k = index(-g, j)
                if config.farFieldLeftBoundary {
                    // Ambient air drawn in from upstream, or leaving at p∞.
                    writeOpenGhost(k, from: index(0, j), velocity: 1, outward: -1)
                } else if !config.reflectiveLeftBoundary, j < config.inflowRows {
                    var s = inflow
                    s.v += inflowRadialPerturbation[j]
                    writeGhost(k, s)
                } else {
                    copyGhost(k, from: index(g - 1, j), negate: 1)
                }
            }
            // Right: coupled per-row states, else zero gradient (planar tests)
            // or an open pressure outlet at p∞.
            for g in 0..<2 {
                if let states = rightBoundaryStates, j < states.count {
                    writeGhost(index(nx + g, j), states[j])
                } else if config.zeroGradientTop {
                    copyGhost(index(nx + g, j), from: index(nx - 1, j))
                } else {
                    writeOpenGhost(index(nx + g, j), from: index(nx - 1, j), velocity: 1, outward: 1)
                }
            }
        }
        // Axis (or bottom wall): mirror, reflect v. Top: far field.
        for i in -2..<(nx + 2) {
            for g in 1...2 {
                copyGhost(index(i, -g), from: index(i, g - 1), negate: 2)
            }
            let interior = index(i, nr - 1)
            for g in 0..<2 {
                let k = index(i, nr + g)
                if config.zeroGradientTop {
                    copyGhost(k, from: interior)
                } else {
                    // Entrainment: ambient gas flows in at p∞; outflow leaves at p∞.
                    writeOpenGhost(k, from: interior, velocity: 2, outward: 1)
                }
            }
        }
    }

    private func stableTimeStep() -> Float {
        let chunks = max(1, min(nr, ProcessInfo.processInfo.activeProcessorCount * 2))
        var maxima = [Float](repeating: 0, count: chunks)
        let per = (nr + chunks - 1) / chunks
        let W = w, g = gamma, nx = nx
        maxima.withUnsafeMutableBufferPointer { out in
            let outPointer = out.baseAddress!
            DispatchQueue.concurrentPerform(iterations: chunks) { c in
                var local: Float = 0
                let lo = c * per, hi = min(self.nr, lo + per)
                if lo < hi {
                    for j in lo..<hi {
                        var k = (j + 2) * self.stride + 2
                        for _ in 0..<nx {
                            if self.kind[k] != CellKind.solid.rawValue {
                                let c = (g * W[3][k] / W[0][k]).squareRoot()
                                let s = abs(W[1][k]) + abs(W[2][k]) + 2 * c
                                if s > local { local = s }
                            }
                            k += 1
                        }
                    }
                }
                outPointer[c] = local
            }
        }
        let fastest = maxima.max() ?? 0
        guard fastest > 0 else { return 0 }
        return Float(config.cfl) * dx / fastest
    }

    // MARK: Fluxes

    @inline(__always)
    private static func limitedSlope(_ a: Float, _ b: Float) -> Float {
        let ab = a * b
        return ab > 0 ? 2 * ab / (a + b) : 0
    }

    /// HLLC flux for one face. `n` is the normal and `t` the tangential velocity.
    /// Output order: mass, normal momentum, tangential momentum, energy, exhaust, igniter.
    @inline(__always)
    private static func hllc(
        _ rL: Float, _ nL: Float, _ tL: Float, _ pL: Float, _ aL: Float, _ bL: Float,
        _ rR: Float, _ nR: Float, _ tR: Float, _ pR: Float, _ aR: Float, _ bR: Float,
        gamma g: Float,
        _ out: inout (Float, Float, Float, Float, Float, Float)
    ) {
        let cL = (g * pL / rL).squareRoot()
        let cR = (g * pR / rR).squareRoot()
        let eL = pL / (g - 1) + 0.5 * rL * (nL * nL + tL * tL)
        let eR = pR / (g - 1) + 0.5 * rR * (nR * nR + tR * tR)
        let sL = min(nL - cL, nR - cR)
        let sR = max(nL + cL, nR + cR)

        if sL >= 0 {
            let m = rL * nL
            out = (m, m * nL + pL, m * tL, (eL + pL) * nL, m * aL, m * bL)
            return
        }
        if sR <= 0 {
            let m = rR * nR
            out = (m, m * nR + pR, m * tR, (eR + pR) * nR, m * aR, m * bR)
            return
        }
        let denominator = rL * (sL - nL) - rR * (sR - nR)
        let sStar = denominator != 0
            ? (pR - pL + rL * nL * (sL - nL) - rR * nR * (sR - nR)) / denominator
            : 0
        if sStar >= 0 {
            let m = rL * nL
            let factor = rL * (sL - nL) / (sL - sStar)
            let eStar = factor * (eL / rL + (sStar - nL) * (sStar + pL / (rL * (sL - nL))))
            out = (
                m + sL * (factor - rL),
                m * nL + pL + sL * (factor * sStar - rL * nL),
                m * tL + sL * (factor * tL - rL * tL),
                (eL + pL) * nL + sL * (eStar - eL),
                m * aL + sL * (factor * aL - rL * aL),
                m * bL + sL * (factor * bL - rL * bL)
            )
        } else {
            let m = rR * nR
            let factor = rR * (sR - nR) / (sR - sStar)
            let eStar = factor * (eR / rR + (sStar - nR) * (sStar + pR / (rR * (sR - nR))))
            out = (
                m + sR * (factor - rR),
                m * nR + pR + sR * (factor * sStar - rR * nR),
                m * tR + sR * (factor * tR - rR * tR),
                (eR + pR) * nR + sR * (eStar - eR),
                m * aR + sR * (factor * aR - rR * aR),
                m * bR + sR * (factor * bR - rR * bR)
            )
        }
    }

    /// Reconstructs left/right states at the face between cells k0 and k1
    /// (k_m = k0 - step, k_p = k1 + step) and evaluates the flux.
    @inline(__always)
    private func faceFlux(
        km: Int, k0: Int, k1: Int, kp: Int,
        normal: Int, tangential: Int,
        _ out: inout (Float, Float, Float, Float, Float, Float)
    ) {
        let W = w
        var left = (Float(0), Float(0), Float(0), Float(0), Float(0), Float(0))
        var right = left
        let solid = CellKind.solid.rawValue
        if hasEmbeddedCells {
            let s0 = kind[k0] == solid, s1 = kind[k1] == solid
            if s0 && s1 {
                out = (0, 0, 0, 0, 0, 0)
                return
            }
            if s0 || s1 {
                // Slip wall: Riemann problem against the mirrored fluid state.
                let f = s1 ? k0 : k1
                let fluid = (W[0][f], W[normal][f], W[tangential][f], W[3][f], W[4][f], W[5][f])
                let mirror = (fluid.0, -fluid.1, fluid.2, fluid.3, fluid.4, fluid.5)
                let (l, r) = s1 ? (fluid, mirror) : (mirror, fluid)
                Self.hllc(l.0, l.1, l.2, l.3, l.4, l.5, r.0, r.1, r.2, r.3, r.4, r.5, gamma: gamma, &out)
                return
            }
        }
        // Next to a wall the outer stencil point is not usable: first order on that side.
        let leftFlat = hasEmbeddedCells && kind[km] == solid
        let rightFlat = hasEmbeddedCells && kind[kp] == solid
        func recon(_ v: Int) -> (Float, Float) {
            let a = W[v][km], b = W[v][k0], c = W[v][k1], d = W[v][kp]
            let l = leftFlat ? b : b + 0.5 * Self.limitedSlope(b - a, c - b)
            let r = rightFlat ? c : c - 0.5 * Self.limitedSlope(c - b, d - c)
            return (l, r)
        }
        let rho = recon(0), vn = recon(normal), vt = recon(tangential), p = recon(3)
        let ex = recon(4), ig = recon(5)
        left = (rho.0, vn.0, vt.0, p.0, ex.0, ig.0)
        right = (rho.1, vn.1, vt.1, p.1, ex.1, ig.1)
        if !(left.0 > 0 && left.3 > 0 && right.0 > 0 && right.3 > 0) {
            // First order where the reconstruction would leave the physical range.
            left = (W[0][k0], W[normal][k0], W[tangential][k0], W[3][k0], W[4][k0], W[5][k0])
            right = (W[0][k1], W[normal][k1], W[tangential][k1], W[3][k1], W[4][k1], W[5][k1])
        }
        Self.hllc(left.0, left.1, left.2, left.3, left.4, left.5,
                  right.0, right.1, right.2, right.3, right.4, right.5,
                  gamma: gamma, &out)
    }

    private func computeFluxes() {
        let nx = nx, nr = nr, stride = stride
        let FX = fx, GR = gr
        // Axial faces: (nx + 1) per row.
        forEachRowChunk(nr) { rows in
            var f = (Float(0), Float(0), Float(0), Float(0), Float(0), Float(0))
            for j in rows {
                for i in 0...nx {
                    let k1 = self.index(i, j)
                    self.faceFlux(km: k1 - 2, k0: k1 - 1, k1: k1, kp: k1 + 1, normal: 1, tangential: 2, &f)
                    let o = j * (nx + 1) + i
                    FX[0][o] = f.0; FX[1][o] = f.1; FX[2][o] = f.2
                    FX[3][o] = f.3; FX[4][o] = f.4; FX[5][o] = f.5
                }
            }
        }
        // Radial faces: (nr + 1) rows of nx faces; face j lies between cells j-1 and j.
        forEachRowChunk(nr + 1) { rows in
            var f = (Float(0), Float(0), Float(0), Float(0), Float(0), Float(0))
            for j in rows {
                for i in 0..<nx {
                    let o = j * nx + i
                    if self.config.axisymmetric && j == 0 {
                        // Zero area on the axis; only the pressure source acts there.
                        GR[0][o] = 0; GR[1][o] = 0; GR[2][o] = 0
                        GR[3][o] = 0; GR[4][o] = 0; GR[5][o] = 0
                        continue
                    }
                    let k1 = self.index(i, j)
                    self.faceFlux(km: k1 - 2 * stride, k0: k1 - stride, k1: k1, kp: k1 + stride,
                                  normal: 2, tangential: 1, &f)
                    // Map back: f.1 is the radial (normal) momentum flux, f.2 the axial.
                    GR[0][o] = f.0; GR[1][o] = f.2; GR[2][o] = f.1
                    GR[3][o] = f.3; GR[4][o] = f.4; GR[5][o] = f.5
                }
            }
        }
    }

    /// Stage 1: U = U0 + dt·R(U).  Stage 2: U = ½U0 + ½(U + dt·R(U)).
    private func applyResidual(dt: Float, blend: Bool) {
        let nx = nx, h = dx, axisymmetric = config.axisymmetric
        let U = u, U0 = u0, W = w, FX = fx, GR = gr
        forEachRowChunk(nr) { rows in
            for j in rows {
                let rc: Float = axisymmetric ? (Float(j) + 0.5) * h : 1
                let rs: Float = axisymmetric ? Float(j) * h : 1
                let rn: Float = axisymmetric ? Float(j + 1) * h : 1
                let radialScale = 1 / (rc * h)
                let axialScale = 1 / h
                for i in 0..<nx {
                    let k = self.index(i, j)
                    if self.kind[k] != 0 { continue }
                    let east = j * (nx + 1) + i + 1, west = east - 1
                    let south = j * nx + i, north = south + nx
                    for v in 0..<6 {
                        var residual = -(FX[v][east] - FX[v][west]) * axialScale
                            - (rn * GR[v][north] - rs * GR[v][south]) * radialScale
                        if v == 2 && axisymmetric {
                            residual += (W[3][k] - (self.visc.isEmpty ? 0 : self.visc[V.hoop][k])) / rc
                        }
                        let updated = U[v][k] + dt * residual
                        U[v][k] = blend ? 0.5 * (U0[v][k] + updated) : updated
                    }
                }
            }
        }
    }

    // MARK: Viscous terms (optional)

    /// Sutherland's law (air constants; used for the exhaust as well) [Pa·s].
    static func sutherlandViscosity(_ t: Float) -> Float {
        let t = max(t, 20)
        return 1.716e-5 * pow(t / 273.15, 1.5) * (273.15 + 110.4) / (t + 110.4)
    }

    static let prandtl: Float = 0.72
    static let turbulentPrandtl: Float = 0.9
    static let schmidt: Float = 0.9
    static let smagorinskyConstant: Float = 0.17
    static let waleConstant: Float = 0.325

    private func isSolidCell(_ k: Int) -> Bool { kind[k] == CellKind.solid.rawValue }

    /// Cell-centre velocity gradients, molecular + subgrid viscosity and the
    /// hoop stress for every interior cell and the first ghost ring.
    private func computeViscousState() {
        let W = w, P = visc, h = dx, nx = nx, axisymmetric = config.axisymmetric
        let r = Float(config.gasConstant), g = gamma
        let cp = g * r / (g - 1)
        let model = config.viscosity
        let stride = stride
        forEachRowChunk(nr + 2) { rows in
            for jj in rows {
                let j = jj - 1
                for i in -1...nx {
                    let k = self.index(i, j)
                    if self.isSolidCell(k) {
                        for v in 0..<V.count { P[v][k] = 0 }
                        continue
                    }
                    // Central differences; one-sided next to walls.
                    let e = self.isSolidCell(k + 1) ? k : k + 1
                    let w = self.isSolidCell(k - 1) ? k : k - 1
                    let n = self.isSolidCell(k + stride) ? k : k + stride
                    let s = self.isSolidCell(k - stride) ? k : k - stride
                    let ix = Float(max(1, (e - w))), ir = Float(max(1, (n - s) / stride))
                    let ux = (W[1][e] - W[1][w]) / (ix * h), vx = (W[2][e] - W[2][w]) / (ix * h)
                    let ur = (W[1][n] - W[1][s]) / (ir * h), vr = (W[2][n] - W[2][s]) / (ir * h)
                    let rc = (Float(j) + 0.5) * h
                    let vt: Float = axisymmetric && j >= 0 ? W[2][k] / rc : 0
                    P[V.ux][k] = ux; P[V.ur][k] = ur; P[V.vx][k] = vx; P[V.vr][k] = vr
                    let rho = W[0][k]
                    let temperature = W[3][k] / (rho * r)
                    let muLam = Self.sutherlandViscosity(temperature)
                    var muT: Float = 0
                    let sxr = 0.5 * (ur + vx)
                    let ss = ux * ux + vr * vr + vt * vt + 2 * sxr * sxr
                    switch model {
                    case .smagorinsky:
                        let c = Self.smagorinskyConstant * h
                        muT = rho * c * c * (2 * ss).squareRoot()
                    case .wale:
                        // g = [[ux, ur, 0], [vx, vr, 0], [0, 0, v/r]]; Sd = sym(g²) − tr(g²)/3 · I.
                        let a11 = ux * ux + ur * vx, a12 = ux * ur + ur * vr
                        let a21 = vx * ux + vr * vx, a22 = vx * ur + vr * vr, a33 = vt * vt
                        let trace = (a11 + a22 + a33) / 3
                        let d11 = a11 - trace, d22 = a22 - trace, d33 = a33 - trace, d12 = 0.5 * (a12 + a21)
                        let sd = d11 * d11 + d22 * d22 + d33 * d33 + 2 * d12 * d12
                        let c = Self.waleConstant * h
                        muT = rho * c * c * pow(sd, 1.5) / (pow(ss, 2.5) + pow(sd, 1.25) + 1e-30)
                    case .laminar, .inviscid:
                        muT = 0
                    }
                    let mu = muLam + muT
                    P[V.mu][k] = mu
                    P[V.muT][k] = muT
                    P[V.kappa][k] = cp * (muLam / Self.prandtl + muT / Self.turbulentPrandtl)
                    let divergence = ux + vr + vt
                    P[V.hoop][k] = axisymmetric ? mu * (2 * vt - 2 / 3 * divergence) : 0
                }
            }
        }
    }

    /// Explicit diffusion limit: dt ≤ 0.2·h²·ρ / (μ · max(4/3, γ/Pr)).
    private func viscousTimeStep() -> Double {
        var worst: Float = 0
        let factor = max(4 / 3, gamma / Self.prandtl)
        for j in 0..<nr {
            for i in 0..<nx {
                let k = index(i, j)
                if isSolidCell(k) { continue }
                worst = max(worst, visc[V.mu][k] * factor / max(w[0][k], rhoFloor))
            }
        }
        guard worst > 0 else { return .infinity }
        return Double(0.2 * dx * dx / worst)
    }

    /// Subtracts the viscous / conductive / diffusive fluxes from the face fluxes.
    private func addViscousFluxes() {
        let W = w, P = visc, h = dx, nx = nx, nr = nr, stride = stride
        let r = Float(config.gasConstant), axisymmetric = config.axisymmetric
        let FX = fx, GR = gr
        @inline(__always) func temperature(_ k: Int) -> Float { W[3][k] / (W[0][k] * r) }
        // Axial faces.
        forEachRowChunk(nr) { rows in
            for j in rows {
                let rc = (Float(j) + 0.5) * h
                for i in 0...nx {
                    let k1 = self.index(i, j), k0 = k1 - 1
                    if self.isSolidCell(k0) || self.isSolidCell(k1) { continue }
                    let ux = (W[1][k1] - W[1][k0]) / h, vx = (W[2][k1] - W[2][k0]) / h
                    let ur = 0.5 * (P[V.ur][k0] + P[V.ur][k1]), vr = 0.5 * (P[V.vr][k0] + P[V.vr][k1])
                    let uf = 0.5 * (W[1][k0] + W[1][k1]), vf = 0.5 * (W[2][k0] + W[2][k1])
                    let vt: Float = axisymmetric ? vf / rc : 0
                    let mu = 0.5 * (P[V.mu][k0] + P[V.mu][k1])
                    let kappa = 0.5 * (P[V.kappa][k0] + P[V.kappa][k1])
                    let diffusion = mu / Self.schmidt
                    let div = ux + vr + vt
                    let txx = mu * (2 * ux - 2 / 3 * div), txr = mu * (ur + vx)
                    let tx = (temperature(k1) - temperature(k0)) / h
                    let o = j * (nx + 1) + i
                    FX[1][o] -= txx
                    FX[2][o] -= txr
                    FX[3][o] -= uf * txx + vf * txr + kappa * tx
                    FX[4][o] -= diffusion * (W[4][k1] - W[4][k0]) / h
                    FX[5][o] -= diffusion * (W[5][k1] - W[5][k0]) / h
                }
            }
        }
        // Radial faces (the axis face has zero area).
        forEachRowChunk(nr + 1) { rows in
            for j in rows where j > 0 || !axisymmetric {
                let rf = Float(j) * h
                for i in 0..<nx {
                    let k1 = self.index(i, j), k0 = k1 - stride
                    if self.isSolidCell(k0) || self.isSolidCell(k1) { continue }
                    let vr = (W[2][k1] - W[2][k0]) / h, ur = (W[1][k1] - W[1][k0]) / h
                    let ux = 0.5 * (P[V.ux][k0] + P[V.ux][k1]), vx = 0.5 * (P[V.vx][k0] + P[V.vx][k1])
                    let uf = 0.5 * (W[1][k0] + W[1][k1]), vf = 0.5 * (W[2][k0] + W[2][k1])
                    let vt: Float = axisymmetric ? vf / max(rf, 1e-12) : 0
                    let mu = 0.5 * (P[V.mu][k0] + P[V.mu][k1])
                    let kappa = 0.5 * (P[V.kappa][k0] + P[V.kappa][k1])
                    let diffusion = mu / Self.schmidt
                    let div = ux + vr + vt
                    let trr = mu * (2 * vr - 2 / 3 * div), txr = mu * (ur + vx)
                    let tr = (temperature(k1) - temperature(k0)) / h
                    let o = j * nx + i
                    // GR[1] is axial momentum, GR[2] radial (see computeFluxes).
                    GR[1][o] -= txr
                    GR[2][o] -= trr
                    GR[3][o] -= uf * txr + vf * trr + kappa * tr
                    GR[4][o] -= diffusion * (W[4][k1] - W[4][k0]) / h
                    GR[5][o] -= diffusion * (W[5][k1] - W[5][k0]) / h
                }
            }
        }
    }

    /// Mean subgrid / molecular viscosity ratio μt/μ over fluid cells (diagnostics).
    var meanEddyViscosityRatio: Double {
        guard !visc.isEmpty else { return 0 }
        var sum = 0.0, count = 0
        for j in 0..<nr {
            for i in 0..<nx {
                let k = index(i, j)
                if isSolidCell(k) { continue }
                let mu = visc[V.mu][k], muT = visc[V.muT][k]
                sum += Double(muT / max(mu - muT, 1e-12)); count += 1
            }
        }
        return count > 0 ? sum / Double(count) : 0
    }

    // MARK: Fields for output

    /// Calls `body(i, j, state)` for every interior cell (row by row).
    func forEachCell(_ body: (Int, Int, RocketJetState) -> Void) {
        for j in 0..<nr {
            for i in 0..<nx { body(i, j, state(i, j)) }
        }
    }

    /// Relative density gradient |∇ρ|·Δx/ρ (numerical schlieren) at a cell.
    func relativeDensityGradient(_ i: Int, _ j: Int) -> Float {
        let k = index(i, j)
        let solid = CellKind.solid.rawValue
        if kind[k] == solid { return 0 }
        var ie = min(i + 1, nx - 1), iw = max(i - 1, 0)
        var jn = min(j + 1, nr - 1), js = max(j - 1, 0)
        if kind[index(ie, j)] == solid { ie = i }
        if kind[index(iw, j)] == solid { iw = i }
        if kind[index(i, jn)] == solid { jn = j }
        if kind[index(i, js)] == solid { js = j }
        let ddx = (u[0][index(ie, j)] - u[0][index(iw, j)]) / Float(max(1, ie - iw))
        let ddr = (u[0][index(i, jn)] - u[0][index(i, js)]) / Float(max(1, jn - js))
        return (ddx * ddx + ddr * ddr).squareRoot() / max(u[0][k], rhoFloor)
    }
}

/// Viscosity treatment of the jet / nozzle solver.
enum RocketJetViscosityModel: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Euler equations; the numerical dissipation of the scheme acts as implicit LES.
    case inviscid
    /// Navier–Stokes with Sutherland viscosity, Fourier conduction (Pr 0.72) and tracer diffusion.
    case laminar
    /// Laminar terms plus Smagorinsky subgrid viscosity (Cs = 0.17, Δ = cell size).
    case smagorinsky
    /// Laminar terms plus WALE subgrid viscosity (Cw = 0.325), which vanishes in pure shear near walls.
    case wale

    var id: String { rawValue }
}
