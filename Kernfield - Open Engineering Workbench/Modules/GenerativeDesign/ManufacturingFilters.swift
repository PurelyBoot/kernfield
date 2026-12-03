//
//  ManufacturingFilters.swift
//  Kernfield - Open Engineering Workbench
//
//  Differentiable maps from design variables to element densities. Each map
//  has a forward pass and its adjoint (dF/dinput from dF/doutput), so the
//  optimiser's sensitivities stay exact through the manufacturing filters.
//

import Foundation
import simd

/// Linear cone-weight density filter ρ̃ᵢ = Σⱼ wᵢⱼ xⱼ / Σⱼ wᵢⱼ, wᵢⱼ = max(0, r − dᵢⱼ),
/// over the points of a regular grid where `mask` is true (Bruns & Tortorelli).
struct DensityFilter: Sendable {
    let count: Int
    private let rowStart: [Int]
    private let columns: [Int32]
    /// Normalised weights (each row sums to 1).
    private let weights: [Double]

    /// - Parameters:
    ///   - dims: grid size (use 1 for unused axes).
    ///   - spacing: cell size per axis (mm).
    init(dims: SIMD3<Int>, spacing: SIMD3<Double>, radius: Double, mask: [Bool]) {
        count = dims.x * dims.y * dims.z
        let reach = SIMD3<Int>((0..<3).map { axis in dims[axis] > 1 ? max(0, Int(ceil(radius / spacing[axis])) - 1) : 0 })
        var starts = [0]
        var cols: [Int32] = []
        var w: [Double] = []
        starts.reserveCapacity(count + 1)
        for z in 0..<dims.z {
            for y in 0..<dims.y {
                for x in 0..<dims.x {
                    let i = (z * dims.y + y) * dims.x + x
                    if mask[i] {
                        var rowWeights: [(Int32, Double)] = []
                        for kz in max(0, z - reach.z)...min(dims.z - 1, z + reach.z) {
                            for ky in max(0, y - reach.y)...min(dims.y - 1, y + reach.y) {
                                for kx in max(0, x - reach.x)...min(dims.x - 1, x + reach.x) {
                                    let j = (kz * dims.y + ky) * dims.x + kx
                                    guard mask[j] else { continue }
                                    let d = SIMD3(Double(kx - x), Double(ky - y), Double(kz - z)) * spacing
                                    let weight = radius - simd_length(d)
                                    if weight > 0 { rowWeights.append((Int32(j), weight)) }
                                }
                            }
                        }
                        let sum = rowWeights.reduce(0) { $0 + $1.1 }
                        for (j, weight) in rowWeights {
                            cols.append(j)
                            w.append(weight / sum)
                        }
                    }
                    starts.append(cols.count)
                }
            }
        }
        rowStart = starts
        columns = cols
        weights = w
    }

    func apply(_ x: [Double]) -> [Double] {
        var out = x
        for i in 0..<count where rowStart[i + 1] > rowStart[i] {
            var s = 0.0
            for k in rowStart[i]..<rowStart[i + 1] { s += weights[k] * x[Int(columns[k])] }
            out[i] = s
        }
        return out
    }

    /// Adjoint: given dF/dρ̃ returns dF/dx (points outside the mask pass through).
    func adjoint(_ g: [Double]) -> [Double] {
        var out = [Double](repeating: 0, count: count)
        for i in 0..<count {
            if rowStart[i + 1] == rowStart[i] { out[i] += g[i]; continue }
            for k in rowStart[i]..<rowStart[i + 1] { out[Int(columns[k])] += weights[k] * g[i] }
        }
        return out
    }
}

/// Smoothed Heaviside projection (Wang, Lazarov & Sigmund 2011), threshold η.
struct HeavisideProjection: Sendable {
    var beta: Double
    var eta: Double = 0.5

    func apply(_ x: Double) -> Double {
        guard beta > 1e-6 else { return x }
        let denominator = tanh(beta * eta) + tanh(beta * (1 - eta))
        return (tanh(beta * eta) + tanh(beta * (x - eta))) / denominator
    }

    func derivative(_ x: Double) -> Double {
        guard beta > 1e-6 else { return 1 }
        let denominator = tanh(beta * eta) + tanh(beta * (1 - eta))
        let t = tanh(beta * (x - eta))
        return beta * (1 - t * t) / denominator
    }
}

/// Index geometry of a grid seen along one axis: layers along `axis` and a
/// 2-D in-plane grid (u, v) of columns.
struct AxisLayout: Sendable {
    let dims: SIMD3<Int>
    let axis: Int
    /// +1: layer 0 sits at the low end of the axis.
    let sign: Int
    let uAxis: Int
    let vAxis: Int

    init(dims: SIMD3<Int>, axis: Int, sign: Int) {
        self.dims = dims
        self.axis = axis
        self.sign = sign >= 0 ? 1 : -1
        uAxis = axis == 0 ? 1 : 0
        vAxis = axis == 2 ? 1 : 2
    }

    var layerCount: Int { dims[axis] }
    var columnDims: SIMD2<Int> { SIMD2(dims[uAxis], dims[vAxis]) }
    var columnCount: Int { dims[uAxis] * dims[vAxis] }

    /// Grid element of layer `layer` (0 = start side) in column (u, v).
    func element(layer: Int, u: Int, v: Int) -> Int {
        var p = SIMD3<Int>(0, 0, 0)
        p[axis] = sign > 0 ? layer : dims[axis] - 1 - layer
        p[uAxis] = u
        p[vAxis] = v
        return (p.z * dims.y + p.y) * dims.x + p.x
    }

    func column(u: Int, v: Int) -> Int { v * dims[uAxis] + u }

    /// (layer, u, v) of a grid element.
    func coordinates(of e: Int) -> (layer: Int, u: Int, v: Int) {
        let x = e % dims.x, y = (e / dims.x) % dims.y, z = e / (dims.x * dims.y)
        let p = SIMD3(x, y, z)
        let q = p[axis]
        return (sign > 0 ? q : dims[axis] - 1 - q, p[uAxis], p[vAxis])
    }
}

// MARK: - SLM / LPBF overhang

/// Layer-wise AM filter (Langelaar 2016/2017): an element can only be printed
/// as solid as the smooth maximum of its supporting elements in the layer
/// below. The support stencil follows the self-supporting angle.
struct OverhangFilter: Sendable {
    let layout: AxisLayout
    /// In-plane offsets (du, dv) of the supporting elements below.
    let stencil: [SIMD2<Int>]
    /// Elements printed regardless (preserved faces, they get their own supports).
    let fixedSolid: [Bool]
    var p: Double = 40
    var xi0: Double = 0.5
    var epsilon: Double = 1e-4

    init(dims: SIMD3<Int>, cell: SIMD3<Double>, buildDirection: GridAxisDirection, overhangAngleDegrees: Double, fixedSolid: [Bool]) {
        layout = AxisLayout(dims: dims, axis: buildDirection.axis, sign: buildDirection.sign)
        stencil = Self.stencil(cell: cell, layout: layout, overhangAngleDegrees: overhangAngleDegrees)
        self.fixedSolid = fixedSolid
    }

    /// Offsets within the horizontal reach h / tan α of one layer of height h.
    static func stencil(cell: SIMD3<Double>, layout: AxisLayout, overhangAngleDegrees: Double) -> [SIMD2<Int>] {
        let angle = min(89, max(1, overhangAngleDegrees)) * .pi / 180
        let reach = cell[layout.axis] / tan(angle)
        let hu = cell[layout.uAxis], hv = cell[layout.vAxis]
        let nu = Int(floor(reach / hu + 1e-9)), nv = Int(floor(reach / hv + 1e-9))
        var result: [SIMD2<Int>] = []
        for dv in -nv...nv {
            for du in -nu...nu {
                let d = hypot(Double(du) * hu, Double(dv) * hv)
                if d <= reach + 1e-9 { result.append(SIMD2(du, dv)) }
            }
        }
        return result
    }

    private var q: Double { p + log(Double(stencil.count)) / log(xi0) }

    private func smin(_ x: Double, _ s: Double) -> Double {
        0.5 * (x + s - ((x - s) * (x - s) + epsilon).squareRoot() + epsilon.squareRoot())
    }

    /// Printed densities ξ and the intermediate supports Ξ.
    private func forward(_ rho: [Double]) -> (xi: [Double], support: [Double]) {
        var xi = rho
        var support = [Double](repeating: 1, count: rho.count)
        let cd = layout.columnDims
        let exponent = 1 / q
        for layer in 0..<layout.layerCount {
            for v in 0..<cd.y {
                for u in 0..<cd.x {
                    let e = layout.element(layer: layer, u: u, v: v)
                    if fixedSolid[e] { xi[e] = 1; continue }
                    guard layer > 0 else { xi[e] = rho[e]; continue }
                    var sum = 0.0
                    for o in stencil {
                        let uu = u + o.x, vv = v + o.y
                        guard uu >= 0, vv >= 0, uu < cd.x, vv < cd.y else { continue }
                        sum += pow(max(xi[layout.element(layer: layer - 1, u: uu, v: vv)], 0), p)
                    }
                    let s = pow(sum, exponent)
                    support[e] = s
                    xi[e] = smin(rho[e], s)
                }
            }
        }
        return (xi, support)
    }

    func apply(_ rho: [Double]) -> [Double] { forward(rho).xi }

    /// dF/dρ from dF/dξ (reverse sweep from the top layer down).
    func adjoint(_ rho: [Double], _ gradient: [Double]) -> [Double] {
        let (xi, support) = forward(rho)
        var lambda = gradient
        var out = [Double](repeating: 0, count: rho.count)
        let cd = layout.columnDims
        let exponent = 1 / q
        for layer in stride(from: layout.layerCount - 1, through: 0, by: -1) {
            for v in 0..<cd.y {
                for u in 0..<cd.x {
                    let e = layout.element(layer: layer, u: u, v: v)
                    if fixedSolid[e] { continue }
                    guard layer > 0 else { out[e] = lambda[e]; continue }
                    let x = rho[e], s = support[e]
                    let root = ((x - s) * (x - s) + epsilon).squareRoot()
                    out[e] = lambda[e] * 0.5 * (1 - (x - s) / root)
                    let dSupport = lambda[e] * 0.5 * (1 + (x - s) / root)
                    guard dSupport != 0, s > 0 else { continue }
                    let sum = pow(s, q)
                    // ∂Ξ/∂ξⱼ = (P/Q) ξⱼ^(P−1) (Σ ξᵖ)^(1/Q − 1)
                    let common = (p / q) * pow(sum, exponent - 1)
                    for o in stencil {
                        let uu = u + o.x, vv = v + o.y
                        guard uu >= 0, vv >= 0, uu < cd.x, vv < cd.y else { continue }
                        let j = layout.element(layer: layer - 1, u: uu, v: vv)
                        let value = max(xi[j], 0)
                        guard value > 0 else { continue }
                        lambda[j] += dSupport * common * pow(value, p - 1)
                    }
                }
            }
        }
        return out
    }

    /// Solid elements of a binary field that rest on nothing within the angle
    /// (excluding the first layer and, unless asked, fixed elements).
    func unsupportedElements(_ solid: [Bool], includingFixed: Bool = false) -> [Int] {
        var result: [Int] = []
        let cd = layout.columnDims
        for layer in 1..<max(1, layout.layerCount) {
            for v in 0..<cd.y {
                for u in 0..<cd.x {
                    let e = layout.element(layer: layer, u: u, v: v)
                    guard solid[e], includingFixed || !fixedSolid[e] else { continue }
                    let supported = stencil.contains { o in
                        let uu = u + o.x, vv = v + o.y
                        guard uu >= 0, vv >= 0, uu < cd.x, vv < cd.y else { return false }
                        return solid[layout.element(layer: layer - 1, u: uu, v: vv)]
                    }
                    if !supported { result.append(e) }
                }
            }
        }
        return result
    }

    /// Removes unsupported solid elements layer by layer from the build plate up.
    func printableSweep(_ solid: [Bool]) -> [Bool] {
        var out = solid
        let cd = layout.columnDims
        for layer in 1..<max(1, layout.layerCount) {
            for v in 0..<cd.y {
                for u in 0..<cd.x {
                    let e = layout.element(layer: layer, u: u, v: v)
                    guard out[e], !fixedSolid[e] else { continue }
                    let supported = stencil.contains { o in
                        let uu = u + o.x, vv = v + o.y
                        guard uu >= 0, vv >= 0, uu < cd.x, vv < cd.y else { return false }
                        return out[layout.element(layer: layer - 1, u: uu, v: vv)]
                    }
                    if !supported { out[e] = false }
                }
            }
        }
        return out
    }
}

// MARK: - 5-axis accessibility

/// Tool accessibility on the grid: a void element is reachable from tool
/// direction t when every element further along t is void as well. The
/// projected density is ρᵢ = min over allowed t of max over the ray from i
/// along t (Langelaar-style visibility filter with sub-gradients).
struct AccessibilityFilter: Sendable {
    let dims: SIMD3<Int>
    /// Allowed tool directions (pointing from the part towards the spindle).
    let directions: [SIMD3<Int>]

    init(dims: SIMD3<Int>, directions: [SIMD3<Int>]) {
        self.dims = dims
        self.directions = directions
    }

    /// The 26 grid directions within the allowed set around `mainAxis`.
    static func directions(mainAxis: GridAxisDirection, approach: MillingApproachSet, coneHalfAngleDegrees: Double) -> [SIMD3<Int>] {
        let main = SIMD3<Double>(mainAxis.vector)
        var result: [SIMD3<Int>] = []
        for z in -1...1 {
            for y in -1...1 {
                for x in -1...1 where !(x == 0 && y == 0 && z == 0) {
                    let t = SIMD3(x, y, z)
                    let cosine = simd_dot(simd_normalize(SIMD3<Double>(t)), main)
                    switch approach {
                    case .hemisphere:
                        if cosine >= -1e-9 { result.append(t) }
                    case .cone:
                        let limit = cos(min(90, max(0, coneHalfAngleDegrees)) * .pi / 180)
                        if cosine >= limit - 1e-9 { result.append(t) }
                    }
                }
            }
        }
        return result
    }

    private func index(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * dims.y + y) * dims.x + x }

    /// Blocking field along `t` and the element that determines it.
    private func ray(_ rho: [Double], _ t: SIMD3<Int>) -> (value: [Double], argmax: [Int32]) {
        var value = [Double](repeating: 0, count: rho.count)
        var arg = [Int32](repeating: -1, count: rho.count)
        let xs = t.x > 0 ? Array((0..<dims.x).reversed()) : Array(0..<dims.x)
        let ys = t.y > 0 ? Array((0..<dims.y).reversed()) : Array(0..<dims.y)
        let zs = t.z > 0 ? Array((0..<dims.z).reversed()) : Array(0..<dims.z)
        for z in zs {
            for y in ys {
                for x in xs {
                    let i = index(x, y, z)
                    let nx = x + t.x, ny = y + t.y, nz = z + t.z
                    if nx >= 0, ny >= 0, nz >= 0, nx < dims.x, ny < dims.y, nz < dims.z {
                        let j = index(nx, ny, nz)
                        if value[j] > rho[i] {
                            value[i] = value[j]; arg[i] = arg[j]
                            continue
                        }
                    }
                    value[i] = rho[i]; arg[i] = Int32(i)
                }
            }
        }
        return (value, arg)
    }

    private func forward(_ rho: [Double]) -> (value: [Double], source: [Int32]) {
        var best = [Double](repeating: .infinity, count: rho.count)
        var source = [Int32](repeating: -1, count: rho.count)
        for t in directions {
            let r = ray(rho, t)
            for i in rho.indices where r.value[i] < best[i] {
                best[i] = r.value[i]
                source[i] = r.argmax[i]
            }
        }
        if directions.isEmpty { return (rho, (0..<rho.count).map { Int32($0) }) }
        return (best, source)
    }

    func apply(_ rho: [Double]) -> [Double] { forward(rho).value }

    func adjoint(_ rho: [Double], _ gradient: [Double]) -> [Double] {
        let source = forward(rho).source
        var out = [Double](repeating: 0, count: rho.count)
        for i in rho.indices where source[i] >= 0 { out[Int(source[i])] += gradient[i] }
        return out
    }

    /// Void elements of a binary field that no allowed direction reaches.
    func inaccessibleVoids(_ solid: [Bool], consider: [Bool]) -> [Int] {
        let projected = apply(solid.map { $0 ? 1 : 0 })
        return solid.indices.filter { !solid[$0] && consider[$0] && projected[$0] > 0.5 }
    }
}

// MARK: - 3-axis band chains

/// Material of a 3-axis part as stacked bands along the tool axis. Within one
/// column, a band may only hold material if the bands between it and the
/// chain's root do (ρₖ = Πⱼ≤ₖ yⱼ), so every pocket opens towards the tool.
struct MillingBandLayout: Sendable {
    struct Band: Sendable {
        /// Layer range [start, end) counted from the far side of the tool.
        var start: Int
        var end: Int
        /// Chain the band belongs to, its position from the root outwards.
        var chain: Int
        var position: Int
    }

    let layout: AxisLayout
    /// Layers that stay solid (floor / web).
    let solidLayers: Range<Int>?
    let bands: [Band]

    init(dims: SIMD3<Int>, cell: SIMD3<Double>, toolAxis: GridAxisDirection, strategy: MillingPocketStrategy,
         floorMillimetres: Double, depthStepMillimetres: Double) {
        // Layer 0 lies on the side away from the tool.
        layout = AxisLayout(dims: dims, axis: toolAxis.axis, sign: toolAxis.sign)
        let n = layout.layerCount
        let h = cell[toolAxis.axis]
        let floor = min(max(0, Int((floorMillimetres / h).rounded())), max(0, n - 1))
        let step = max(1, Int((depthStepMillimetres / h).rounded()))
        var bands: [Band] = []
        switch strategy {
        case .throughPockets:
            solidLayers = nil
            bands = [Band(start: 0, end: n, chain: 0, position: 0)]
        case .pocketsWithFloor:
            let f = max(1, floor)
            solidLayers = n > 1 ? 0..<f : nil
            bands = n > 1 ? [Band(start: f, end: n, chain: 0, position: 0)] : [Band(start: 0, end: n, chain: 0, position: 0)]
        case .steppedPockets:
            let f = floor
            solidLayers = f > 0 ? 0..<f : nil
            var start = f, position = 0
            while start < n {
                let end = min(n, start + step)
                bands.append(Band(start: start, end: end, chain: 0, position: position))
                start = end
                position += 1
            }
        case .bothSides:
            let mid = n / 2
            let half = floor / 2
            let low = max(0, mid - half), high = min(n, mid + (floor - half))
            solidLayers = high > low ? low..<high : nil
            if high < n { bands.append(Band(start: high, end: n, chain: 0, position: 0)) }
            if low > 0 { bands.append(Band(start: 0, end: low, chain: 1, position: 0)) }
        }
        self.bands = bands
    }

    func band(ofLayer layer: Int) -> Int? {
        bands.firstIndex { layer >= $0.start && layer < $0.end }
    }

    /// Bands of the same chain from the root up to and including `band`.
    func chainPrefix(_ band: Int) -> [Int] {
        let b = bands[band]
        return bands.indices.filter { bands[$0].chain == b.chain && bands[$0].position <= b.position }
    }
}
