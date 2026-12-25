//
//  VoxelEigenSolver.swift
//  Kernfield - Open Engineering Workbench
//
//  Lowest natural frequency and lowest buckling load of a voxel part, from
//  subspace iteration with the solver of the optimiser. Both are the largest μ
//  of B φ = μ K φ: with the mass matrix μ = 1/ω², with the negative geometric
//  stiffness μ = 1/λ. Full bricks bend slightly too stiffly, so walls of one or
//  two cells come out too high.
//

import Accelerate
import Foundation
import simd

enum VoxelEigenSolver {
    /// Lowest natural frequency [Hz]; nil when the iteration fails. `nodeMass` is one
    /// lumped mass per node [kg].
    static func lowestFrequency(solver: VoxelHexSolver, moduli: [Double], nodeMass: [Double]) -> Double? {
        var mass = [Double](repeating: 0, count: solver.grid.dofCount)
        for n in nodeMass.indices { for c in 0..<3 { mass[3 * n + c] = nodeMass[n] } }
        guard let mu = largestValue(solver: solver, moduli: moduli, vectors: 4, apply: { vDSP.multiply(mass, $0) }), mu > 0 else { return nil }
        return 1 / (2 * .pi * mu.squareRoot())
    }

    /// Factor on the load at which the part buckles; infinity when it cannot.
    /// `stress` holds xx, yy, zz, xy, yz, zx per element [Pa].
    static func bucklingFactor(solver: VoxelHexSolver, moduli: [Double], solid: [Bool], stress: [SIMD8<Double>]) -> Double? {
        let grid = solver.grid
        let elements = solid.indices.filter { solid[$0] }
        let basis = geometricBasis(size: SIMD3(grid.dx, grid.dy, grid.dz))
        var nodes = [Int32](), matrices = [Double](repeating: 0, count: elements.count * 64)
        nodes.reserveCapacity(elements.count * 8)
        for (row, e) in elements.enumerated() {
            nodes += grid.elementNodes(e).map(Int32.init)
            for component in 0..<6 {
                let s = stress[e][component]
                guard s != 0 else { continue }
                for i in 0..<64 { matrices[row * 64 + i] += s * basis[component][i] }
            }
        }
        guard let mu = largestValue(solver: solver, moduli: moduli, vectors: 6, apply: { u in
            var out = [Double](repeating: 0, count: u.count)
            out.withUnsafeMutableBufferPointer { out in
                u.withUnsafeBufferPointer { u in
                    matrices.withUnsafeBufferPointer { matrices in
                        nodes.withUnsafeBufferPointer { nodes in
                            for row in 0..<elements.count {
                                for a in 0..<8 {
                                    var x = 0.0, y = 0.0, z = 0.0
                                    for b in 0..<8 {
                                        let g = matrices[row * 64 + a * 8 + b], n = Int(nodes[row * 8 + b]) * 3
                                        x += g * u[n]; y += g * u[n + 1]; z += g * u[n + 2]
                                    }
                                    let n = Int(nodes[row * 8 + a]) * 3
                                    out[n] -= x; out[n + 1] -= y; out[n + 2] -= z
                                }
                            }
                        }
                    }
                }
            }
            return out
        }) else { return nil }
        return mu > 0 ? 1 / mu : .infinity
    }

    /// ∫ ∇Nₐ·σ·∇N_b for each unit stress component (8 × 8, row-major).
    private static func geometricBasis(size h: SIMD3<Double>) -> [[Double]] {
        var basis = [[Double]](repeating: [Double](repeating: 0, count: 64), count: 6)
        let weight = h.x * h.y * h.z / 8
        for corner in VoxelHexElement.corners {
            let b = VoxelHexElement.strainMatrix(at: corner / 3.0.squareRoot(), size: h)
            let gradient = (0..<8).map { a in SIMD3(b[3 * a], b[24 + 3 * a + 1], b[48 + 3 * a + 2]) }
            for i in 0..<8 {
                for j in 0..<8 {
                    let p = gradient[i], q = gradient[j], at = i * 8 + j
                    basis[0][at] += weight * p.x * q.x
                    basis[1][at] += weight * p.y * q.y
                    basis[2][at] += weight * p.z * q.z
                    basis[3][at] += weight * (p.x * q.y + p.y * q.x)
                    basis[4][at] += weight * (p.y * q.z + p.z * q.y)
                    basis[5][at] += weight * (p.z * q.x + p.x * q.z)
                }
            }
        }
        return basis
    }

    /// Largest μ of B φ = μ K φ.
    private static func largestValue(solver: VoxelHexSolver, moduli: [Double], vectors: Int, apply: ([Double]) -> [Double]) -> Double? {
        let count = solver.grid.dofCount
        let prepared = solver.prepare(moduli: moduli)
        // Reproducible start: three rigid shifts and a mixed remainder.
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        var images: [[Double]] = (0..<vectors).map { k in
            var v = [Double](repeating: 0, count: count)
            for i in v.indices {
                seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                let noise = Double(seed >> 33) / Double(1 << 31) * 2 - 1
                v[i] = (k < 3 && i % 3 == k ? 1 : 0) + (k < 3 ? 0.05 : 1) * noise
            }
            return apply(vDSP.multiply(v, solver.freeMask))
        }
        var starts: [[Double]?] = Array(repeating: nil, count: vectors)
        var previous = 0.0
        for iteration in 0..<40 {
            var shapes: [[Double]] = [], sources: [[Double]] = []
            for (image, start) in zip(images, starts) {
                let source = vDSP.multiply(image, solver.freeMask)
                let solution = solver.solve(moduli: moduli, initial: start, tolerance: 1e-5, force: source, prepared: prepared)
                let energy = vDSP.dot(solution.displacement, source)
                guard energy > 0, energy.isFinite else { continue }
                let scale = 1 / energy.squareRoot()
                shapes.append(vDSP.multiply(scale, solution.displacement))
                sources.append(vDSP.multiply(scale, source))
            }
            guard !shapes.isEmpty else { return iteration == 0 ? 0 : nil }
            let mapped = shapes.map(apply)
            let m = shapes.count
            var a = [[Double]](repeating: [Double](repeating: 0, count: m), count: m), b = a
            for i in 0..<m {
                for j in 0..<m {
                    a[i][j] = 0.5 * (vDSP.dot(shapes[i], sources[j]) + vDSP.dot(shapes[j], sources[i]))
                    b[i][j] = 0.5 * (vDSP.dot(shapes[i], mapped[j]) + vDSP.dot(shapes[j], mapped[i]))
                }
            }
            guard let modes = generalisedModes(b, a) else { return previous != 0 ? previous : nil }
            let value = modes.values[0]
            func combine(_ source: [[Double]], _ weights: [Double]) -> [Double] {
                var out = [Double](repeating: 0, count: count)
                for (vector, weight) in zip(source, weights) { vDSP.add(multiplication: (vector, weight), out, result: &out) }
                return out
            }
            if iteration > 1, abs(value - previous) <= 2e-3 * abs(value) { return value }
            previous = value
            images = modes.vectors.map { combine(mapped, $0) }
            starts = zip(modes.vectors, modes.values).map { vector, value in combine(shapes, vector.map { $0 * value }) }
        }
        return previous
    }

    /// Small dense problem B x = μ A x (A positive definite), largest μ first.
    static func generalisedModes(_ b: [[Double]], _ a: [[Double]]) -> (values: [Double], vectors: [[Double]])? {
        // Directions that A does not see are dropped through its own modes.
        let base = symmetricModes(a)
        guard let strongest = base.values.first, strongest > 0 else { return nil }
        let kept = base.values.indices.filter { base.values[$0] > 1e-9 * strongest }
        let reduced = kept.map { k in base.vectors[k].map { $0 / base.values[k].squareRoot() } }
        let small = reduced.map { p in
            reduced.map { q in p.indices.reduce(0.0) { sum, i in sum + p[i] * zip(b[i], q).reduce(0) { $0 + $1.0 * $1.1 } } }
        }
        let modes = symmetricModes(small)
        let vectors = modes.vectors.map { v in a.indices.map { i in kept.indices.reduce(0.0) { $0 + v[$1] * reduced[$1][i] } } }
        return (modes.values, vectors)
    }

    /// Jacobi rotations; largest value first, one vector per value.
    static func symmetricModes(_ matrix: [[Double]]) -> (values: [Double], vectors: [[Double]]) {
        var a = matrix
        let n = a.count
        var v = (0..<n).map { i in (0..<n).map { $0 == i ? 1.0 : 0.0 } }
        for _ in 0..<60 {
            var off = 0.0, all = 0.0
            for i in 0..<n { for j in 0..<n { all += a[i][j] * a[i][j]; if i != j { off += a[i][j] * a[i][j] } } }
            if off <= 1e-26 * all { break }
            for p in 0..<n {
                for q in (p + 1)..<max(n, p + 1) where a[p][q] != 0 {
                    let theta = (a[q][q] - a[p][p]) / (2 * a[p][q])
                    let t = (theta >= 0 ? 1 : -1) / (abs(theta) + (theta * theta + 1).squareRoot())
                    let c = 1 / (t * t + 1).squareRoot(), s = t * c
                    for k in 0..<n { let x = a[k][p], y = a[k][q]; a[k][p] = c * x - s * y; a[k][q] = s * x + c * y }
                    for k in 0..<n { let x = a[p][k], y = a[q][k]; a[p][k] = c * x - s * y; a[q][k] = s * x + c * y }
                    for k in 0..<n { let x = v[p][k], y = v[q][k]; v[p][k] = c * x - s * y; v[q][k] = s * x + c * y }
                }
            }
        }
        let order = (0..<n).sorted { a[$0][$0] > a[$1][$1] }
        return (order.map { a[$0][$0] }, order.map { v[$0] })
    }
}
