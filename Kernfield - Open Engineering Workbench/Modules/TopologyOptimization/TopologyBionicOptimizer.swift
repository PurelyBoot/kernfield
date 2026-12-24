//
//  TopologyBionicOptimizer.swift
//  Kernfield - Open Engineering Workbench
//
//  Load-path ("bionic") topology optimisation: SIMP compliance minimisation
//  with a finite-element solve in every iteration. No pattern is prescribed;
//  members appear where the loads run. If the optimum is overstressed, the
//  volume is raised and the optimisation repeated.
//

import Foundation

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

    static func run(
        input: GenerativeDesignInput,
        settings: TopologyOptimizationSettings,
        isCancelled: @Sendable () -> Bool = { false },
        live: TopologyLiveShapeBuilder? = nil,
        onIterate: @escaping @Sendable (TopologyLivePoint) -> Void = { _ in },
        onProgress: @escaping @Sendable (String, Double) -> Void = { _, _ in }
    ) throws -> TopologyOptimizationResult {
        guard let yield = input.yieldStrengthPa, yield > 0 else { throw TopologyOptimizationError.missingYieldStrength }
        let allowable = settings.allowableStressPa(yieldStrengthPa: yield)

        onProgress(L("Building the voxel problem…"), 0.03)
        var gridSettings = GenerativeDesignSettings.standard
        gridSettings.maxElements = settings.bionicMaxElements
        let domain = try GenerativeDesignDomain.build(input: input, settings: gridSettings)
        let inMesh = domain.inMesh
        let cell = domain.cellMillimetres.max()
        // The density filter radius sets the thinnest member the optimum can keep.
        // Below about two cells members fray on the voxel grid.
        let radius = settings.bionicMemberMillimetres > 0 ? max(settings.bionicMemberMillimetres, 1.6 * cell) : 2.4 * cell
        let parametrization = DensityParametrization(
            dims: domain.dims, spacing: domain.cellMillimetres, designable: domain.designable,
            passiveSolid: domain.passiveSolid, chain: .free(projection: .none), filterRadius: radius
        )
        let solver = VoxelLoadCaseSolver(domain: domain, poissonsRatio: input.poissonsRatio)
        let mirror = settings.bionicSymmetry.axis.map { VoxelMirror.partners(dims: domain.dims, axis: $0, inMesh: inMesh) }
        let e0 = input.youngsModulusPa

        onProgress(L("Solving the full design space…"), 0.06)
        let baselineModuli = inMesh.map { $0 ? e0 : 0 }
        let baseline = solver.solve(moduli: baselineModuli, tolerance: 1e-7)
        let baselineStress = VoxelLoadCaseSolver.envelope(solver.elementVonMises(baseline, moduli: baselineModuli))
        let factors = VoxelLoadCaseSolver.factors(weights: domain.cases.map(\.weight), baseline: baseline.map(\.compliance))
        func combined(_ solutions: [VoxelHexSolution]) -> Double { zip(factors, solutions).reduce(0) { $0 + $1.0 * $1.1.compliance } }
        let baselineDesignStress = designStress(baselineStress, solid: inMesh, anchors: domain.anchors)
        let (_, baselineParts) = VoxelMorphology.keepAnchored(inMesh, anchors: domain.anchors, dims: domain.dims)

        var target = min(0.9, max(0.05, settings.bionicVolumeFraction))
        var history: [TopologyOptimizationIterate] = []
        var attempt = 0
        // The bone limit can cut thin parts apart; then one attempt goes without it.
        var dropsLocalLimit = false
        var accepted: (solid: [Bool], field: [Double], stress: [[Double]], solution: [VoxelHexSolution], designStress: Double, converged: Bool, connected: Bool)
        repeat {
            attempt += 1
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
            let number = attempt, share = 0.86 / Double(maxAttempts), limit = Double(options.maxIterations)
            let optimum = DensityOptimizer.run(parametrization: parametrization, evaluator: evaluator, inMesh: inMesh,
                                               options: options, isCancelled: isCancelled,
                                               onDensities: { live?.submit(densities: $0, domain: domain, attempt: number, volumeFraction: target) }) { iterate in
                history.append(iterate)
                onIterate(TopologyLivePoint(attempt: number, iteration: iterate.iteration, volumeFraction: iterate.volumeFraction,
                                            relativeStiffness: iterate.compliance > 0 ? combined(baseline) / iterate.compliance : 0))
                onProgress(String(format: L("Attempt %d · iteration %d · compliance %.4g J · volume %.0f%%"),
                                  number, iterate.iteration, iterate.compliance, iterate.volumeFraction * 100),
                           0.08 + share * (Double(number - 1) + Double(iterate.iteration) / limit))
            }
            if optimum.cancelled { throw CancellationError() }

            // Same 0.5 contour as the projected field, but with the soft gradient a smooth surface needs.
            let field = parametrization.densities(optimum.variables, beta: 0)
            func cut(at threshold: Double) -> (solid: [Bool], anchoredComponents: Int) {
                let raw = inMesh.indices.map { inMesh[$0] && (domain.passiveSolid[$0] || optimum.densities[$0] >= threshold) }
                return VoxelMorphology.keepAnchored(raw, anchors: domain.anchors, dims: domain.dims)
            }
            // A joint that is still grey at the last iterate must not tear the part:
            // lower the cut until loads and supports hang together.
            var kept = cut(at: 0.5)
            for threshold in [0.4, 0.3, 0.2] where kept.anchoredComponents > baselineParts { kept = cut(at: threshold) }
            func evaluate(_ solid: [Bool], from start: [VoxelHexSolution]?) -> ([VoxelHexSolution], [[Double]]) {
                let moduli = inMesh.indices.map { inMesh[$0] ? e0 * (solid[$0] ? 1 : options.minimumStiffnessRatio) : 0 }
                let solution = solver.solve(moduli: moduli, initial: start, tolerance: 1e-7)
                return (solution, solver.elementVonMises(solution, moduli: moduli))
            }
            /// Clean-up steps look at one side at a time; what one side keeps, both keep.
            func symmetric(_ solid: [Bool]) -> [Bool] {
                guard let mirror else { return solid }
                return solid.indices.map { solid[$0] || (domain.designable[$0] && domain.designable[mirror[$0]] && solid[mirror[$0]]) }
            }
            var solid = symmetric(kept.solid)
            var (solution, stress) = evaluate(solid, from: evaluator.lastSolutions)
            // Stubs that ended up beside the load paths carry nothing: drop them
            // when the part stays as stiff.
            let trimmed = symmetric(withoutIdleStubs(solid, stress: VoxelLoadCaseSolver.envelope(stress), passive: domain.passiveSolid,
                                                     anchors: domain.anchors, dims: domain.dims))
            if trimmed != solid {
                let (after, afterStress) = evaluate(trimmed, from: solution)
                if zip(after, solution).allSatisfy({ $0.compliance <= 1.02 * $1.compliance }) { solid = trimmed; solution = after; stress = afterStress }
            }
            accepted = (solid, field, stress, solution, stress.map { designStress($0, solid: solid, anchors: domain.anchors) }.max() ?? 0,
                        optimum.converged, kept.anchoredComponents <= baselineParts)
            let ratio = accepted.designStress / allowable
            guard !accepted.connected || (settings.bionicEnforceStress && ratio > 1), attempt < maxAttempts, target < 0.9 else { break }
            if !accepted.connected, settings.bionicStructure == .bone, !dropsLocalLimit {
                dropsLocalLimit = true
                continue
            }
            target = min(0.9, target * (accepted.connected ? min(1.6, max(1.1, ratio.squareRoot())) : 1.5))
        } while true

        let solid = domain.voxelSolid(inMesh)
        let initial = max(1, solid.solidCellCount)
        let keptCount = accepted.solid.reduce(0) { $0 + ($1 ? 1 : 0) }
        guard keptCount > 0 else { throw TopologyOptimizationError.emptyDomain }
        guard accepted.connected else { throw TopologyOptimizationError.disconnected }
        var peak = 0.0
        let worstStress = VoxelLoadCaseSolver.envelope(accepted.stress)
        for e in worstStress.indices where accepted.solid[e] { peak = max(peak, worstStress[e]) }
        let caseSummaries = domain.cases.indices.map { i in
            let compliance = accepted.solution[i].compliance
            return TopologyLoadCaseSummary(
                id: domain.cases[i].id, name: domain.cases[i].name, weight: domain.cases[i].weight,
                relativeStiffness: compliance > 0 ? baseline[i].compliance / compliance : 0,
                designStressPa: designStress(accepted.stress[i], solid: accepted.solid, anchors: domain.anchors),
                maxDisplacementMetres: solver.maxDisplacement(accepted.solution[i])
            )
        }
        let summary = TopologyBionicSummary(
            volumeTarget: target, attempts: attempt,
            relativeStiffness: caseSummaries.map(\.relativeStiffness).min() ?? 0,
            designStressPa: accepted.designStress, peakStressPa: peak,
            maxDisplacementMetres: caseSummaries.map(\.maxDisplacementMetres).max() ?? 0,
            meetsStressLimit: accepted.designStress <= allowable, converged: accepted.converged, cellMillimetres: cell,
            cases: caseSummaries, symmetry: settings.bionicSymmetry
        )
        var notes = domain.notes
        if caseSummaries.count > 1 {
            notes.append(L("\(caseSummaries.count) load cases, each solved on its own. The stress limit is checked in every case; the figures are the worst case."))
        }
        if let mirror, VoxelMirror.agreement(inMesh, partners: mirror) < 0.98 {
            notes.append(L("The design space itself is not symmetric about the chosen plane. Only areas with a counterpart were mirrored."))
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
        if let open = accepted.solution.first(where: { !$0.converged }) {
            notes.append(String(format: L("The final solve reached a relative residual of %.1e only."), open.relativeResidual))
        }
        notes.append(L("Stresses come from the voxel solver on the optimisation grid. Send the proposal to FEM before manufacturing."))
        onProgress(L("Done."), 0.97)

        return TopologyOptimizationResult(
            densities: accepted.solid.map { $0 ? 1 : 0 },
            originalStressPa: baselineStress.map(Float.init),
            solid: solid,
            volumeFractionAchieved: Double(keptCount) / Double(initial),
            allowableStressPa: allowable,
            peakStressKeptPa: peak,
            safetyFactor: settings.safetyFactor,
            iterations: history.count,
            notes: notes.joined(separator: " "),
            stopReason: summary.meetsStressLimit
                ? L("Load paths optimised; the proposal stays within the allowable stress away from loads and supports.")
                : L("Load paths optimised, but the proposal exceeds the allowable stress. Allow more volume or enlarge the design space."),
            protectedCellCount: domain.passiveSolid.reduce(0) { $0 + ($1 ? 1 : 0) },
            surfaceField: accepted.field.map(Float.init),
            proposalStressPa: worstStress.map(Float.init),
            bionic: summary,
            preservedFaces: TopologyPreservedFaces(
                mesh: input.stlMesh,
                regions: input.boundaryRegions + input.preserveRegions)
        )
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
