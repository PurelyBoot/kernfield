//
//  TopologyBionicOptimizer.swift
//  Kernfield - Open Engineering Workbench
//
//  Load-path ("bionic") topology optimisation: SIMP compliance minimisation
//  with a finite-element solve in every iteration. No pattern is prescribed;
//  members appear where the loads run. If the optimum is overstressed, the
//  volume is raised and the optimisation repeated. The same optimisation at
//  several volumes finds the lightest part that keeps every limit.
//

import Foundation
import simd

/// What the bionic run knows about the proposal it returns. All values come
/// from the voxel solver on the optimisation grid.
struct TopologyBionicSummary: Sendable, Equatable {
    /// Volume target of the accepted attempt (share of the designable volume).
    var volumeTarget: Double
    /// Optimisation attempts; more than one when the stress limit asked for material.
    var attempts: Int
    /// Stiffness of the proposal / stiffness of the full design space.
    var relativeStiffness: Double
    /// 99.5th percentile of the element von Mises stress away from loads and supports.
    var designStressPa: Double
    var peakStressPa: Double
    var maxDisplacementMetres: Double
    var meetsStressLimit: Bool
    var converged: Bool
    var cellMillimetres: Double
    /// One entry per load case the run used.
    var cases: [TopologyLoadCaseSummary] = []
    /// Normal of the mirror plane, if symmetry was forced.
    var symmetry: TopologySymmetry = .none
    /// Every limit that was checked, with the value the proposal reaches.
    var limits: [TopologyLimitCheck] = []
    var massKilograms = 0.0
    /// Printed parts: share of the free cells in members thinner than a full wall.
    var thinShare: Double?
    /// Edge of the grid is coarser than the wall, so the wall was not checked in detail.
    var isWallBelowCell = false

    var keepsLimits: Bool { limits.allSatisfy(\.isKept) }
    /// The limit with the least reserve.
    var governing: TopologyLimitCheck? { limits.max { $0.utilisation < $1.utilisation } }
}

struct TopologyLimitCheck: Sendable, Equatable, Codable {
    var limit: TopologyLimit
    /// Pa, m, Hz or a load factor. Infinity for "does not buckle" is stored as 1e9.
    var value: Double
    var allowed: Double

    /// 1 = exactly at the limit, above = violated.
    var utilisation: Double {
        switch limit {
        case .stress, .displacement: return value / max(allowed, 1e-30)
        case .frequency, .buckling: return allowed / max(value, 1e-30)
        }
    }
    var isKept: Bool { utilisation <= 1 }

    func formatted(_ number: Double) -> String {
        switch limit {
        case .stress: return String(format: "%.3g MPa", number / 1e6)
        case .displacement: return String(format: "%.3g mm", number * 1e3)
        case .frequency: return String(format: "%.3g Hz", number)
        case .buckling: return number >= 1000 ? "> 1000 ×" : String(format: "%.3g ×", number)
        }
    }
}

struct TopologyLoadCaseSummary: Sendable, Equatable, Codable, Identifiable {
    var id: UUID
    var name: String
    var weight: Double
    var relativeStiffness: Double
    var designStressPa: Double
    var maxDisplacementMetres: Double
}

enum TopologyBionicOptimizer {
    static let maxAttempts = 4
    /// Optimisations of one search for the lightest part.
    static let maxSearchSteps = 8
    static let seriesCount = 5

    /// Every part of a run and the one to show first.
    struct Outcome: Sendable {
        var results: [TopologyOptimizationResult]
        var chosen: Int
        var result: TopologyOptimizationResult { results[chosen] }
    }

    static func run(
        input: GenerativeDesignInput,
        settings: TopologyOptimizationSettings,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        live: TopologyLiveShapeBuilder? = nil,
        onIterate: @escaping @Sendable (TopologyLivePoint) -> Void = { _ in },
        onProgress: @escaping @Sendable (String, Double) -> Void = { _, _ in }
    ) throws -> TopologyOptimizationResult {
        try explore(input: input, settings: settings, isCancelled: isCancelled, live: live, onIterate: onIterate, onProgress: onProgress).result
    }

    /// One, or for the goals "lightest" and "compare" several, optimised parts.
    static func explore(
        input: GenerativeDesignInput,
        settings: TopologyOptimizationSettings,
        isCancelled: @escaping @Sendable () -> Bool = { false },
        live: TopologyLiveShapeBuilder? = nil,
        onIterate: @escaping @Sendable (TopologyLivePoint) -> Void = { _ in },
        onProgress: @escaping @Sendable (String, Double) -> Void = { _, _ in }
    ) throws -> Outcome {
        onProgress(L("Building the voxel problem…"), 0.03)
        let expected = settings.goal == .volume ? maxAttempts : settings.goal == .series ? seriesCount : maxSearchSteps
        let study = try Study(input: input, settings: settings, expected: expected, isCancelled: isCancelled, live: live, onIterate: onIterate, onProgress: onProgress)
        let outcome: Outcome
        switch settings.goal {
        case .volume: outcome = Outcome(results: [try study.atVolume()], chosen: 0)
        case .lightest: outcome = try study.lightest()
        case .series: outcome = try study.series()
        }
        onProgress(L("Done."), 0.97)
        return outcome
    }

    /// Next volume of the search, nil when it is finished. `tooLight` is the largest volume that
    /// broke a limit, `holds` the smallest that kept all of them.
    static func nextVolume(tooLight: Double?, holds: Double?, utilisation: Double) -> Double? {
        switch (tooLight, holds) {
        case (nil, nil): return nil
        case (nil, let holds?):
            return holds <= 0.05 ? nil : max(0.05, holds * min(0.75, max(0.45, utilisation.squareRoot())))
        case (let tooLight?, nil):
            return tooLight >= 0.9 ? nil : min(0.9, tooLight * min(2, max(1.25, utilisation.squareRoot())))
        case (let tooLight?, let holds?):
            // A larger volume can fail where a smaller one held: buckling and frequency are not monotonic.
            return holds <= tooLight * 1.08 ? nil : (tooLight * holds).squareRoot()
        }
    }

    /// The voxel problem with everything the attempts share.
    private final class Study {
        struct Variant {
            var target: Double
            var solid: [Bool]
            var field: [Double]
            var stress: [[Double]]
            var solution: [VoxelHexSolution]
            var designStress: Double
            var converged: Bool
            var connected: Bool
            var mass: Double
            var limits: [TopologyLimitCheck]
            var thinShare: Double?
            var attempt: Int
            var iterations: Int

            var keepsLimits: Bool { connected && limits.allSatisfy(\.isKept) }
            var utilisation: Double { limits.map(\.utilisation).max() ?? 0 }
        }

        let input: GenerativeDesignInput
        let settings: TopologyOptimizationSettings
        let expected: Int
        let isCancelled: @Sendable () -> Bool
        let live: TopologyLiveShapeBuilder?
        let onIterate: @Sendable (TopologyLivePoint) -> Void
        let onProgress: @Sendable (String, Double) -> Void

        let allowable: Double
        let domain: GenerativeDesignDomain
        let inMesh: [Bool]
        let cell: Double
        let radius: Double
        let parametrization: DensityParametrization
        let solver: VoxelLoadCaseSolver
        let mirror: [Int]?
        let print: TopologyPrintSettings?
        /// Strength across the layers ÷ strength within a layer.
        let layerStrength: Double
        let baseline: [VoxelHexSolution]
        let baselineStress: [Double]
        let baselineDesignStress: Double
        let baselineParts: Int
        let factors: [Double]
        var attempts = 0
        var iterations = 0
        /// The bone limit can cut thin parts apart; then the run goes on without it.
        var dropsLocalLimit = false
        /// Volumes at which loads and supports were not joined.
        var torn: [Double] = []

        init(input original: GenerativeDesignInput, settings: TopologyOptimizationSettings, expected: Int, isCancelled: @escaping @Sendable () -> Bool,
             live: TopologyLiveShapeBuilder?, onIterate: @escaping @Sendable (TopologyLivePoint) -> Void, onProgress: @escaping @Sendable (String, Double) -> Void) throws {
            guard let yield = original.yieldStrengthPa, yield > 0 else { throw TopologyOptimizationError.missingYieldStrength }
            self.settings = settings
            self.expected = expected
            self.isCancelled = isCancelled
            self.live = live
            self.onIterate = onIterate
            self.onProgress = onProgress
            allowable = settings.allowableStressPa(yieldStrengthPa: yield)
            print = settings.limits.print

            let tilted = TopologyLoadTilt.expanded(original, degrees: settings.limits.loadTiltDegrees)
            input = original
            var gridSettings = GenerativeDesignSettings.standard
            gridSettings.maxElements = settings.bionicMaxElements
            let domain = try GenerativeDesignDomain.build(input: tilted.input, settings: gridSettings)
            let inMesh = domain.inMesh
            self.domain = domain
            self.inMesh = inMesh
            let cell = domain.cellMillimetres.max()
            self.cell = cell
            // The density filter radius sets the thinnest member the optimum can keep.
            // Below about two cells members fray on the voxel grid.
            let member = max(settings.bionicMemberMillimetres, settings.limits.print?.minimumWallMillimetres ?? 0)
            radius = member > 0 ? max(member, 1.6 * cell) : 2.4 * cell
            parametrization = DensityParametrization(
                dims: domain.dims, spacing: domain.cellMillimetres, designable: domain.designable,
                passiveSolid: domain.passiveSolid, chain: .free(projection: .none), filterRadius: radius
            )
            var elasticity: [Double]?
            if let print = settings.limits.print, let ratio = original.layerStiffnessRatio {
                elasticity = VoxelHexElement.layeredElasticity(ratio: ratio, axis: print.layerAxis, poissonsRatio: original.poissonsRatio)
            }
            layerStrength = settings.limits.print == nil ? 1 : min(1, max(0.05, original.layerStrengthRatio ?? 1))
            let solver = VoxelLoadCaseSolver(domain: domain, poissonsRatio: original.poissonsRatio, elasticity: elasticity, sideways: tilted.sideways)
            self.solver = solver
            mirror = settings.bionicSymmetry.axis.map { VoxelMirror.partners(dims: domain.dims, axis: $0, inMesh: inMesh) }

            onProgress(L("Solving the full design space…"), 0.06)
            let moduli = inMesh.map { $0 ? original.youngsModulusPa : 0 }
            let baseline = solver.solve(moduli: moduli, tolerance: 1e-7)
            self.baseline = baseline
            let strength = layerStrength, axis = settings.limits.print?.layerAxis
            baselineStress = VoxelLoadCaseSolver.envelope(baseline.indices.map {
                Self.stress(solver, baseline[$0], ofCase: $0, moduli: moduli, layerAxis: axis, layerStrength: strength)
            })
            factors = VoxelLoadCaseSolver.factors(weights: solver.cases.map(\.weight), baseline: baseline.map(\.compliance))
            baselineDesignStress = designStress(baselineStress, solid: inMesh, anchors: domain.anchors)
            baselineParts = VoxelMorphology.keepAnchored(inMesh, anchors: domain.anchors, dims: domain.dims).anchoredComponents
        }

        /// Von Mises stress; for prints at least the stress across the layers, raised by
        /// how much weaker the bond is. Both are then compared with the same allowable.
        static func stress(_ solver: VoxelLoadCaseSolver, _ solution: VoxelHexSolution, ofCase index: Int, moduli: [Double],
                           layerAxis: Int?, layerStrength: Double) -> [Double] {
            let tensor = solver.elementStress(solution, ofCase: index, moduli: moduli)
            guard let axis = layerAxis, layerStrength < 1 else { return tensor.map(VoxelHexSolver.vonMises) }
            // Shear order xy, yz, zx.
            let shear = [(3, 5), (3, 4), (4, 5)][axis]
            return tensor.map { s in
                let pull = max(0, s[axis])
                let across = (pull * pull + 3 * (s[shear.0] * s[shear.0] + s[shear.1] * s[shear.1])).squareRoot()
                return max(VoxelHexSolver.vonMises(s), across / layerStrength)
            }
        }

        func combined(_ solutions: [VoxelHexSolution]) -> Double { zip(factors, solutions).reduce(0) { $0 + $1.0 * $1.1.compliance } }

        // MARK: Goals

        /// Stiffest part for the set volume; more material when it is overstressed.
        func atVolume() throws -> TopologyOptimizationResult {
            var target = min(0.9, max(0.05, settings.bionicVolumeFraction))
            while true {
                let variant = try optimise(target)
                let ratio = variant.designStress / allowable
                guard !variant.connected || (settings.bionicEnforceStress && ratio > 1), attempts < maxAttempts, target < 0.9 else {
                    return try result(variant)
                }
                if mayDropLocalLimit(variant) { continue }
                target = min(0.9, target * (variant.connected ? min(1.6, max(1.1, ratio.squareRoot())) : 1.5))
            }
        }

        func lightest() throws -> Outcome {
            let limit = settings.limits.maxDisplacementMillimetres / 1000
            let least = baseline.indices.map { solver.maxDisplacement(baseline[$0]) }.max() ?? 0
            if limit > 0, least > limit {
                throw TopologyOptimizationError.limitOutOfReach(String(
                    format: L("Even the full design space moves by %.3g mm; %.3g mm are allowed. Enlarge it, reduce the loads or allow more."), least * 1e3, limit * 1e3))
            }
            var variants: [Variant] = []
            var tooLight: Double?, holds: Double?
            var target: Double? = min(0.9, max(0.05, settings.bionicVolumeFraction))
            while let volume = target, attempts < maxSearchSteps {
                let variant = try optimise(volume)
                if mayDropLocalLimit(variant) { continue }
                variants.append(variant)
                if variant.keepsLimits { holds = min(holds ?? 1, volume) } else { tooLight = max(tooLight ?? 0, volume) }
                target = nextVolume(tooLight: tooLight, holds: holds, utilisation: variant.connected ? variant.utilisation : 2)
            }
            let usable = variants.filter(\.connected)
            guard !usable.isEmpty else { throw TopologyOptimizationError.disconnected }
            let kept = usable.filter(\.keepsLimits)
            let best = kept.min { $0.mass < $1.mass } ?? usable.min { $0.utilisation < $1.utilisation }!
            return try outcome(usable, best: best.attempt)
        }

        func series() throws -> Outcome {
            let low = min(0.9, max(0.05, min(settings.limits.seriesLow, settings.limits.seriesHigh)))
            let high = min(0.9, max(low, max(settings.limits.seriesLow, settings.limits.seriesHigh)))
            var variants: [Variant] = []
            for step in 0..<seriesCount {
                let volume = low + (high - low) * Double(step) / Double(seriesCount - 1)
                var variant = try optimise(volume)
                if mayDropLocalLimit(variant) { variant = try optimise(volume) }
                if variant.connected { variants.append(variant) } else { torn.append(volume) }
                if high - low < 1e-6 { break }
            }
            guard let heaviest = variants.last else { throw TopologyOptimizationError.disconnected }
            let best = variants.filter(\.keepsLimits).min { $0.mass < $1.mass } ?? heaviest
            return try outcome(variants, best: best.attempt)
        }

        private func outcome(_ variants: [Variant], best: Int) throws -> Outcome {
            let ordered = variants.sorted { $0.mass < $1.mass }
            return Outcome(results: try ordered.map(result), chosen: ordered.firstIndex { $0.attempt == best } ?? 0)
        }

        private func mayDropLocalLimit(_ variant: Variant) -> Bool {
            guard !variant.connected, settings.bionicStructure == .bone, !dropsLocalLimit else { return false }
            dropsLocalLimit = true
            return true
        }

        // MARK: One volume

        func optimise(_ target: Double) throws -> Variant {
            attempts += 1
            let settings = settings, domain = domain, inMesh = inMesh, mirror = mirror, baselineParts = baselineParts
            let e0 = input.youngsModulusPa
            var options = DensityOptimizationOptions(volumeFraction: target, penalty: 3, filterRadius: radius,
                                                     maxIterations: max(10, settings.maxIterations))
            options.betaStart = 1
            options.betaMax = 8
            options.betaInterval = max(5, options.maxIterations / 5)
            // The local limit must stay above the overall target, or the two contradict each other.
            let localLimit = max(0.15, 1.15 * target, min(0.6, 1.35 * target))
            if settings.bionicStructure == .bone, !dropsLocalLimit, localLimit < 0.9 {
                options.localVolume = LocalVolumeLimit(radius: 3 * radius, limit: localLimit)
            }
            options.mirror = mirror
            let evaluator = LoadCaseComplianceEvaluator(solver: solver, youngsModulus: e0, factors: factors, tolerance: 1e-5)
            let number = attempts, share = 0.86 / Double(expected), limit = Double(options.maxIterations), full = combined(baseline)
            let live = live, onIterate = onIterate, onProgress = onProgress
            var count = 0
            let optimum = DensityOptimizer.run(parametrization: parametrization, evaluator: evaluator, inMesh: inMesh,
                                               options: options, isCancelled: isCancelled,
                                               onDensities: { live?.submit(densities: $0, domain: domain, attempt: number, volumeFraction: target) }) { iterate in
                count += 1
                onIterate(TopologyLivePoint(attempt: number, iteration: iterate.iteration, volumeFraction: iterate.volumeFraction,
                                            relativeStiffness: iterate.compliance > 0 ? full / iterate.compliance : 0))
                onProgress(String(format: L("Attempt %d · iteration %d · compliance %.4g J · volume %.0f%%"),
                                  number, iterate.iteration, iterate.compliance, iterate.volumeFraction * 100),
                           min(0.94, 0.08 + share * (Double(number - 1) + Double(iterate.iteration) / limit)))
            }
            iterations += count
            if optimum.cancelled { throw CancellationError() }

            // Same 0.5 contour as the projected field, but with the soft gradient a smooth surface needs.
            var field = parametrization.densities(optimum.variables, beta: 0)
            func cut(at threshold: Double) -> (solid: [Bool], anchoredComponents: Int) {
                let raw = inMesh.indices.map { inMesh[$0] && (domain.passiveSolid[$0] || optimum.densities[$0] >= threshold) }
                return VoxelMorphology.keepAnchored(raw, anchors: domain.anchors, dims: domain.dims)
            }
            // A joint that is still grey at the last iterate must not tear the part:
            // lower the cut until loads and supports hang together.
            var kept = cut(at: 0.5)
            for threshold in [0.4, 0.3, 0.2] where kept.anchoredComponents > baselineParts { kept = cut(at: threshold) }
            /// Clean-up steps look at one side at a time; what one side keeps, both keep.
            func symmetric(_ solid: [Bool]) -> [Bool] {
                guard let mirror else { return solid }
                return solid.indices.map { solid[$0] || (domain.designable[$0] && domain.designable[mirror[$0]] && solid[mirror[$0]]) }
            }
            var solid = symmetric(kept.solid)
            var state = evaluate(solid, minimum: options.minimumStiffnessRatio, from: evaluator.lastSolutions)
            // Stubs that ended up beside the load paths carry nothing: drop them
            // when the part stays as stiff.
            let trimmed = symmetric(withoutIdleStubs(solid, stress: VoxelLoadCaseSolver.envelope(state.stress), passive: domain.passiveSolid,
                                                     anchors: domain.anchors, dims: domain.dims))
            if trimmed != solid {
                let after = evaluate(trimmed, minimum: options.minimumStiffnessRatio, from: state.solution)
                if zip(after.solution, state.solution).allSatisfy({ $0.compliance <= 1.02 * $1.compliance }) { solid = trimmed; state = after }
            }
            var thinShare: Double?
            if let print {
                let cells = TopologyMinimumWall.cells(wall: print.minimumWallMillimetres, cell: cell)
                let thick = symmetric(TopologyMinimumWall.thickened(solid, passive: domain.passiveSolid, inMesh: inMesh, count: cells, dims: domain.dims))
                if thick != solid {
                    for e in thick.indices where thick[e] && !solid[e] { field[e] = 1 }
                    solid = thick
                    state = evaluate(solid, minimum: options.minimumStiffnessRatio, from: state.solution)
                }
                let free = solid.indices.filter { solid[$0] && !domain.passiveSolid[$0] }.count
                let thin = TopologyMinimumWall.thinCells(solid, passive: domain.passiveSolid, count: cells, dims: domain.dims).count
                thinShare = free > 0 ? Double(thin) / Double(free) : 0
            }
            if isCancelled() { throw CancellationError() }
            let connected = kept.anchoredComponents <= baselineParts
            if settings.limits.minBucklingFactor > 0 || settings.limits.minFrequencyHz > 0 {
                onProgress(L("Checking buckling and natural frequency…"), min(0.95, 0.08 + share * Double(number)))
            }
            let stress = state.stress.map { designStress($0, solid: solid, anchors: domain.anchors) }.max() ?? 0
            let cellVolume = domain.grid.dx * domain.grid.dy * domain.grid.dz
            let mass = zip(solid, state.density).reduce(0) { $0 + ($1.0 ? $1.1 : 0) } * cellVolume * input.densityKgM3
            return Variant(target: target, solid: solid, field: field, stress: state.stress, solution: state.solution, designStress: stress,
                           converged: optimum.converged, connected: connected, mass: mass,
                           limits: connected ? limits(solid: solid, state: state, stress: stress, cellVolume: cellVolume) : [],
                           thinShare: thinShare, attempt: number, iterations: count)
        }

        struct State {
            var solution: [VoxelHexSolution]
            var stress: [[Double]]
            var moduli: [Double]
            /// Plastic per volume; 1 for solid material.
            var density: [Double]
        }

        private func evaluate(_ solid: [Bool], minimum: Double, from start: [VoxelHexSolution]?) -> State {
            let e0 = input.youngsModulusPa
            let inside = print?.factors(solid: solid, dims: domain.dims, cell: domain.cellMillimetres)
            let moduli = inMesh.indices.map { inMesh[$0] ? e0 * (solid[$0] ? inside?.stiffness[$0] ?? 1 : minimum) : 0 }
            let solution = solver.solve(moduli: moduli, initial: start, tolerance: 1e-7)
            // Strength falls with stiffness, so the stress refers to the plastic itself.
            let plastic = inside == nil ? moduli : inMesh.indices.map { inMesh[$0] ? e0 * (solid[$0] ? 1 : minimum) : 0 }
            let stress = solution.indices.map {
                Self.stress(solver, solution[$0], ofCase: $0, moduli: plastic, layerAxis: print?.layerAxis, layerStrength: layerStrength)
            }
            return State(solution: solution, stress: stress, moduli: moduli, density: inside?.density ?? solid.map { $0 ? 1 : 0 })
        }

        private func limits(solid: [Bool], state: State, stress: Double, cellVolume: Double) -> [TopologyLimitCheck] {
            let wanted = settings.limits
            var checks = [TopologyLimitCheck(limit: .stress, value: stress, allowed: allowable)]
            if wanted.maxDisplacementMillimetres > 0 {
                checks.append(.init(limit: .displacement, value: state.solution.map(solver.maxDisplacement).max() ?? 0, allowed: wanted.maxDisplacementMillimetres / 1000))
            }
            if wanted.minFrequencyHz > 0 {
                var mass = [Double](repeating: 0, count: domain.grid.dofCount / 3)
                for e in solid.indices where solid[e] {
                    let share = input.densityKgM3 * cellVolume * state.density[e] / 8
                    for n in domain.grid.elementNodes(e) { mass[n] += share }
                }
                let loaded = mass.indices.filter { n in solver.cases.contains { c in (0..<3).contains { c.loads.force[3 * n + $0] != 0 } } }
                for n in loaded { mass[n] += max(0, wanted.attachedMassKilograms) / Double(loaded.count) }
                let lowest = solver.distinctSolvers.compactMap { VoxelEigenSolver.lowestFrequency(solver: $0, moduli: state.moduli, nodeMass: mass) }.min()
                checks.append(.init(limit: .frequency, value: lowest ?? 0, allowed: wanted.minFrequencyHz))
            }
            if wanted.minBucklingFactor > 0 {
                var least = 1e9
                for index in solver.cases.indices where solver.origins[index].isOriginal {
                    let tensor = solver.elementStress(state.solution[index], ofCase: index, moduli: state.moduli)
                    // No answer counts as not proven.
                    least = min(least, VoxelEigenSolver.bucklingFactor(solver: solver.solver(ofCase: index), moduli: state.moduli, solid: solid, stress: tensor) ?? 0)
                }
                checks.append(.init(limit: .buckling, value: least, allowed: wanted.minBucklingFactor))
            }
            return checks
        }

        // MARK: Result

        func result(_ variant: Variant) throws -> TopologyOptimizationResult {
            let solid = domain.voxelSolid(inMesh)
            let initial = max(1, solid.solidCellCount)
            let keptCount = variant.solid.reduce(0) { $0 + ($1 ? 1 : 0) }
            guard keptCount > 0 else { throw TopologyOptimizationError.emptyDomain }
            guard variant.connected else { throw TopologyOptimizationError.disconnected }
            var peak = 0.0
            let worstStress = VoxelLoadCaseSolver.envelope(variant.stress)
            for e in worstStress.indices where variant.solid[e] { peak = max(peak, worstStress[e]) }
            // Tilted variants count for the case they come from.
            var caseSummaries: [TopologyLoadCaseSummary] = []
            for i in solver.cases.indices {
                let compliance = variant.solution[i].compliance
                let stiffness = compliance > 0 ? baseline[i].compliance / compliance : 0
                let stress = designStress(variant.stress[i], solid: variant.solid, anchors: domain.anchors)
                let displacement = solver.maxDisplacement(variant.solution[i])
                if solver.origins[i].isOriginal {
                    let weight = input.allCases.first { $0.id == solver.cases[i].id }?.weight ?? solver.cases[i].weight
                    caseSummaries.append(TopologyLoadCaseSummary(id: solver.cases[i].id, name: solver.cases[i].name, weight: weight, relativeStiffness: stiffness,
                                                                 designStressPa: stress, maxDisplacementMetres: displacement))
                } else {
                    let last = caseSummaries.count - 1
                    caseSummaries[last].relativeStiffness = min(caseSummaries[last].relativeStiffness, stiffness)
                    caseSummaries[last].designStressPa = max(caseSummaries[last].designStressPa, stress)
                    caseSummaries[last].maxDisplacementMetres = max(caseSummaries[last].maxDisplacementMetres, displacement)
                }
            }
            let wallCells = print.map { TopologyMinimumWall.cells(wall: $0.minimumWallMillimetres, cell: cell) }
            let summary = TopologyBionicSummary(
                volumeTarget: variant.target, attempts: settings.goal == .volume ? attempts : variant.attempt,
                relativeStiffness: caseSummaries.map(\.relativeStiffness).min() ?? 0,
                designStressPa: variant.designStress, peakStressPa: peak,
                maxDisplacementMetres: caseSummaries.map(\.maxDisplacementMetres).max() ?? 0,
                meetsStressLimit: variant.designStress <= allowable, converged: variant.converged, cellMillimetres: cell,
                cases: caseSummaries, symmetry: settings.bionicSymmetry, limits: variant.limits, massKilograms: variant.mass,
                thinShare: variant.thinShare, isWallBelowCell: wallCells == 1
            )
            let mask = variant.solid
            return TopologyOptimizationResult(
                densities: mask.map { $0 ? 1 : 0 },
                originalStressPa: baselineStress.map(Float.init),
                solid: solid,
                volumeFractionAchieved: Double(keptCount) / Double(initial),
                allowableStressPa: allowable,
                peakStressKeptPa: peak,
                safetyFactor: settings.safetyFactor,
                iterations: settings.goal == .volume ? iterations : variant.iterations,
                notes: notes(variant, summary: summary, cases: caseSummaries.count).joined(separator: " "),
                stopReason: stopReason(summary),
                protectedCellCount: domain.passiveSolid.reduce(0) { $0 + ($1 ? 1 : 0) },
                surfaceField: variant.field.map(Float.init),
                proposalStressPa: worstStress.map(Float.init),
                bionic: summary,
                preservedFaces: TopologyPreservedFaces(
                    mesh: input.stlMesh,
                    regions: input.boundaryRegions + input.preserveRegions)
            )
        }

        private func stopReason(_ summary: TopologyBionicSummary) -> String {
            if settings.goal == .volume || summary.limits.count == 1 {
                return summary.meetsStressLimit
                    ? L("Load paths optimised; the proposal stays within the allowable stress away from loads and supports.")
                    : L("Load paths optimised, but the proposal exceeds the allowable stress. Allow more volume or enlarge the design space.")
            }
            guard let governing = summary.governing, !summary.keepsLimits else { return L("Load paths optimised; the proposal keeps every limit you set.") }
            return String(format: L("Load paths optimised, but the proposal does not keep every limit. The largest gap: %@, %@ instead of %@."),
                          governing.limit.title, governing.formatted(governing.value), governing.formatted(governing.allowed))
        }

        private func notes(_ variant: Variant, summary: TopologyBionicSummary, cases: Int) -> [String] {
            var notes = domain.notes
            if cases > 1 {
                notes.append(L("\(cases) load cases, each solved on its own. The stress limit is checked in every case; the figures are the worst case."))
            }
            if settings.limits.loadTiltDegrees > 0 {
                notes.append(String(format: L("Every load was also tilted by %.0f° to four sides; the figures are the worst direction."), settings.limits.loadTiltDegrees))
            }
            if let print {
                notes.append(String(format: L("Calculated as a print with %d perimeters and %.0f %% infill; its stiffness is compared with a solid block."), print.perimeters, print.infillPercent))
                if input.layerStiffnessRatio == nil || input.layerStrengthRatio == nil {
                    notes.append(L("The material has no values across the layers, so layer bonding was not fully included."))
                }
                if summary.isWallBelowCell {
                    notes.append(L("The grid cells are thicker than a full wall, so every member is thick enough to print."))
                } else if let share = variant.thinShare, share > 0.01 {
                    notes.append(String(format: L("%.0f %% of the free cells lie in members thinner than a full wall."), share * 100))
                }
            }
            if let mirror, VoxelMirror.agreement(inMesh, partners: mirror) < 0.98 {
                notes.append(L("The design space itself is not symmetric about the chosen plane. Only areas with a counterpart were mirrored."))
            }
            if !torn.isEmpty {
                let volumes = torn.map { String(format: "%.0f %%", $0 * 100) }.joined(separator: ", ")
                notes.append(L("Left out, because the material did not connect loads and supports: \(volumes)."))
            }
            if dropsLocalLimit { notes.append(L("The part is too thin for many fine struts here; it was optimised for the shortest load paths instead.")) }
            if baselineDesignStress > allowable {
                notes.append(L("Even the full design space exceeds the allowable stress. Enlarge it, reduce the loads or pick a stronger material."))
            }
            if input.allCases.contains(where: { $0.fixMinZ && $0.supports.contains { !$0.normalOnly } }) {
                notes.append(L("The lowest layer was clamped in addition to your supports, so part of the load runs there."))
            }
            if summary.relativeStiffness < 0.05 {
                notes.append(L("The proposal is more than 20 times softer than the full part. Check the supports, or use load paths and more volume."))
            }
            if let open = variant.solution.first(where: { !$0.converged }) {
                notes.append(String(format: L("The final solve reached a relative residual of %.1e only."), open.relativeResidual))
            }
            if settings.limits.minBucklingFactor > 0 || settings.limits.minFrequencyHz > 0 {
                notes.append(L("Buckling and natural frequency are checked after each optimisation, not optimised directly. Walls of one or two cells come out too stiff."))
            }
            notes.append(L("Stresses come from the voxel solver on the optimisation grid. Send the proposal to FEM before manufacturing."))
            return notes
        }
    }

    /// Removes clusters of nearly unstressed cells that are mostly surface.
    /// Unstressed cores of thick members (neutral axis) are enclosed and stay.
    static func withoutIdleStubs(_ solid: [Bool], stress: [Double], passive: [Bool], anchors: [Bool], dims: SIMD3<Int>) -> [Bool] {
        let loaded = solid.indices.filter { solid[$0] && !passive[$0] }.map { stress[$0] }.sorted()
        guard !loaded.isEmpty else { return solid }
        let limit = 0.08 * loaded[loaded.count / 2]
        let idle = solid.indices.map { solid[$0] && !passive[$0] && !anchors[$0] && stress[$0] < limit }
        let (labels, count) = VoxelMorphology.components(idle, dims: dims)
        guard count > 0 else { return solid }
        var size = [Int](repeating: 0, count: count), exposed = [Int](repeating: 0, count: count)
        for e in idle.indices where idle[e] {
            size[labels[e]] += 1
            let x = e % dims.x, y = (e / dims.x) % dims.y, z = e / (dims.x * dims.y)
            for (dx, dy, dz) in [(-1, 0, 0), (1, 0, 0), (0, -1, 0), (0, 1, 0), (0, 0, -1), (0, 0, 1)] {
                let p = SIMD3(x + dx, y + dy, z + dz)
                let inside = p.x >= 0 && p.y >= 0 && p.z >= 0 && p.x < dims.x && p.y < dims.y && p.z < dims.z
                if !inside || !solid[(p.z * dims.y + p.y) * dims.x + p.x] { exposed[labels[e]] += 1 }
            }
        }
        let cut = solid.indices.map { solid[$0] && !(idle[$0] && exposed[labels[$0]] >= size[labels[$0]]) }
        return VoxelMorphology.keepAnchored(cut, anchors: anchors, dims: dims).solid
    }

    /// 99.5th percentile over solid elements that touch neither loads nor supports.
    /// Point-like introductions are singular on a voxel grid and would hide the rest.
    static func designStress(_ stress: [Double], solid: [Bool], anchors: [Bool]) -> Double {
        var values = stress.indices.filter { solid[$0] && !anchors[$0] }.map { stress[$0] }
        if values.isEmpty { values = stress.indices.filter { solid[$0] }.map { stress[$0] } }
        guard !values.isEmpty else { return 0 }
        values.sort()
        return values[min(values.count - 1, Int(0.995 * Double(values.count)))]
    }
}
