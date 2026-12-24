//
//  VoxelLoadCaseSolver.swift
//  Kernfield - Open Engineering Workbench
//
//  Several load cases on one voxel grid. Each case is solved on its own;
//  forces of different cases are never added, so opposite loads cannot cancel.
//

import Foundation

/// Solves every load case of a domain. Cases with the same supports share one
/// factorisation or multigrid setup, the larger part of a solve.
final class VoxelLoadCaseSolver: @unchecked Sendable {
    let cases: [GenerativeDesignDomain.LoadCase]
    private var solvers: [VoxelHexSolver] = []
    /// Solver of each case.
    private var solverIndex: [Int] = []

    init(domain: GenerativeDesignDomain, poissonsRatio: Double) {
        cases = domain.cases
        let inMesh = domain.inMesh
        for item in cases {
            if let known = solvers.firstIndex(where: { $0.loads.fixed == item.loads.fixed }) {
                solverIndex.append(known)
            } else {
                solverIndex.append(solvers.count)
                solvers.append(VoxelHexSolver(grid: domain.grid, poissonsRatio: poissonsRatio, inMesh: inMesh, loads: item.loads))
            }
        }
    }

    func solve(moduli: [Double], initial: [VoxelHexSolution]? = nil, tolerance: Double) -> [VoxelHexSolution] {
        let prepared = solvers.map { $0.prepare(moduli: moduli) }
        return cases.indices.map { i in
            solvers[solverIndex[i]].solve(moduli: moduli, initial: initial?[i].displacement, tolerance: tolerance,
                                          force: cases[i].loads.force, prepared: prepared[solverIndex[i]])
        }
    }

    func elementEnergies(_ solutions: [VoxelHexSolution]) -> [[Double]] {
        solutions.indices.map { solvers[solverIndex[$0]].elementEnergies(solutions[$0].displacement) }
    }

    func elementVonMises(_ solutions: [VoxelHexSolution], moduli: [Double]) -> [[Double]] {
        solutions.indices.map { solvers[solverIndex[$0]].elementVonMises(solutions[$0].displacement, moduli: moduli) }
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
