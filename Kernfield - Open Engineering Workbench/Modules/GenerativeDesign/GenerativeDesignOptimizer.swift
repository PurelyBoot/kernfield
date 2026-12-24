//
//  GenerativeDesignOptimizer.swift
//  Kernfield - Open Engineering Workbench
//
//  Density-based topology optimisation (SIMP, compliance minimisation under
//  a volume constraint, optimality-criteria update) on a voxel grid. Design
//  variables reach the finite elements through a chain of filters:
//
//      x → (band chain) → density filter → Heaviside → manufacturing filter → ρ
//
//  The volume bisection of the OC update evaluates the whole chain, so the
//  volume constraint holds for the manufacturable field ρ, not for x.
//

import Foundation

/// Solves one state for given element moduli and returns the compliance Fᵀu
/// and uₑᵀKₑ⁰uₑ per element (energies for unit modulus).
protocol ComplianceEvaluator: AnyObject {
    func evaluate(moduli: [Double]) -> (compliance: Double, energies: [Double])
}

/// Adapter of the voxel solver that warm-starts each solve with the last
/// displacement. Moduli arrive relative to E0; energies are returned per unit
/// relative modulus (E0·uₑᵀKₑ⁰uₑ), so dC/dÊ = −energy.
final class VoxelComplianceEvaluator: ComplianceEvaluator {
    let solver: VoxelHexSolver
    let youngsModulus: Double
    private(set) var lastSolution: VoxelHexSolution?
    private(set) var totalIterations = 0
    var tolerance: Double

    init(solver: VoxelHexSolver, youngsModulus: Double, tolerance: Double = 1e-6) {
        self.solver = solver
        self.youngsModulus = youngsModulus
        self.tolerance = tolerance
    }

    func evaluate(moduli: [Double]) -> (compliance: Double, energies: [Double]) {
        let scaled = moduli.map { $0 * youngsModulus }
        let solution = solver.solve(moduli: scaled, initial: lastSolution?.displacement, tolerance: tolerance)
        lastSolution = solution
        totalIterations += solution.iterations
        let energies = solver.elementEnergies(solution.displacement).map { $0 * youngsModulus }
        return (solution.compliance, energies)
    }
}

/// How design variables become element densities.
enum DesignChain: Sendable {
    /// One variable per element, then an optional manufacturing projection.
    case free(projection: FreeProjection)
    /// One variable per (band, column) of a 3-axis part.
    case bands(MillingBandLayout)

    enum FreeProjection: Sendable {
        case none
        case overhang(OverhangFilter)
        case accessibility(AccessibilityFilter)
    }
}

struct TopologyOptimizationIterate: Sendable, Equatable {
    var iteration: Int
    /// Compliance Fᵀu [J].
    var compliance: Double
    /// Solid fraction of the designable volume of the manufacturable field.
    var volumeFraction: Double
    var change: Double
    var beta: Double
}

struct DensityOptimizationOptions: Sendable {
    var volumeFraction: Double
    var penalty: Double = 3
    var filterRadius: Double
    var maxIterations: Int = 60
    var move: Double = 0.2
    var minimumStiffnessRatio: Double = 1e-9
    /// Heaviside β schedule: start, factor, ceiling, iterations between steps. 0 = no projection.
    var betaStart: Double = 0
    var betaFactor: Double = 2
    var betaMax: Double = 8
    var betaInterval: Int = 20
    var convergenceTolerance: Double = 0.01
    /// OC bisection end criterion (l2 − l1)/(l1 + l2).
    var bisectionTolerance: Double = 1e-3
    var localVolume: LocalVolumeLimit? = nil
    /// Partner of every variable for a mirror-symmetric result (free chain only).
    var mirror: [Int]? = nil
}

/// Upper bound on the material share in a neighbourhood of every element.
/// Walls and thick members split into a network of struts, like trabecular
/// bone (idea: Wu et al. 2018, "Infill optimization"). Applied as a growing
/// penalty on the sensitivities, so small violations remain.
struct LocalVolumeLimit: Sendable {
    /// Neighbourhood radius, same unit as the grid spacing.
    var radius: Double
    /// Largest material share in the neighbourhood (0…1).
    var limit: Double
    /// Penalty weight relative to the stiffness sensitivities at full strength.
    var weight: Double = 10

    /// Strength over the run (progress 0…1): grows while the layout forms, then
    /// fades so the finished struts settle on stiffness alone.
    static func strength(progress t: Double) -> Double {
        t < 0.4 ? t / 0.4 : (t < 0.7 ? 1 : max(0.1, 1 - 0.9 * (t - 0.7) / 0.3))
    }
}

/// Grid, masks and the chain from variables to densities.
final class DensityParametrization: @unchecked Sendable {
    let dims: SIMD3<Int>
    let spacing: SIMD3<Double>
    let designable: [Bool]
    let passiveSolid: [Bool]
    let chain: DesignChain
    let designableCount: Int
    private(set) var variableCount = 0
    private(set) var lower: [Double] = []
    private(set) var upper: [Double] = []

    // Free chain
    private var elementFilter: DensityFilter?
    // Band chain: variable of (band, column), forced-solid entries, one filter per band.
    private var bandVariable: [[Int]] = []
    private var bandForced: [[Bool]] = []
    private var bandFilters: [DensityFilter] = []

    var elementCount: Int { dims.x * dims.y * dims.z }

    init(dims: SIMD3<Int>, spacing: SIMD3<Double>, designable: [Bool], passiveSolid: [Bool], chain: DesignChain, filterRadius: Double) {
        self.dims = dims
        self.spacing = spacing
        self.designable = designable
        self.passiveSolid = passiveSolid
        self.chain = chain
        designableCount = max(1, designable.filter { $0 }.count)
        switch chain {
        case .free:
            variableCount = elementCount
            lower = designable.indices.map { designable[$0] ? 0 : (passiveSolid[$0] ? 1 : 0) }
            upper = designable.indices.map { designable[$0] ? 1 : (passiveSolid[$0] ? 1 : 0) }
            elementFilter = DensityFilter(dims: dims, spacing: spacing, radius: filterRadius, mask: designable)
        case .bands(let bands):
            let layout = bands.layout
            let columns = layout.columnCount
            bandVariable = Array(repeating: Array(repeating: -1, count: columns), count: bands.bands.count)
            bandForced = Array(repeating: Array(repeating: false, count: columns), count: bands.bands.count)
            var hasDesign = Array(repeating: Array(repeating: false, count: columns), count: bands.bands.count)
            let cd = layout.columnDims
            for v in 0..<cd.y {
                for u in 0..<cd.x {
                    let c = layout.column(u: u, v: v)
                    for layer in 0..<layout.layerCount {
                        let e = layout.element(layer: layer, u: u, v: v)
                        guard let b = bands.band(ofLayer: layer) else { continue }
                        if designable[e] { hasDesign[b][c] = true }
                        if passiveSolid[e] {
                            for j in bands.chainPrefix(b) { bandForced[j][c] = true }
                        }
                    }
                }
            }
            for b in bands.bands.indices {
                for c in 0..<columns where hasDesign[b][c] || bandForced[b][c] {
                    bandVariable[b][c] = variableCount
                    variableCount += 1
                    let forced = bandForced[b][c]
                    lower.append(forced ? 1 : 0)
                    upper.append(1)
                }
                let mask = (0..<columns).map { bandVariable[b][$0] >= 0 }
                let s2 = SIMD3(spacing[layout.uAxis], spacing[layout.vAxis], 1)
                bandFilters.append(DensityFilter(dims: SIMD3(cd.x, cd.y, 1), spacing: s2, radius: filterRadius, mask: mask))
            }
        }
    }

    func initialVariables(volumeFraction: Double) -> [Double] {
        switch chain {
        case .free:
            return (0..<variableCount).map { designable[$0] ? volumeFraction : lower[$0] }
        case .bands(let bands):
            var x = [Double](repeating: volumeFraction, count: variableCount)
            for b in bands.bands.indices {
                let length = Double(bands.chainPrefix(b).count)
                let start = pow(volumeFraction, 1 / max(1, length))
                for c in bandVariable[b].indices where bandVariable[b][c] >= 0 {
                    x[bandVariable[b][c]] = bandForced[b][c] ? 1 : start
                }
            }
            return x
        }
    }

    // MARK: Band chain helpers

    /// Projected band values ŷ[b][c] (filter + Heaviside, forced entries = 1).
    private func bandValues(_ x: [Double], heaviside: HeavisideProjection) -> [[Double]] {
        guard case .bands(let bands) = chain else { return [] }
        let columns = bands.layout.columnCount
        var result: [[Double]] = []
        for b in bands.bands.indices {
            var raw = [Double](repeating: 0, count: columns)
            for c in 0..<columns where bandVariable[b][c] >= 0 { raw[c] = x[bandVariable[b][c]] }
            var filtered = bandFilters[b].apply(raw)
            for c in 0..<columns {
                if bandVariable[b][c] < 0 { filtered[c] = 0; continue }
                filtered[c] = bandForced[b][c] ? 1 : heaviside.apply(filtered[c])
            }
            result.append(filtered)
        }
        return result
    }

    /// Product of the chain prefix ρ[b][c].
    private func chainDensities(_ y: [[Double]], bands: MillingBandLayout) -> [[Double]] {
        bands.bands.indices.map { b in
            let prefix = bands.chainPrefix(b)
            return y[b].indices.map { c in prefix.reduce(1.0) { $0 * y[$1][c] } }
        }
    }

    /// Band densities of the current variables (for post-processing).
    func bandDensities(_ x: [Double], beta: Double) -> [[Double]] {
        guard case .bands(let bands) = chain else { return [] }
        return chainDensities(bandValues(x, heaviside: HeavisideProjection(beta: beta)), bands: bands)
    }

    // MARK: Forward / adjoint

    /// Element densities of the manufacturable field (passive = 1, outside the mesh = 0).
    func densities(_ x: [Double], beta: Double) -> [Double] {
        let heaviside = HeavisideProjection(beta: beta)
        var rho: [Double]
        switch chain {
        case .free(let projection):
            let filtered = elementFilter!.apply(x)
            var projected = filtered.indices.map { designable[$0] ? heaviside.apply(filtered[$0]) : filtered[$0] }
            switch projection {
            case .none: break
            case .overhang(let filter): projected = filter.apply(projected)
            case .accessibility(let filter): projected = filter.apply(projected)
            }
            rho = projected
        case .bands(let bands):
            let y = chainDensities(bandValues(x, heaviside: heaviside), bands: bands)
            rho = [Double](repeating: 0, count: elementCount)
            let layout = bands.layout
            let cd = layout.columnDims
            for v in 0..<cd.y {
                for u in 0..<cd.x {
                    let c = layout.column(u: u, v: v)
                    for layer in 0..<layout.layerCount {
                        let e = layout.element(layer: layer, u: u, v: v)
                        guard designable[e] else { continue }
                        rho[e] = bands.band(ofLayer: layer).map { y[$0][c] } ?? 1
                    }
                }
            }
        }
        for e in 0..<elementCount where !designable[e] { rho[e] = passiveSolid[e] ? 1 : 0 }
        return rho
    }

    /// dF/dx from dF/dρ (ρ = `densities(x, beta)`).
    func gradient(_ x: [Double], beta: Double, _ g: [Double]) -> [Double] {
        let heaviside = HeavisideProjection(beta: beta)
        var gRho = g
        for e in 0..<elementCount where !designable[e] { gRho[e] = 0 }
        switch chain {
        case .free(let projection):
            let filtered = elementFilter!.apply(x)
            var gProjected = gRho
            switch projection {
            case .none: break
            case .overhang(let filter):
                let projected = filtered.indices.map { designable[$0] ? heaviside.apply(filtered[$0]) : filtered[$0] }
                gProjected = filter.adjoint(projected, gRho)
            case .accessibility(let filter):
                let projected = filtered.indices.map { designable[$0] ? heaviside.apply(filtered[$0]) : filtered[$0] }
                gProjected = filter.adjoint(projected, gRho)
            }
            let gFiltered = gProjected.indices.map { designable[$0] ? gProjected[$0] * heaviside.derivative(filtered[$0]) : 0 }
            var result = elementFilter!.adjoint(gFiltered)
            for e in 0..<elementCount where !designable[e] { result[e] = 0 }
            return result
        case .bands(let bands):
            let layout = bands.layout
            let columns = layout.columnCount
            let y = bandValues(x, heaviside: heaviside)
            // dF/dρ[b][c]: sum over the designable cells of the band.
            var gBand = Array(repeating: [Double](repeating: 0, count: columns), count: bands.bands.count)
            let cd = layout.columnDims
            for v in 0..<cd.y {
                for u in 0..<cd.x {
                    let c = layout.column(u: u, v: v)
                    for layer in 0..<layout.layerCount {
                        let e = layout.element(layer: layer, u: u, v: v)
                        guard designable[e], let b = bands.band(ofLayer: layer) else { continue }
                        gBand[b][c] += gRho[e]
                    }
                }
            }
            // Through the products: dρ_b/dŷ_j = Π_{i∈prefix(b), i≠j} ŷ_i.
            var gY = Array(repeating: [Double](repeating: 0, count: columns), count: bands.bands.count)
            for b in bands.bands.indices {
                let prefix = bands.chainPrefix(b)
                for c in 0..<columns where gBand[b][c] != 0 {
                    for j in prefix {
                        var product = 1.0
                        for i in prefix where i != j { product *= y[i][c] }
                        gY[j][c] += gBand[b][c] * product
                    }
                }
            }
            var result = [Double](repeating: 0, count: variableCount)
            for b in bands.bands.indices {
                var raw = [Double](repeating: 0, count: columns)
                for c in 0..<columns where bandVariable[b][c] >= 0 { raw[c] = x[bandVariable[b][c]] }
                let filtered = bandFilters[b].apply(raw)
                var gFiltered = [Double](repeating: 0, count: columns)
                for c in 0..<columns where bandVariable[b][c] >= 0 && !bandForced[b][c] {
                    gFiltered[c] = gY[b][c] * heaviside.derivative(filtered[c])
                }
                let gRaw = bandFilters[b].adjoint(gFiltered)
                for c in 0..<columns where bandVariable[b][c] >= 0 { result[bandVariable[b][c]] = gRaw[c] }
            }
            return result
        }
    }

    func volumeFraction(_ rho: [Double]) -> Double {
        var sum = 0.0
        for e in 0..<elementCount where designable[e] { sum += rho[e] }
        return sum / Double(designableCount)
    }

    var volumeGradient: [Double] {
        designable.map { $0 ? 1 / Double(designableCount) : 0 }
    }
}

struct DensityOptimizationResult: Sendable {
    var variables: [Double]
    /// Manufacturable element densities of the last iterate.
    var densities: [Double]
    var beta: Double
    var history: [TopologyOptimizationIterate]
    var converged: Bool
    var cancelled: Bool
}

enum DensityOptimizer {
    /// SIMP compliance minimisation with the OC update (Sigmund 2001,
    /// Andreassen et al. 2011) on the given parametrisation.
    static func run(
        parametrization: DensityParametrization,
        evaluator: ComplianceEvaluator,
        inMesh: [Bool],
        options: DensityOptimizationOptions,
        isCancelled: @Sendable () -> Bool = { false },
        onDensities: ([Double]) -> Void = { _ in },
        onIterate: (TopologyOptimizationIterate) -> Void = { _ in }
    ) -> DensityOptimizationResult {
        let p = options.penalty
        let eMin = options.minimumStiffnessRatio
        var x = parametrization.initialVariables(volumeFraction: options.volumeFraction)
        var beta = options.betaStart
        var history: [TopologyOptimizationIterate] = []
        var rho = parametrization.densities(x, beta: beta)
        var converged = false
        var cancelled = false
        var sinceBeta = 0
        let count = parametrization.elementCount
        let neighbourhood = options.localVolume.map {
            DensityFilter(dims: parametrization.dims, spacing: parametrization.spacing, radius: $0.radius, mask: parametrization.designable)
        }
        for iteration in 1...max(1, options.maxIterations) {
            if isCancelled() { cancelled = true; break }
            var moduli = [Double](repeating: 0, count: count)
            for e in 0..<count where inMesh[e] { moduli[e] = eMin + pow(rho[e], p) * (1 - eMin) }
            let (compliance, energies) = evaluator.evaluate(moduli: moduli)
            var dcRho = [Double](repeating: 0, count: count)
            for e in 0..<count where inMesh[e] { dcRho[e] = -p * (1 - eMin) * pow(max(rho[e], 0), p - 1) * energies[e] }
            if let local = options.localVolume, let neighbourhood {
                let share = neighbourhood.apply(rho.indices.map { parametrization.designable[$0] ? rho[$0] : 0 })
                let push = neighbourhood.adjoint(share.indices.map { parametrization.designable[$0] ? max(0, share[$0] - local.limit) : 0 })
                let strongest = push.max() ?? 0
                // Scale by the volume-weighted mean sensitivity: load introductions
                // are orders of magnitude above it and would swamp the penalty.
                var weighted = 0.0, volume = 0.0
                for e in 0..<count where parametrization.designable[e] { weighted -= rho[e] * dcRho[e]; volume += rho[e] }
                if strongest > 0, volume > 0 {
                    let ramp = LocalVolumeLimit.strength(progress: Double(iteration) / Double(options.maxIterations))
                    let scale = local.weight * ramp * (weighted / volume) / max(strongest, 1 - local.limit)
                    for e in 0..<count where parametrization.designable[e] { dcRho[e] += scale * push[e] }
                }
            }
            var dc = parametrization.gradient(x, beta: beta, dcRho)
            var dvx = parametrization.gradient(x, beta: beta, parametrization.volumeGradient)
            if let mirror = options.mirror, mirror.count == x.count {
                // Equal sensitivities on both sides keep equal variables equal.
                func symmetric(_ g: [Double]) -> [Double] {
                    g.indices.map { i in
                        let j = mirror[i]
                        return parametrization.upper[i] > parametrization.lower[i] && parametrization.upper[j] > parametrization.lower[j] ? 0.5 * (g[i] + g[j]) : g[i]
                    }
                }
                dc = symmetric(dc)
                dvx = symmetric(dvx)
            }

            // OC with bisection on the volume of the manufacturable field.
            var l1 = 0.0, l2 = 1e9
            var candidate = x
            var candidateRho = rho
            let lower = parametrization.lower, upper = parametrization.upper
            func update(_ lmid: Double) {
                for i in 0..<x.count {
                    guard upper[i] > lower[i] else { candidate[i] = lower[i]; continue }
                    let num = max(0, -dc[i]), den = dvx[i] * lmid
                    let factor: Double
                    if den <= 0 { factor = num > 0 ? 2 : 1 } else { factor = (num / den).squareRoot() }
                    let value = x[i] * factor
                    candidate[i] = max(lower[i], max(x[i] - options.move, min(upper[i], min(x[i] + options.move, value))))
                }
                candidateRho = parametrization.densities(candidate, beta: beta)
            }
            // Far below every sensitivity all useful elements sit at their upper move limit.
            // If even that stays below the target, the bisection would only halve l2
            // more than a thousand times down to zero.
            var strongestRatio = 0.0
            for i in 0..<x.count where upper[i] > lower[i] && dvx[i] > 0 { strongestRatio = max(strongestRatio, -dc[i] / dvx[i]) }
            l1 = strongestRatio * 1e-12
            update(l1)
            // Without any useful sensitivity there is nothing to trade; keep the layout.
            if strongestRatio > 0, parametrization.volumeFraction(candidateRho) > options.volumeFraction {
                while (l2 - l1) / (l1 + l2) > options.bisectionTolerance {
                    let lmid = 0.5 * (l2 + l1)
                    guard lmid > l1, lmid < l2 else { break }
                    update(lmid)
                    if parametrization.volumeFraction(candidateRho) > options.volumeFraction { l1 = lmid } else { l2 = lmid }
                }
            }
            var change = 0.0
            for i in 0..<x.count { change = max(change, abs(candidate[i] - x[i])) }
            x = candidate
            rho = candidateRho
            let iterate = TopologyOptimizationIterate(iteration: iteration, compliance: compliance,
                                                     volumeFraction: parametrization.volumeFraction(rho),
                                                     change: change, beta: beta)
            history.append(iterate)
            onIterate(iterate)
            onDensities(rho)
            sinceBeta += 1
            let betaDone = options.betaStart <= 0 || beta >= options.betaMax
            if change <= options.convergenceTolerance && betaDone { converged = true; break }
            if !betaDone && (sinceBeta >= options.betaInterval || change <= options.convergenceTolerance) {
                beta = min(options.betaMax, beta * options.betaFactor)
                sinceBeta = 0
                rho = parametrization.densities(x, beta: beta)
            }
        }
        return DensityOptimizationResult(variables: x, densities: rho, beta: beta, history: history,
                                         converged: converged, cancelled: cancelled)
    }
}
