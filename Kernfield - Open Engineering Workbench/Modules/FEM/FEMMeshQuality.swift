import Foundation

struct FEMMeshQualityReport: Equatable, Sendable {
    enum Level: String, Sendable { case pass, warning, critical }

    var level: Level
    var nodeCount: Int
    var elementCount: Int
    var minimumEdgeMetres: Double
    var maximumEdgeMetres: Double
    var maximumEdgeRatio: Double
    var degenerateElementCount: Int

    var summary: String {
        let minMM = minimumEdgeMetres * 1_000
        let maxMM = maximumEdgeMetres * 1_000
        let core = String(format: L("%d elements · edges %.3g–%.3g mm · max ratio %.2f"), elementCount, minMM, maxMM, maximumEdgeRatio)
        switch level {
        case .pass: return L("Mesh check passed · \(core)")
        case .warning: return L("Mesh check warning · \(core). Refine distorted regions before trusting peak stress.")
        case .critical: return L("Mesh check failed · \(degenerateElementCount) degenerate elements. Recreate the mesh before solving.")
        }
    }
}

enum FEMMeshQuality {
    static func inspect(_ mesh: CalculiXMeshData) -> FEMMeshQualityReport {
        let positions = Dictionary(uniqueKeysWithValues: mesh.nodes.map { ($0.id, ($0.x, $0.y, $0.z)) })
        var minEdge = Double.greatestFiniteMagnitude
        var maxEdge = 0.0
        var maxRatio = 1.0
        var degenerate = 0

        for element in mesh.elements {
            // Corner nodes only: a mid-side node halves an edge, not the quality.
            let cornerIDs = element.nodeIDs.count == 10 ? Array(element.nodeIDs.prefix(4)) : element.nodeIDs
            let points = cornerIDs.compactMap { positions[$0] }
            guard points.count == cornerIDs.count else { degenerate += 1; continue }
            var elementMin = Double.greatestFiniteMagnitude
            var elementMax = 0.0
            for i in points.indices {
                for j in points.indices where j > i {
                    let dx = points[i].0 - points[j].0
                    let dy = points[i].1 - points[j].1
                    let dz = points[i].2 - points[j].2
                    let length = sqrt(dx * dx + dy * dy + dz * dz)
                    elementMin = min(elementMin, length)
                    elementMax = max(elementMax, length)
                }
            }
            guard elementMin.isFinite, elementMin > 1e-12, elementMax.isFinite else {
                degenerate += 1
                continue
            }
            minEdge = min(minEdge, elementMin)
            maxEdge = max(maxEdge, elementMax)
            maxRatio = max(maxRatio, elementMax / elementMin)
        }

        if mesh.elements.isEmpty || !minEdge.isFinite { degenerate = max(1, degenerate) }
        let level: FEMMeshQualityReport.Level
        if degenerate > 0 { level = .critical }
        else if maxRatio > 12 { level = .warning }
        else { level = .pass }
        return FEMMeshQualityReport(
            level: level, nodeCount: mesh.nodes.count, elementCount: mesh.elements.count,
            minimumEdgeMetres: minEdge.isFinite ? minEdge : 0,
            maximumEdgeMetres: maxEdge, maximumEdgeRatio: maxRatio,
            degenerateElementCount: degenerate
        )
    }

    static func inspectMSH2(at url: URL) throws -> FEMMeshQualityReport {
        inspect(try CalculiXInpWriter.parseMSH2(at: url))
    }
}
