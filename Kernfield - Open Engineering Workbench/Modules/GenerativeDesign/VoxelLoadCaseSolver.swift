//
//  VoxelLoadCaseSolver.swift
//  Kernfield - Open Engineering Workbench
//
//  Several load cases on one voxel grid. Each case is solved on its own;
//  forces of different cases are never added, so opposite loads cannot cancel.
//

import Accelerate
import Foundation

/// Solves every load case of a domain. Cases with the same supports share one
/// factorisation or multigrid setup, the larger part of a solve.
final class VoxelLoadCaseSolver: @unchecked Sendable {
    /// The cases to judge. With tilted loads every case is followed by its four variants.
    let cases: [GenerativeDesignDomain.LoadCase]
    /// Case of the user each entry of `cases` belongs to, and whether it is that case itself.
    let origins: [(index: Int, isOriginal: Bool)]
    private var solvers: [VoxelHexSolver] = []
    /// Solver of each solved load.
    private var solverIndex: [Int] = []
    private let solved: [GenerativeDesignDomain.LoadCase]
    /// How each entry of `cases` follows from the solved loads: base ± sideways part.
    private let parts: [(base: Int, side: Int?, sign: Double)]

    /// `sideways` lists, per case of the user, the domain cases that hold only the
    /// sideways part of its tilted loads. The equations are linear: two extra solves
    /// give the four variants "tilted to either side about two axes".
    init(domain: GenerativeDesignDomain, poissonsRatio: Double, elasticity: [Double]? = nil, sideways: [UUID: [UUID]] = [:]) {
        let raw = domain.cases
        let helpers = Set(sideways.values.flatMap { $0 })
        var cases: [GenerativeDesignDomain.LoadCase] = [], origins: [(index: Int, isOriginal: Bool)] = []
        var parts: [(base: Int, side: Int?, sign: Double)] = []
        for (number, base) in raw.indices.filter({ !helpers.contains(raw[$0].id) }).enumerated() {
            let sides = (sideways[raw[base].id] ?? []).compactMap { id in raw.firstIndex { $0.id == id } }
            var item = raw[base]
            item.weight /= Double(1 + 2 * sides.count)
            cases.append(item); origins.append((number, true)); parts.append((base, nil, 0))
            for side in sides {
                for sign in [1.0, -1.0] {
                    var variant = item
                    vDSP.add(multiplication: (raw[side].loads.force, sign), raw[base].loads.force, result: &variant.loads.force)
                    cases.append(variant); origins.append((number, false)); parts.append((base, side, sign))
                }
            }
        }
        self.cases = cases
        self.origins = origins
        self.parts = parts
        solved = raw
        let inMesh = domain.inMesh
        for item in raw {
            if let known = solvers.firstIndex(where: { $0.loads.fixed == item.loads.fixed }) {
                solverIndex.append(known)
            } else {
                solverIndex.append(solvers.count)
                solvers.append(VoxelHexSolver(grid: domain.grid, poissonsRatio: poissonsRatio, inMesh: inMesh, loads: item.loads, elasticity: elasticity))
            }
        }
    }

    func solve(moduli: [Double], initial: [VoxelHexSolution]? = nil, tolerance: Double) -> [VoxelHexSolution] {
        let prepared = solvers.map { $0.prepare(moduli: moduli) }
        var starts = [[Double]?](repeating: nil, count: solved.count)
        if let initial {
            for (index, part) in parts.enumerated() {
                if let side = part.side {
                    // Base + side, followed by base − side.
                    if part.sign > 0 { starts[side] = vDSP.multiply(0.5, vDSP.subtract(initial[index].displacement, initial[index + 1].displacement)) }
                } else {
                    starts[part.base] = initial[index].displacement
                }
            }
        }
        let own = solved.indices.map { i in
            solvers[solverIndex[i]].solve(moduli: moduli, initial: starts[i], tolerance: tolerance,
                                          force: solved[i].loads.force, prepared: prepared[solverIndex[i]])
        }
        return parts.enumerated().map { index, part in
            guard let side = part.side else { return own[part.base] }
            let u = vDSP.add(own[part.base].displacement, vDSP.multiply(part.sign, own[side].displacement))
            return VoxelHexSolution(displacement: u, compliance: vDSP.dot(cases[index].loads.force, u),
                                    iterations: part.sign > 0 ? own[side].iterations : 0,
                                    relativeResidual: max(own[part.base].relativeResidual, own[side].relativeResidual),
                                    converged: own[part.base].converged && own[side].converged)
        }
    }

    /// Solver with the supports of a case.
    func solver(ofCase index: Int) -> VoxelHexSolver { solvers[solverIndex[parts[index].base]] }
    /// One solver per set of supports.
    var distinctSolvers: [VoxelHexSolver] { solvers }

    func elementEnergies(_ solutions: [VoxelHexSolution]) -> [[Double]] {
        solutions.indices.map { solver(ofCase: $0).elementEnergies(solutions[$0].displacement) }
    }

    func elementVonMises(_ solutions: [VoxelHexSolution], moduli: [Double]) -> [[Double]] {
        solutions.indices.map { solver(ofCase: $0).elementVonMises(solutions[$0].displacement, moduli: moduli) }
    }

    func elementStress(_ solution: VoxelHexSolution, ofCase index: Int, moduli: [Double]) -> [SIMD8<Double>] {
        solver(ofCase: index).elementStress(solution.displacement, moduli: moduli)
    }

    func maxDisplacement(_ solution: VoxelHexSolution) -> Double { solvers[0].maxDisplacement(solution.displacement) }

    static func envelope(_ stresses: [[Double]]) -> [Double] {
        guard var worst = stresses.first else { return [] }
        for other in stresses.dropFirst() { for e in worst.indices { worst[e] = max(worst[e], other[e]) } }
        return worst
    }

    /// Factors of the weighted sum that is minimised. The compliance of each case is
    /// measured against that of the full part; otherwise the case with the largest
    /// force would decide alone. A single case keeps the factor 1.
    static func factors(weights: [Double], baseline: [Double]) -> [Double] {
        let usable = weights.contains { $0 > 0 } ? weights : weights.map { _ in 1 }
        let total = usable.reduce(0, +)
        let mean = zip(usable, baseline).reduce(0) { $0 + $1.0 * $1.1 } / total
        return zip(usable, baseline).map { weight, reference in
            reference > 0 && mean > 0 ? weight / total * mean / reference : weight / total
        }
    }
}

/// Weighted sum of the load case compliances for the optimiser, with warm starts.
final class LoadCaseComplianceEvaluator: ComplianceEvaluator {
    let solver: VoxelLoadCaseSolver
    let youngsModulus: Double
    let factors: [Double]
    let tolerance: Double
    private(set) var lastSolutions: [VoxelHexSolution]?
    private(set) var totalIterations = 0

    init(solver: VoxelLoadCaseSolver, youngsModulus: Double, factors: [Double], tolerance: Double = 1e-6) {
        self.solver = solver
        self.youngsModulus = youngsModulus
        self.factors = factors
        self.tolerance = tolerance
    }

    func evaluate(moduli: [Double]) -> (compliance: Double, energies: [Double]) {
        let solutions = solver.solve(moduli: moduli.map { $0 * youngsModulus }, initial: lastSolutions, tolerance: tolerance)
        lastSolutions = solutions
        totalIterations += solutions.reduce(0) { $0 + $1.iterations }
        var compliance = 0.0
        var energies = [Double](repeating: 0, count: moduli.count)
        for (index, own) in solver.elementEnergies(solutions).enumerated() {
            compliance += factors[index] * solutions[index].compliance
            let factor = factors[index] * youngsModulus
            for e in energies.indices { energies[e] += factor * own[e] }
        }
        return (compliance, energies)
    }
}

/// Mirror partner of every grid element about the middle of the part.
enum VoxelMirror {
    /// `axis` 0…2 is the normal of the mirror plane. Elements without a partner map to themselves.
    static func partners(dims: SIMD3<Int>, axis: Int, inMesh: [Bool]) -> [Int] {
        var low = Int.max, high = -1
        func position(_ e: Int) -> SIMD3<Int> { SIMD3(e % dims.x, (e / dims.x) % dims.y, e / (dims.x * dims.y)) }
        for e in inMesh.indices where inMesh[e] {
            let c = position(e)[axis]
            low = min(low, c); high = max(high, c)
        }
        return inMesh.indices.map { e in
            var p = position(e)
            p[axis] = low + high - p[axis]
            guard high >= 0, p[axis] >= 0, p[axis] < dims[axis] else { return e }
            return (p.z * dims.y + p.y) * dims.x + p.x
        }
    }

    /// Share of elements whose partner is of the same kind; 1 for a symmetric part.
    static func agreement(_ mask: [Bool], partners: [Int]) -> Double {
        var same = 0, total = 0
        for e in mask.indices where mask[e] || mask[partners[e]] { total += 1; if mask[e] == mask[partners[e]] { same += 1 } }
        return total > 0 ? Double(same) / Double(total) : 1
    }
}
