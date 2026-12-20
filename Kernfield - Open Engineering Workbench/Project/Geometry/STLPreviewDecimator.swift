//
//  STLPreviewDecimator.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Display-only simplification of very large meshes (vertex clustering).
/// Vertices are snapped to a uniform grid and merged; triangles that collapse
/// are dropped. Picks and solvers keep using the full mesh.
enum STLPreviewDecimator {
    /// Returns `mesh` unchanged when it already fits the budget.
    static func decimate(_ mesh: STLMesh, maximumTriangles: Int) -> STLMesh {
        guard maximumTriangles > 0, mesh.triangleCount > maximumTriangles else { return mesh }
        // A surface on an n³ grid keeps roughly n² cells; start there and adapt.
        var cells = max(8, Int(Double(maximumTriangles / 2).squareRoot()))
        var best = mesh
        for _ in 0..<8 {
            let candidate = cluster(mesh, cellsAlongLongestAxis: cells)
            if candidate.triangleCount <= maximumTriangles { return candidate }
            best = candidate
            let ratio = (Double(maximumTriangles) / Double(max(candidate.triangleCount, 1))).squareRoot()
            cells = max(4, min(cells - 1, Int(Double(cells) * ratio * 0.95)))
        }
        return best
    }

    static func cluster(_ mesh: STLMesh, cellsAlongLongestAxis: Int) -> STLMesh {
        let box = mesh.boundingBox
        let span = max(box.length, box.width, box.height, 1e-12)
        let cellSize = span / Double(max(cellsAlongLongestAxis, 1))
        let limit = Double((1 << 21) - 1)
        func coordinate(_ value: Double, from origin: Double) -> UInt64 {
            UInt64(min(max(((value - origin) / cellSize).rounded(.down), 0), limit))
        }

        var cellIndex: [UInt64: UInt32] = [:]
        cellIndex.reserveCapacity(min(mesh.vertices.count / 3, 4_000_000))
        var sums: [Double] = []
        var counts: [UInt32] = []
        var remap = [UInt32](repeating: 0, count: mesh.vertices.count / 3)
        for vertex in 0..<(mesh.vertices.count / 3) {
            let x = Double(mesh.vertices[vertex * 3])
            let y = Double(mesh.vertices[vertex * 3 + 1])
            let z = Double(mesh.vertices[vertex * 3 + 2])
            let key = coordinate(x, from: box.minX) << 42 | coordinate(y, from: box.minY) << 21 | coordinate(z, from: box.minZ)
            if let existing = cellIndex[key] {
                remap[vertex] = existing
                let base = Int(existing) * 3
                sums[base] += x; sums[base + 1] += y; sums[base + 2] += z
                counts[Int(existing)] += 1
            } else {
                let new = UInt32(counts.count)
                cellIndex[key] = new
                remap[vertex] = new
                sums.append(contentsOf: [x, y, z])
                counts.append(1)
            }
        }

        var vertices = [Float](repeating: 0, count: counts.count * 3)
        for (index, count) in counts.enumerated() {
            let n = Double(count)
            vertices[index * 3] = Float(sums[index * 3] / n)
            vertices[index * 3 + 1] = Float(sums[index * 3 + 1] / n)
            vertices[index * 3 + 2] = Float(sums[index * 3 + 2] / n)
        }
        var indices: [UInt32] = []
        indices.reserveCapacity(mesh.indices.count / 2)
        for triangle in 0..<mesh.triangleCount {
            let a = remap[Int(mesh.indices[triangle * 3])]
            let b = remap[Int(mesh.indices[triangle * 3 + 1])]
            let c = remap[Int(mesh.indices[triangle * 3 + 2])]
            guard a != b, b != c, a != c else { continue }
            indices.append(contentsOf: [a, b, c])
        }
        return STLMesh(boundingBox: box, vertices: vertices, indices: indices)
    }
}
