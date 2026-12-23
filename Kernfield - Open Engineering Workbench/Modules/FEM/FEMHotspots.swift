import Foundation
import simd

struct FEMHotspot: Identifiable, Equatable, Sendable {
    enum Quantity: String, Sendable { case vonMises, displacement }
    var id: Int { nodeID }
    var nodeID: Int
    var quantity: Quantity
    var value: Double
    var positionMetres: SIMD3<Double>
}

enum FEMHotspotFinder {
    /// One pass over the nodes: a mesh can have more than a million of them.
    static func top(_ results: FEMNodalResults, quantity: FEMHotspot.Quantity, count: Int = 5) -> [FEMHotspot] {
        let limit = max(1, count)
        var best: [(index: Int, value: Double)] = []
        for index in results.nodes.indices {
            let candidate: Double?
            switch quantity {
            case .vonMises: candidate = results.nodes[index].vonMises
            case .displacement: candidate = simd_length(results.nodes[index].displacement)
            }
            guard let value = candidate, value.isFinite else { continue }
            if best.count == limit, value <= best[limit - 1].value { continue }
            best.insert((index, value), at: best.firstIndex { $0.value < value } ?? best.count)
            if best.count > limit { best.removeLast() }
        }
        return best.map {
            let node = results.nodes[$0.index]
            return FEMHotspot(nodeID: node.id, quantity: quantity, value: $0.value, positionMetres: node.position)
        }
    }
}

/// Evaluations of the shown FEM result, kept until another result is loaded.
final class FEMResultCache {
    private var hotspots: [FEMHotspot.Quantity: [FEMHotspot]] = [:]
    private var parts: [Int: (peak: Double, typical: Double)]?

    func reset() {
        hotspots = [:]
        parts = nil
    }

    func hotspots(_ results: FEMNodalResults, quantity: FEMHotspot.Quantity) -> [FEMHotspot] {
        if let known = hotspots[quantity] { return known }
        let found = FEMHotspotFinder.top(results, quantity: quantity)
        hotspots[quantity] = found
        return found
    }

    /// Peak and 95th percentile of the von Mises stress of every part.
    func partStresses(_ results: FEMNodalResults) -> [Int: (peak: Double, typical: Double)] {
        if let parts { return parts }
        var stresses: [Int: [Double]] = [:]
        for (index, node) in results.nodes.enumerated() where index < results.nodeBodies.count {
            if let stress = node.vonMises { stresses[Int(results.nodeBodies[index]), default: []].append(stress) }
        }
        let found = stresses.mapValues { (peak: $0.max() ?? 0, typical: FEMNodalResults.percentile($0, 0.95)) }
        parts = found
        return found
    }
}
