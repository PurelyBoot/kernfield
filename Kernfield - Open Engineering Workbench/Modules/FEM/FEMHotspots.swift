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
    static func top(_ results: FEMNodalResults, quantity: FEMHotspot.Quantity, count: Int = 5) -> [FEMHotspot] {
        let values: [(FEMNodalResults.Node, Double)] = results.nodes.compactMap { node in
            let value: Double?
            switch quantity {
            case .vonMises: value = node.vonMises
            case .displacement: value = simd_length(node.displacement)
            }
            guard let value, value.isFinite else { return nil }
            return (node, value)
        }
        return values.sorted { $0.1 > $1.1 }.prefix(max(1, count)).map {
            FEMHotspot(nodeID: $0.0.id, quantity: quantity, value: $0.1, positionMetres: $0.0.position)
        }
    }
}
