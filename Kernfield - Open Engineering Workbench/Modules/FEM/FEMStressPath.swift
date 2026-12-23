//
//  FEMStressPath.swift
//  Kernfield - Open Engineering Workbench
//
//  Stress and displacement along a freely chosen line through the part.
//

import Foundation
import simd

enum FEMPathQuantity: String, CaseIterable, Identifiable, Sendable {
    case vonMises, maximumPrincipal, minimumPrincipal, xx, yy, zz, xy, yz, zx, alongPath, displacement
    var id: String { rawValue }
    var title: String {
        switch self {
        case .vonMises: return L("von Mises stress")
        case .maximumPrincipal: return L("Largest principal stress")
        case .minimumPrincipal: return L("Smallest principal stress")
        case .xx: return "σx"
        case .yy: return "σy"
        case .zz: return "σz"
        case .xy: return "τxy"
        case .yz: return "τyz"
        case .zx: return "τzx"
        case .alongPath: return L("Normal stress along the path")
        case .displacement: return L("Displacement")
        }
    }
    var unit: String { self == .displacement ? "mm" : "MPa" }
}

struct FEMPathSample: Equatable, Sendable, Identifiable {
    var id: Int
    /// From the start of the path [mm].
    var distance: Double
    /// [mm]
    var position: SIMD3<Double>
    var direction: SIMD3<Double>
    /// Nil where the path leaves the material.
    var stress: FEMStress?
    /// [m]
    var displacement: SIMD3<Double>?

    /// In MPa or mm.
    func value(_ quantity: FEMPathQuantity) -> Double? {
        if quantity == .displacement { return displacement.map { simd_length($0) * 1000 } }
        guard let s = stress else { return nil }
        let pascal: Double
        switch quantity {
        case .vonMises: pascal = s.vonMises
        case .maximumPrincipal: pascal = s.principal.x
        case .minimumPrincipal: pascal = s.principal.z
        case .xx: pascal = s.xx
        case .yy: pascal = s.yy
        case .zz: pascal = s.zz
        case .xy: pascal = s.xy
        case .yz: pascal = s.yz
        case .zx: pascal = s.zx
        case .alongPath:
            let d = direction
            let normal: Double = s.xx * d.x * d.x + s.yy * d.y * d.y + s.zz * d.z * d.z
            let shear: Double = s.xy * d.x * d.y + s.yz * d.y * d.z + s.zx * d.z * d.x
            pascal = normal + 2 * shear
        case .displacement: return nil
        }
        return pascal / 1e6
    }
}

/// Membrane and bending parts of the stress along a straight section
/// (ASME VIII-2, Annex 5-A), von Mises of the linearised tensors [Pa].
struct FEMLinearisedStress: Equatable, Sendable {
    var membrane: Double
    var membranePlusBendingStart: Double
    var membranePlusBendingEnd: Double
    var peak: Double
}

enum FEMStressPath {
    /// Samples along straight pieces between the points [mm].
    static func samples(_ results: FEMNodalResults, points: [SIMD3<Double>], count: Int = 200) -> [FEMPathSample] {
        let lengths = zip(points, points.dropFirst()).map { simd_distance($0, $1) }
        let total = lengths.reduce(0, +)
        guard total > 0, count > 1 else { return [] }
        let locator = Locator(results, path: points)
        var out: [FEMPathSample] = []
        for i in 0..<count {
            let s = total * Double(i) / Double(count - 1)
            var piece = 0, start = 0.0
            while piece < lengths.count - 1, s > start + lengths[piece] || lengths[piece] == 0 { start += lengths[piece]; piece += 1 }
            let direction = (points[piece + 1] - points[piece]) / max(lengths[piece], 1e-300)
            let p = points[piece] + direction * min(s - start, lengths[piece])
            var sample = FEMPathSample(id: i, distance: s, position: p, direction: direction)
            // Picked ends lie on the STL facets, slightly off the curved mesh.
            if let hit = locator.locate(p / 1000, tolerance: i == 0 || i == count - 1 ? 0.3 : 0.03) {
                var stress = FEMStress(), displacement = SIMD3<Double>.zero, hasStress = true
                for (node, weight) in hit {
                    let n = results.nodes[node]
                    displacement += n.displacement * weight
                    if let value = n.stress { stress = stress + value * weight } else { hasStress = false }
                }
                sample.displacement = displacement
                sample.stress = hasStress ? stress : nil
            }
            out.append(sample)
        }
        return out
    }

    /// Stress at one point [mm]; nil outside the material.
    static func value(_ results: FEMNodalResults, at point: SIMD3<Double>) -> FEMStress? {
        guard let hit = Locator(results, path: [point]).locate(point / 1000, tolerance: 0.3) else { return nil }
        var sum = FEMStress()
        for (node, weight) in hit {
            guard let stress = results.nodes[node].stress else { return nil }
            sum = sum + stress * weight
        }
        return sum
    }

    /// Only for a straight path that stays inside the material.
    static func linearised(_ samples: [FEMPathSample]) -> FEMLinearisedStress? {
        guard samples.count > 2, let first = samples.first, let last = samples.last,
              samples.allSatisfy({ $0.stress != nil && simd_dot($0.direction, first.direction) > 0.999_999 }) else { return nil }
        let t = last.distance - first.distance
        guard t > 0 else { return nil }
        var membrane = FEMStress(), bending = FEMStress()
        for (a, b) in zip(samples, samples.dropFirst()) {
            let dx = b.distance - a.distance
            let xa: Double = t / 2 - (a.distance - first.distance), xb: Double = t / 2 - (b.distance - first.distance)
            membrane = membrane + (a.stress! + b.stress!) * (dx / 2 / t)
            // Exact integral of two linear functions over the piece.
            let f: Double = dx / 6 * 6 / (t * t)
            bending = bending + a.stress! * (f * (2 * xa + xb)) + b.stress! * (f * (xa + 2 * xb))
        }
        return FEMLinearisedStress(membrane: membrane.vonMises, membranePlusBendingStart: (membrane + bending).vonMises,
                                   membranePlusBendingEnd: (membrane - bending).vonMises, peak: samples.map { $0.stress!.vonMises }.max()!)
    }

    static func csv(_ samples: [FEMPathSample]) -> String {
        let quantities = FEMPathQuantity.allCases
        var lines = ["s_mm,x_mm,y_mm,z_mm," + quantities.map { "\($0.rawValue)_\($0.unit)" }.joined(separator: ",")]
        for s in samples {
            let place = [s.distance, s.position.x, s.position.y, s.position.z].map { String(format: "%.6g", $0) }
            lines.append((place + quantities.map { q in s.value(q).map { String(format: "%.6g", $0) } ?? "" }).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Finds the element around a point and the shape functions there.
    struct Locator {
        private let results: FEMNodalResults
        private var grid = FEMSpatialGrid(low: .zero, high: .zero, cell: 1)
        private var buckets: [SIMD3<Int32>: [Int]] = [:]

        /// Elements near the path only [points in mm].
        init(_ results: FEMNodalResults, path: [SIMD3<Double>]) {
            self.results = results
            guard let start = path.first else { return }
            var low = start / 1000, high = low
            for p in path { low = simd_min(low, p / 1000); high = simd_max(high, p / 1000) }
            var candidates: [(Int, SIMD3<Double>, SIMD3<Double>)] = []
            var size = 0.0
            for (index, element) in results.elements.enumerated() {
                var lo = SIMD3<Double>(repeating: .infinity), hi = -lo
                for n in element { lo = simd_min(lo, results.nodes[Int(n)].position); hi = simd_max(hi, results.nodes[Int(n)].position) }
                let margin = SIMD3(repeating: simd_reduce_max(hi - lo) * 0.05)
                lo -= margin; hi += margin
                guard all(hi .>= low), all(lo .<= high) else { continue }
                candidates.append((index, lo, hi))
                size = max(size, simd_reduce_max(hi - lo))
            }
            guard size > 0 else { return }
            grid = FEMSpatialGrid(low: low, high: high, cell: max(size, simd_reduce_max(high - low) / 100))
            for (index, lo, hi) in candidates { grid.forEachCell(lo, hi) { buckets[$0, default: []].append(index) } }
        }

        /// Node indices and weights; nil outside the material.
        func locate(_ p: SIMD3<Double>, tolerance: Double = 0.03) -> [(Int, Double)]? {
            var best: (outside: Double, weights: [(Int, Double)])?
            for index in buckets[grid.cell(of: p)] ?? [] {
                let element = results.elements[index]
                guard let hit = Self.coordinates(p, element.map { results.nodes[Int($0)].position }) else { continue }
                if hit.outside < (best?.outside ?? tolerance) {
                    best = (hit.outside, zip(element, hit.shape).map { (Int($0), $1) })
                    if hit.outside <= 1e-9 { break }
                }
            }
            return best?.weights
        }

        /// Shape functions at the point and how far it lies outside (natural coordinates).
        private static func coordinates(_ p: SIMD3<Double>, _ x: [SIMD3<Double>]) -> (outside: Double, shape: [Double])? {
            if x.count == 4 || x.count == 10 {
                let j = simd_double3x3(columns: (x[1] - x[0], x[2] - x[0], x[3] - x[0]))
                guard abs(j.determinant) > 0 else { return nil }
                var r = j.inverse * (p - x[0])
                if x.count == 10 {
                    guard simd_length(r) < 3 else { return nil }
                    for _ in 0..<6 {
                        var residual = p
                        for (n, point) in zip(FEMTet10.shape(r), x) { residual -= n * point }
                        let step = FEMTet10.jacobian(x, FEMTet10.derivatives(r))
                        guard abs(step.determinant) > 0 else { return nil }
                        r += step.inverse * residual
                    }
                }
                let last: Double = 1 - r.x - r.y - r.z
                let outside = max(0, -r.x, -r.y, -r.z, -last)
                guard outside.isFinite else { return nil }
                return (outside, x.count == 10 ? FEMTet10.shape(r) : [last, r.x, r.y, r.z])
            }
            guard x.count == 8 else { return nil }
            let signs: [SIMD3<Double>] = [SIMD3(-1, -1, -1), SIMD3(1, -1, -1), SIMD3(1, 1, -1), SIMD3(-1, 1, -1),
                                          SIMD3(-1, -1, 1), SIMD3(1, -1, 1), SIMD3(1, 1, 1), SIMD3(-1, 1, 1)]
            var r = SIMD3<Double>.zero
            func shape(_ r: SIMD3<Double>) -> [Double] { signs.map { (1 + $0.x * r.x) * (1 + $0.y * r.y) * (1 + $0.z * r.z) / 8 } }
            for _ in 0..<8 {
                var residual = p
                for (n, point) in zip(shape(r), x) { residual -= n * point }
                let d = signs.map { s -> SIMD3<Double> in
                    let a: Double = 1 + s.x * r.x, b: Double = 1 + s.y * r.y, c: Double = 1 + s.z * r.z
                    return SIMD3(s.x * b * c, s.y * a * c, s.z * a * b) / 8
                }
                let j = FEMTet10.jacobian(x, d)
                guard abs(j.determinant) > 0 else { return nil }
                r += j.inverse * residual
                guard simd_length(r) < 50 else { return nil }
            }
            let outside = max(0, simd_reduce_max(abs(r)) - 1)
            return outside.isFinite ? (outside, shape(r)) : nil
        }
    }
}
