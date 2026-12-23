//
//  FEMErrorEstimator.swift
//  Kernfield - Open Engineering Workbench
//
//  Zienkiewicz-Zhu error estimate: the stress of each element against the
//  smoothed nodal stress. Large where the stress gradient is steep for the mesh.
//

import Foundation
import simd

struct FEMErrorEstimate: Sendable {
    /// Estimated discretisation error in the energy norm [%].
    var relativeErrorPercent: Double
    /// Target element size at the corner nodes [mm], by node ID.
    var nodalSizesMillimetres: [Int: Double]
    /// Nodes the adapted mesh is expected to have.
    var predictedNodes: Int
    /// True with plasticity or large deformation, where the element stress
    /// can not be rebuilt from the displacements.
    var isIndicator: Bool

    struct Input {
        var results: FEMNodalResults
        var materials: [Int: EngineeringMaterial] = [:]
        var material: EngineeringMaterial
        /// Free thermal strain α·ΔT.
        var thermalStrain: [Int: Double] = [:]
        var isElastic = true
        var targetPercent: Double
        var maximumNodes: Int
        var minimumSizeMillimetres: Double
        var maximumSizeMillimetres: Double
    }

    /// Nil for meshes without tetrahedra or results without stress.
    static func estimate(_ input: Input) -> FEMErrorEstimate? {
        let nodes = input.results.nodes, elements = input.results.elements
        guard let first = elements.first, first.count == 10 || first.count == 4, nodes.contains(where: { $0.stress != nil }) else { return nil }
        let isQuadratic = first.count == 10
        let order: Double = isQuadratic ? 2 : 1
        let points = FEMTet10.gaussPoints
        let shapes = points.map(FEMTet10.shape), derivatives = points.map(FEMTet10.derivatives)
        let linear = [SIMD3<Double>(-1, -1, -1), SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]

        var errors = [Double](repeating: 0, count: elements.count)
        var sizes = [Double](repeating: 0, count: elements.count)
        var energy = 0.0, errorSum = 0.0
        for (index, element) in elements.enumerated() where element.count == first.count {
            let n = element.map { nodes[Int($0)] }
            let body = index < input.results.elementBodies.count ? input.results.elementBodies[index] : 1
            let material = input.materials[body] ?? input.material
            let e = material.youngsModulusPa, nu = material.poissonsRatio
            let mu: Double = e / (2 * (1 + nu)), lambda: Double = e * nu / ((1 + nu) * (1 - 2 * nu))
            let thermal: Double = (input.thermalStrain[body] ?? 0) * (3 * lambda + 2 * mu)
            let x = n.map(\.position)
            var mean = FEMStress()
            if !input.isElastic {
                for node in n.prefix(4) { mean = mean + (node.stress ?? FEMStress()) * 0.25 }
            }
            var elementError = 0.0, elementEnergy = 0.0
            for q in points.indices {
                let d = isQuadratic ? derivatives[q] : linear
                let j = FEMTet10.jacobian(x, d)
                let determinant = j.determinant
                guard determinant > 0 else { continue }
                var smooth = FEMStress()
                if isQuadratic {
                    for i in 0..<10 { smooth = smooth + (n[i].stress ?? FEMStress()) * shapes[q][i] }
                } else {
                    let p = points[q]
                    let w: [Double] = [1 - p.x - p.y - p.z, p.x, p.y, p.z]
                    for i in 0..<4 { smooth = smooth + (n[i].stress ?? FEMStress()) * w[i] }
                }
                var raw = mean
                if input.isElastic {
                    let inverse = j.inverse.transpose
                    var g = simd_double3x3()   // ∂u_i/∂x_j with u in rows
                    for i in x.indices {
                        let grad = inverse * d[i], u = n[i].displacement
                        g += simd_double3x3(columns: (u * grad.x, u * grad.y, u * grad.z))
                    }
                    let volumetric: Double = lambda * (g[0][0] + g[1][1] + g[2][2]) - thermal
                    raw = FEMStress(xx: volumetric + 2 * mu * g[0][0], yy: volumetric + 2 * mu * g[1][1], zz: volumetric + 2 * mu * g[2][2],
                                    xy: mu * (g[1][0] + g[0][1]), yz: mu * (g[2][1] + g[1][2]), zx: mu * (g[0][2] + g[2][0]))
                }
                let weight = determinant / 24
                elementError += weight * complementaryEnergy(smooth - raw, e: e, nu: nu)
                elementEnergy += weight * complementaryEnergy(smooth, e: e, nu: nu)
            }
            errors[index] = elementError.squareRoot()
            energy += elementEnergy
            errorSum += elementError
            let volume = abs(simd_dot(x[1] - x[0], simd_cross(x[2] - x[0], x[3] - x[0]))) / 6
            // Edge of the regular tetrahedron with this volume.
            sizes[index] = cbrt(volume * 8.485281374) * 1000
        }
        guard energy > 0, errorSum.isFinite else { return nil }
        let relative = (errorSum / (energy + errorSum)).squareRoot() * 100

        // Equal error in every element of the new mesh.
        let permitted = max(input.targetPercent, 0.1) / 100 * ((energy + errorSum) / Double(elements.count)).squareRoot()
        var wanted = zip(errors, sizes).map { error, size -> Double in
            let factor = error > 0 ? pow(permitted / error, 1 / (order + 0.5)) : 1.5
            return min(max(size * min(max(factor, 0.25), 1.5), input.minimumSizeMillimetres), input.maximumSizeMillimetres)
        }
        // Respect the node budget by coarsening everything alike.
        func nodeCount() -> Double {
            var count = 0.0
            for (new, old) in zip(wanted, sizes) where new > 0 { count += pow(old / new, 3) }
            return count * Double(nodes.count) / Double(elements.count)
        }
        for _ in 0..<12 {
            let ratio = nodeCount() / Double(max(input.maximumNodes, 1000))
            guard ratio > 1.02 else { break }
            let factor = cbrt(ratio)
            wanted = wanted.map { min($0 * factor, input.maximumSizeMillimetres) }
        }
        var sum: [Int: (Double, Double)] = [:]
        for (index, element) in elements.enumerated() where wanted[index] > 0 {
            for corner in element.prefix(4) {
                let id = nodes[Int(corner)].id
                let old = sum[id] ?? (0, 0)
                // Geometric mean of the surrounding elements.
                sum[id] = (old.0 + log(wanted[index]), old.1 + 1)
            }
        }
        return FEMErrorEstimate(relativeErrorPercent: relative, nodalSizesMillimetres: sum.mapValues { exp($0.0 / $0.1) },
                                predictedNodes: Int(nodeCount()), isIndicator: !input.isElastic)
    }

    /// σ : C⁻¹ : σ
    private static func complementaryEnergy(_ s: FEMStress, e: Double, nu: Double) -> Double {
        let normal: Double = s.xx * s.xx + s.yy * s.yy + s.zz * s.zz
        let shear: Double = 2 * (s.xy * s.xy + s.yz * s.yz + s.zx * s.zx)
        return ((1 + nu) * (normal + shear) - nu * s.trace * s.trace) / e
    }
}
