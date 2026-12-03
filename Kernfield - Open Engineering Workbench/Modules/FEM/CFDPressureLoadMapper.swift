import Foundation
import simd

/// Wall pressure of a finished CFD case as an FEM load (one-way FSI).
struct FEMCFDPressureLoad: Codable, Equatable, Sendable {
    /// OpenFOAM case folder whose VTK surface export holds the wall pressure.
    var casePath: String
    /// Incompressible solvers store kinematic pressure p/ρ; it is multiplied by this density.
    var density: Double = 1.225
    var pressureIsKinematic = true
    /// Factor on the mapped pressure (load factor, sign check).
    var scale: Double = 1
    /// Faces farther than this from the CFD wall receive no pressure.
    var maxDistanceMillimetres: Double = 5
}

/// Wall pressure samples in SI units (metres, pascal).
struct CFDWallPressureField: Equatable, Sendable {
    var points: [SIMD3<Double>]
    var pressure: [Double]

    var range: ClosedRange<Double>? {
        guard let low = pressure.min(), let high = pressure.max() else { return nil }
        return low...high
    }
}

/// Maps CFD wall pressure onto the exterior faces of a CalculiX mesh: every
/// exterior face takes the pressure of the nearest CFD wall sample and pushes
/// on the body with p · A along the inward normal, shared equally by its nodes.
enum CFDPressureLoadMapper {
    enum Failure: LocalizedError {
        case noSurface(String)
        case noPressure
        var errorDescription: String? {
            switch self {
            case .noSurface(let path): return L("No wall surface VTK in \(path). Prepare the surface view of the CFD case first (Results → Surface).")
            case .noPressure: return L("The CFD wall surface has no pressure field p.")
            }
        }
    }

    struct Result: Equatable, Sendable {
        var nodalForces: [Int: SIMD3<Double>]
        var mappedFaces: Int
        var skippedFaces: Int
        var totalForce: SIMD3<Double>
        var pressureRange: ClosedRange<Double>?
    }

    static func readField(_ load: FEMCFDPressureLoad) throws -> CFDWallPressureField {
        guard let url = OpenFOAMSurfacePreviewPipeline.findPreferredSurfaceVTK(in: load.casePath) else { throw Failure.noSurface(load.casePath) }
        return try field(from: try VTKLegacyPolyDataReader().read(from: url), load: load)
    }

    /// Point pressure when present, otherwise cell pressure at triangle centroids.
    static func field(from poly: VTKPolyData, load: FEMCFDPressureLoad) throws -> CFDWallPressureField {
        let factor = (load.pressureIsKinematic ? load.density : 1) * load.scale
        let points = poly.points.map { SIMD3<Double>($0) }
        if let values = poly.pointScalars["p"], values.count == points.count {
            return CFDWallPressureField(points: points, pressure: values.map { Double($0) * factor })
        }
        if let values = poly.cellScalars["p"], !values.isEmpty {
            var centroids: [SIMD3<Double>] = []
            var pressure: [Double] = []
            for t in 0..<min(values.count, poly.indices.count / 3) {
                let ids = (0..<3).map { Int(poly.indices[t * 3 + $0]) }
                guard ids.allSatisfy({ $0 < points.count }) else { continue }
                centroids.append((points[ids[0]] + points[ids[1]] + points[ids[2]]) / 3)
                pressure.append(Double(values[t]) * factor)
            }
            return CFDWallPressureField(points: centroids, pressure: pressure)
        }
        throw Failure.noPressure
    }

    static func map(_ field: CFDWallPressureField, onto mesh: CalculiXMeshData, maxDistanceMetres: Double) -> Result {
        let positions = Dictionary(uniqueKeysWithValues: mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
        let grid = PointGrid(points: field.points, cell: max(maxDistanceMetres, 1e-9))
        var forces: [Int: SIMD3<Double>] = [:]
        var mapped = 0, skipped = 0
        for face in exteriorFaces(of: mesh) {
            let corners = face.nodes.compactMap { positions[$0] }
            guard corners.count == face.nodes.count, corners.count >= 3 else { continue }
            let centroid = corners.reduce(.zero, +) / Double(corners.count)
            // Area vector of the (planar or slightly warped) polygon.
            var areaVector = SIMD3<Double>.zero
            for k in 1..<(corners.count - 1) { areaVector += simd_cross(corners[k] - corners[0], corners[k + 1] - corners[0]) / 2 }
            // Outward: away from the element centre.
            if simd_dot(areaVector, centroid - face.elementCentre) < 0 { areaVector = -areaVector }
            guard let nearest = grid.nearest(to: centroid, within: maxDistanceMetres) else { skipped += 1; continue }
            let force = -field.pressure[nearest] * areaVector
            for node in face.nodes { forces[node, default: .zero] += force / Double(face.nodes.count) }
            mapped += 1
        }
        let total = forces.values.reduce(SIMD3<Double>.zero, +)
        return Result(nodalForces: forces, mappedFaces: mapped, skippedFaces: skipped, totalForce: total, pressureRange: field.range)
    }

    struct ExteriorFace {
        var nodes: [Int]
        var elementCentre: SIMD3<Double>
    }

    /// Element faces used by exactly one element (linear hexahedra and tetrahedra).
    static func exteriorFaces(of mesh: CalculiXMeshData) -> [ExteriorFace] {
        let positions = Dictionary(uniqueKeysWithValues: mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
        var faces: [[Int]: (count: Int, face: ExteriorFace)] = [:]
        for element in mesh.elements {
            let n = element.nodeIDs
            let local: [[Int]]
            if n.count >= 20 || n.count == 8 {
                local = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [1, 2, 6, 5], [2, 3, 7, 6], [3, 0, 4, 7]]
            } else if n.count >= 4 {
                local = [[0, 2, 1], [0, 1, 3], [1, 2, 3], [0, 3, 2]]
            } else { continue }
            let corners = (n.count >= 20 || n.count == 8) ? Array(n.prefix(8)) : Array(n.prefix(4))
            let centre = corners.compactMap { positions[$0] }.reduce(.zero, +) / Double(max(1, corners.count))
            for indices in local {
                let nodes = indices.map { corners[$0] }
                let key = nodes.sorted()
                if let existing = faces[key] { faces[key] = (existing.count + 1, existing.face) }
                else { faces[key] = (1, ExteriorFace(nodes: nodes, elementCentre: centre)) }
            }
        }
        return faces.values.filter { $0.count == 1 }.map(\.face)
    }

    /// Uniform hash grid for nearest-neighbour queries.
    struct PointGrid {
        let points: [SIMD3<Double>]
        let cell: Double
        var buckets: [SIMD3<Int>: [Int]] = [:]

        init(points: [SIMD3<Double>], cell: Double) {
            self.points = points
            self.cell = cell
            for (index, p) in points.enumerated() { buckets[key(p), default: []].append(index) }
        }

        func key(_ p: SIMD3<Double>) -> SIMD3<Int> {
            SIMD3(Int((p.x / cell).rounded(.down)), Int((p.y / cell).rounded(.down)), Int((p.z / cell).rounded(.down)))
        }

        func nearest(to p: SIMD3<Double>, within radius: Double) -> Int? {
            let k = key(p)
            var best: (Int, Double)?
            for dz in -1...1 { for dy in -1...1 { for dx in -1...1 {
                for index in buckets[k &+ SIMD3(dx, dy, dz)] ?? [] {
                    let d = simd_distance(points[index], p)
                    if d <= radius && d < (best?.1 ?? .infinity) { best = (index, d) }
                }
            } } }
            return best?.0
        }
    }
}
