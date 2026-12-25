//
//  FEMLoadCaseResults.swift
//  Kernfield - Open Engineering Workbench
//
//  Results of a run with several load cases: one field per case and the worst
//  value of all cases at every node.
//

import Foundation
import simd

struct FEMLoadCaseResult: Identifiable, Sendable {
    var id: UUID
    var name: String
    var results: FEMNodalResults
}

/// Names of the cases in the deck, in step order. Written next to job.inp, so a
/// result always says what it contains, whatever the settings are by then.
struct FEMSolvedCases: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Sendable {
        var id: UUID
        var name: String
    }

    static let fileName = "kernfield-loadcases.json"
    var cases: [Entry]

    static func write(_ cases: [FEMLoadCase], casePath: String) throws {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(fileName)
        guard cases.count > 1 else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try JSONEncoder().encode(FEMSolvedCases(cases: cases.map { .init(id: $0.id, name: $0.name) })).write(to: url, options: .atomic)
    }

    static func read(casePath: String) -> [Entry] {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode(FEMSolvedCases.self, from: data))?.cases ?? []
    }
}

extension FEMNodalResults {
    /// The result that moves most; its shape stands for all cases.
    static func mostDeformed(_ results: [FEMNodalResults]) -> Int? {
        results.indices.max { results[$0].maxDisplacementMagnitude < results[$1].maxDisplacementMagnitude }
    }

    /// Per node the largest von Mises stress with its stress state, and the largest
    /// displacement. All results must come from the same mesh.
    static func envelope(_ results: [FEMNodalResults]) -> FEMNodalResults {
        guard var worst = results.first else {
            return FEMNodalResults(nodes: [], surfaceTriangles: [], maxDisplacementMagnitude: 0, displayDisplacementMagnitude: 0)
        }
        guard results.count > 1 else { return worst }
        for other in results.dropFirst() where other.nodes.count == worst.nodes.count {
            for index in worst.nodes.indices {
                let candidate = other.nodes[index]
                if simd_length_squared(candidate.displacement) > simd_length_squared(worst.nodes[index].displacement) {
                    worst.nodes[index].displacement = candidate.displacement
                }
                if let stress = candidate.vonMises, stress > worst.nodes[index].vonMises ?? -1 {
                    worst.nodes[index].vonMises = stress
                    worst.nodes[index].stress = candidate.stress
                }
            }
            func larger(_ a: SIMD3<Double>?, _ b: SIMD3<Double>?) -> SIMD3<Double>? {
                guard let a, let b else { return a ?? b }
                return simd_max(a, b)
            }
            worst.tensileStress = larger(worst.tensileStress, other.tensileStress)
            worst.compressiveStress = larger(worst.compressiveStress, other.compressiveStress)
            worst.isDisplacementPathological = worst.isDisplacementPathological || other.isDisplacementPathological
        }
        worst.maxDisplacementMagnitude = results.map(\.maxDisplacementMagnitude).max() ?? 0
        worst.maxVonMises = results.compactMap(\.maxVonMises).max()
        worst.displayDisplacementMagnitude = max(percentile(worst.nodes.map { simd_length($0.displacement) }, 0.95), 1e-15)
        let stresses = worst.nodes.compactMap(\.vonMises)
        worst.displayVonMises = stresses.isEmpty ? nil : max(percentile(stresses, 0.95), 1e-15)
        worst.isEnvelope = true
        if let moving = mostDeformed(results), results[moving].nodes.count == worst.nodes.count {
            worst.envelopeShape = results[moving].nodes.map(\.displacement)
        }
        return worst
    }
}
