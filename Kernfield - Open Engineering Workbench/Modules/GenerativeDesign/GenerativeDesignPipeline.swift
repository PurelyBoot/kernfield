//
//  GenerativeDesignPipeline.swift
//  Kernfield - Open Engineering Workbench
//
//  Generative design driven by the manufacturing process: build the grid
//  problem, optimise through the process filter, post-process into a binary
//  part that meets the process rules exactly, and evaluate that part.
//

import Foundation
import simd

struct GenerativeDesignResult: Identifiable, Sendable {
    var id = UUID()
    var process: ManufacturingProcess
    /// Settings as run (resolved tool axis for "auto").
    var settings: GenerativeDesignSettings
    var domain: GenerativeDesignDomain
    /// Optimised (manufacturable) density field of the last iterate.
    var densities: [Float]
    /// Final binary part on the design grid.
    var solid: [Bool]
    var history: [TopologyOptimizationIterate]
    var converged: Bool
    var checks: [ManufacturingRuleCheck]
    var notes: [String]
    var pocketFloorsMillimetres: [Double]
    /// Compliance Fᵀu of the final part and of the full design space [J].
    var compliance: Double
    var baselineCompliance: Double
    var massKilograms: Double
    var baselineMassKilograms: Double
    var maxDisplacementMetres: Double
    var peakVonMisesPa: Double
    var yieldStrengthPa: Double?
    /// Von Mises at the element centres of the final part [Pa].
    var elementVonMises: [Float]
    var solverIterations: Int
    var finishedAt = Date()

    var voxelSolid: VoxelSolid { domain.voxelSolid(solid) }
    var solidFraction: Double {
        let design = domain.designable.indices.filter { domain.designable[$0] || domain.passiveSolid[$0] }
        guard !design.isEmpty else { return 0 }
        return Double(design.filter { solid[$0] }.count) / Double(design.count)
    }
    /// Stiffness relative to the full design space (C₀ / C).
    var relativeStiffness: Double { compliance > 0 ? baselineCompliance / compliance : 0 }
    var massReduction: Double { baselineMassKilograms > 0 ? 1 - massKilograms / baselineMassKilograms : 0 }
    /// Stiffness per mass relative to the full design space.
    var specificStiffness: Double { massKilograms > 0 && baselineMassKilograms > 0 ? relativeStiffness * baselineMassKilograms / massKilograms : 0 }
    var allRulesPassed: Bool { checks.allSatisfy(\.passed) }
}

enum GenerativeDesignPipeline {
    typealias Progress = @Sendable (String, Double) -> Void

    /// The thinnest direction of the design space is the natural tool axis of a plate-like part.
    static func automaticToolAxis(_ domain: GenerativeDesignDomain) -> GridAxisDirection {
        var low = SIMD3<Int>(Int.max, Int.max, Int.max), high = SIMD3<Int>(-1, -1, -1)
        let inMesh = domain.inMesh
        for e in inMesh.indices where inMesh[e] {
            let p = SIMD3(e % domain.grid.nx, (e / domain.grid.nx) % domain.grid.ny, e / (domain.grid.nx * domain.grid.ny))
            low = pointwiseMin(low, p)
            high = pointwiseMax(high, p)
        }
        let extent = SIMD3<Double>(high &- low &+ 1) * domain.cellMillimetres
        let axis = extent.x <= extent.y && extent.x <= extent.z ? 0 : (extent.y <= extent.z ? 1 : 2)
        return GridAxisDirection.from(axis: axis, sign: 1)
    }

    static func run(input: GenerativeDesignInput, settings original: GenerativeDesignSettings,
                    isCancelled: @Sendable () -> Bool = { false }, onProgress: Progress = { _, _ in },
                    onIterate: @Sendable (TopologyOptimizationIterate) -> Void = { _ in }) throws -> GenerativeDesignResult {
        var settings = original
        onProgress(L("Building the voxel problem…"), 0.03)
        let domain = try GenerativeDesignDomain.build(input: input, settings: settings)
        if settings.process == .milling3Axis && settings.autoToolAxis { settings.toolAxis = automaticToolAxis(domain) }
        let dims = domain.dims
        let cell = domain.cellMillimetres
        let radius = settings.effectiveFilterRadius(cell: cell.max())

        let chain: DesignChain
        var bands: MillingBandLayout?
        var access: AccessibilityFilter?
        var overhang: OverhangFilter?
        var options = DensityOptimizationOptions(volumeFraction: min(0.95, max(0.02, settings.volumeFraction)),
                                                 penalty: settings.penalty, filterRadius: radius,
                                                 maxIterations: max(1, settings.maxIterations))
        options.betaStart = 1
        options.betaMax = 8
        options.betaInterval = max(5, settings.maxIterations / 5)
        switch settings.process {
        case .milling3Axis:
            let layout = MillingBandLayout(dims: dims, cell: cell, toolAxis: settings.toolAxis, strategy: settings.pocketStrategy,
                                           floorMillimetres: settings.floorThicknessMillimetres, depthStepMillimetres: settings.depthStepMillimetres)
            bands = layout
            chain = .bands(layout)
        case .milling5Axis:
            let filter = AccessibilityFilter(dims: dims, directions: AccessibilityFilter.directions(
                mainAxis: settings.mainAxis, approach: settings.approachSet, coneHalfAngleDegrees: settings.coneHalfAngleDegrees))
            access = filter
            chain = .free(projection: .accessibility(filter))
            options.move = 0.1
        case .laserPowderBed:
            let filter = OverhangFilter(dims: dims, cell: cell, buildDirection: settings.buildDirection,
                                        overhangAngleDegrees: settings.overhangAngleDegrees, fixedSolid: domain.passiveSolid)
            overhang = filter
            chain = .free(projection: .overhang(filter))
        }
        let parametrization = DensityParametrization(dims: dims, spacing: cell, designable: domain.designable,
                                                     passiveSolid: domain.passiveSolid, chain: chain, filterRadius: radius)
        let inMesh = domain.inMesh
        let solver = VoxelLoadCaseSolver(domain: domain, poissonsRatio: input.poissonsRatio)
        let baselineModuli = inMesh.map { $0 ? input.youngsModulusPa : 0 }
        let baseline = solver.solve(moduli: baselineModuli, tolerance: 1e-8)
        let factors = VoxelLoadCaseSolver.factors(weights: domain.cases.map(\.weight), baseline: baseline.map(\.compliance))
        func combined(_ solutions: [VoxelHexSolution]) -> Double { zip(factors, solutions).reduce(0) { $0 + $1.0 * $1.1.compliance } }
        let evaluator = LoadCaseComplianceEvaluator(solver: solver, youngsModulus: input.youngsModulusPa, factors: factors)

        onProgress(L("Optimising…"), 0.08)
        let maxIterations = Double(options.maxIterations)
        let optimum = DensityOptimizer.run(parametrization: parametrization, evaluator: evaluator, inMesh: inMesh, options: options,
                                           isCancelled: isCancelled) { iterate in
            onIterate(iterate)
            onProgress(String(format: L("Iteration %d · compliance %.4g J · volume %.0f%%"), iterate.iteration, iterate.compliance, iterate.volumeFraction * 100),
                       0.08 + 0.8 * Double(iterate.iteration) / maxIterations)
        }
        if optimum.cancelled { throw CancellationError() }

        onProgress(L("Applying the process rules…"), 0.9)
        let post: GenerativePostProcessResult
        switch settings.process {
        case .milling3Axis:
            post = GenerativeDesignPostProcess.milling3Axis(domain: domain, bands: bands!,
                                                            bandDensities: parametrization.bandDensities(optimum.variables, beta: optimum.beta),
                                                            settings: settings, toolAxis: settings.toolAxis)
        case .milling5Axis:
            post = GenerativeDesignPostProcess.milling5Axis(domain: domain, densities: optimum.densities, settings: settings, access: access!)
        case .laserPowderBed:
            post = GenerativeDesignPostProcess.laserPowderBed(domain: domain, densities: optimum.densities, settings: settings, overhang: overhang!)
        }

        onProgress(L("Evaluating the final part…"), 0.95)
        let eMin = options.minimumStiffnessRatio
        let finalModuli = inMesh.indices.map { inMesh[$0] ? input.youngsModulusPa * (post.solid[$0] ? 1 : eMin) : 0 }
        let final = solver.solve(moduli: finalModuli, initial: evaluator.lastSolutions, tolerance: 1e-8)
        let stress = VoxelLoadCaseSolver.envelope(solver.elementVonMises(final, moduli: finalModuli))
        var peak = 0.0
        for e in stress.indices where post.solid[e] { peak = max(peak, stress[e]) }
        let cellVolume = domain.grid.elementVolume
        let mass = Double(post.solid.filter { $0 }.count) * cellVolume * input.densityKgM3
        let baselineMass = Double(inMesh.filter { $0 }.count) * cellVolume * input.densityKgM3
        var notes = domain.notes + post.notes
        if !optimum.converged {
            notes.append(String(format: L("Stopped after %d iterations before the design change fell below 1%%."), optimum.history.count))
        }
        if domain.cases.count > 1 {
            notes.append(L("\(domain.cases.count) load cases, each solved on its own. Stress and displacement are the largest of all cases."))
        }
        if let open = final.first(where: { !$0.converged }) {
            notes.append(String(format: L("The final solve reached a relative residual of %.1e only."), open.relativeResidual))
        }
        onProgress(L("Done."), 1)
        return GenerativeDesignResult(
            process: settings.process, settings: settings, domain: domain,
            densities: optimum.densities.map(Float.init), solid: post.solid,
            history: optimum.history, converged: optimum.converged, checks: post.checks, notes: notes,
            pocketFloorsMillimetres: post.pocketFloorsMillimetres,
            compliance: combined(final), baselineCompliance: combined(baseline),
            massKilograms: mass, baselineMassKilograms: baselineMass,
            maxDisplacementMetres: final.map(solver.maxDisplacement).max() ?? 0, peakVonMisesPa: peak,
            yieldStrengthPa: input.yieldStrengthPa, elementVonMises: stress.map(Float.init),
            solverIterations: evaluator.totalIterations + final.reduce(0) { $0 + $1.iterations })
    }
}
