//
//  FEMNodalLoadDistribution.swift
//  Kernfield - Open Engineering Workbench
//
//  Turns face loads given in a local coordinate system, and moments, into
//  nodal forces of the volume mesh (metres, newtons).
//

import Foundation
import simd

enum FEMNodalLoadDistribution {
    /// Consistent nodal share of the exterior element faces of a picked node
    /// set [m²]: a face counts when all its corner nodes are in the set.
    /// Linear triangles give A/3 per corner, quadratic triangles A/3 per
    /// mid-side node and nothing to the corners (exact for uniform traction),
    /// quads A/4 per corner.
    static func tributaryAreas(mesh: CalculiXMeshData, nodeIDs: [Int]) -> [Int: Double] {
        let selected = Set(nodeIDs)
        guard !selected.isEmpty else { return [:] }
        let positions = Dictionary(uniqueKeysWithValues: mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
        struct Key: Hashable {
            var nodes: [Int]
            init(_ corners: [Int]) { nodes = corners.sorted() }
        }
        var faces: [Key: (corners: [Int], mids: [Int], count: Int)] = [:]
        for element in mesh.elements {
            let n = element.nodeIDs
            guard n.contains(where: selected.contains) else { continue }
            for face in elementFaces(n) where face.corners.allSatisfy(selected.contains) {
                let key = Key(face.corners)
                if let existing = faces[key] {
                    faces[key] = (existing.corners, existing.mids, existing.count + 1)
                } else {
                    faces[key] = (face.corners, face.mids, 1)
                }
            }
        }
        var areas: [Int: Double] = [:]
        for face in faces.values where face.count == 1 {
            let p = face.corners.compactMap { positions[$0] }
            guard p.count == face.corners.count else { continue }
            if p.count == 3 {
                let area = simd_length(simd_cross(p[1] - p[0], p[2] - p[0])) / 2
                if face.mids.count == 3 {
                    for id in face.mids { areas[id, default: 0] += area / 3 }
                } else {
                    for id in face.corners { areas[id, default: 0] += area / 3 }
                }
            } else if p.count == 4 {
                let area = simd_length(simd_cross(p[1] - p[0], p[2] - p[0])) / 2
                    + simd_length(simd_cross(p[2] - p[0], p[3] - p[0])) / 2
                for id in face.corners { areas[id, default: 0] += area / 4 }
            }
        }
        return areas
    }

    /// Outward area vectors of the picked node set [m²]: Σ A·n̂ of the exterior
    /// element faces it covers, shared like `tributaryAreas`. n̂ points away
    /// from the element that owns the face, so it follows a curved surface.
    static func areaVectors(mesh: CalculiXMeshData, nodeIDs: [Int]) -> [Int: SIMD3<Double>] {
        let selected = Set(nodeIDs)
        guard !selected.isEmpty else { return [:] }
        let positions = Dictionary(uniqueKeysWithValues: mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
        struct Key: Hashable {
            var nodes: [Int]
            init(_ corners: [Int]) { nodes = corners.sorted() }
        }
        var faces: [Key: (corners: [Int], mids: [Int], owner: SIMD3<Double>, count: Int)] = [:]
        for element in mesh.elements {
            let n = element.nodeIDs
            guard n.contains(where: selected.contains) else { continue }
            let cornerCount = n.count == 10 ? 4 : n.count
            let owner = centroid(of: Array(n.prefix(cornerCount)), positions: positions)
            for face in elementFaces(n) where face.corners.allSatisfy(selected.contains) {
                let key = Key(face.corners)
                if let existing = faces[key] {
                    faces[key] = (existing.corners, existing.mids, existing.owner, existing.count + 1)
                } else {
                    faces[key] = (face.corners, face.mids, owner, 1)
                }
            }
        }
        var vectors: [Int: SIMD3<Double>] = [:]
        for face in faces.values where face.count == 1 {
            let p = face.corners.compactMap { positions[$0] }
            guard p.count == face.corners.count, p.count >= 3 else { continue }
            var areaVector = simd_cross(p[1] - p[0], p[2] - p[0]) / 2
            if p.count == 4 { areaVector += simd_cross(p[2] - p[0], p[3] - p[0]) / 2 }
            let faceCentre = p.reduce(.zero, +) / Double(p.count)
            if simd_dot(areaVector, faceCentre - face.owner) < 0 { areaVector = -areaVector }
            let receivers = p.count == 3 && face.mids.count == 3 ? face.mids : face.corners
            for id in receivers { vectors[id, default: .zero] += areaVector / Double(receivers.count) }
        }
        return vectors
    }

    /// Normal load on a curved or multi-face selection: each node pushes along
    /// its own surface normal. Pressure gives F_i = ∓p·a_i (exact resultant for
    /// any shape); a total force F is split by |a_i| so Σ|F_i| = F, as on a
    /// flat face. Nil when the nodes cover no exterior element face.
    static func normalForces(load: FEMSurfaceLoad, mesh: CalculiXMeshData, nodeIDs: [Int]) -> [Int: SIMD3<Double>]? {
        guard load.direction == .normalInward || load.direction == .normalOutward else { return nil }
        let vectors = areaVectors(mesh: mesh, nodeIDs: nodeIDs)
        let totalArea = vectors.values.reduce(0) { $0 + simd_length($1) }
        guard totalArea > 0 else { return nil }
        let sign: Double = load.direction == .normalOutward ? 1 : -1
        let scale: Double
        switch load.magnitudeKind {
        case .pressurePascals:
            scale = load.applicationRadiusMillimetres == nil
                ? load.magnitude
                : load.totalForceNewtons / totalArea
        case .forceNewtons:
            scale = load.magnitude / totalArea
        }
        return vectors.mapValues { $0 * (sign * scale) }
    }

    /// Faces of C3D4, C3D10 (CalculiX node order) and C3D8 elements.
    static func elementFaces(_ n: [Int]) -> [(corners: [Int], mids: [Int])] {
        switch n.count {
        case 4:
            return [([n[0], n[1], n[2]], []), ([n[0], n[1], n[3]], []), ([n[1], n[2], n[3]], []), ([n[0], n[2], n[3]], [])]
        case 10:
            // Mid-side nodes: 4 (1-2), 5 (2-3), 6 (3-1), 7 (1-4), 8 (2-4), 9 (3-4), 1-based corners.
            return [([n[0], n[1], n[2]], [n[4], n[5], n[6]]),
                    ([n[0], n[1], n[3]], [n[4], n[8], n[7]]),
                    ([n[1], n[2], n[3]], [n[5], n[9], n[8]]),
                    ([n[0], n[2], n[3]], [n[6], n[9], n[7]])]
        case 8:
            return [([n[0], n[1], n[2], n[3]], []), ([n[4], n[5], n[6], n[7]], []),
                    ([n[0], n[1], n[5], n[4]], []), ([n[1], n[2], n[6], n[5]], []),
                    ([n[2], n[3], n[7], n[6]], []), ([n[3], n[0], n[4], n[7]], [])]
        default:
            return []
        }
    }

    /// Weights summing to 1: tributary areas, or equal shares when the set
    /// covers no complete exterior face (very coarse or voxel picks).
    static func weights(mesh: CalculiXMeshData, nodeIDs: [Int]) -> (weights: [Int: Double], areaSquareMetres: Double?) {
        let areas = tributaryAreas(mesh: mesh, nodeIDs: nodeIDs)
        let total = areas.values.reduce(0, +)
        if total > 0 {
            return (areas.mapValues { $0 / total }, total)
        }
        let share = 1 / Double(max(nodeIDs.count, 1))
        return (Dictionary(uniqueKeysWithValues: nodeIDs.map { ($0, share) }), nil)
    }

    /// A surface load whose direction is given in a local system. Cylindrical
    /// components are evaluated at each node, so (0, 1, 0) is tangential.
    static func localSystemForces(
        load: FEMSurfaceLoad,
        system: FEMCoordinateSystem,
        mesh: CalculiXMeshData,
        nodeIDs: [Int]
    ) -> [Int: SIMD3<Double>] {
        let (weights, meshArea) = weights(mesh: mesh, nodeIDs: nodeIDs)
        var total = load.totalForceNewtons
        if load.magnitudeKind == .pressurePascals, load.applicationRadiusMillimetres == nil, let meshArea {
            total = load.magnitude * meshArea
        }
        let positions = Dictionary(uniqueKeysWithValues: mesh.nodes.map { ($0.id, $0) })
        let toModel = 1 / FEMRegionNodeMapper.stlToMetres
        var forces: [Int: SIMD3<Double>] = [:]
        for (id, weight) in weights {
            guard let node = positions[id] else { continue }
            let point = SIMD3(node.x, node.y, node.z) * toModel
            forces[id] = system.globalVector(load.localDirection, at: point) * (total * weight)
        }
        return forces
    }

    /// Statically equivalent forces of a moment M about the axis line
    /// (origin, â): F_i = M · w_i (â × ρ_i) / Σ w_j |ρ_j|², with ρ_i the radial
    /// vector r_i ⊥ â minus its area-weighted mean r̄.
    ///
    /// On a full revolution (a whole shaft seat) r̄ ≈ 0: the forces are
    /// tangential and the traction grows with the radius, the exact shear
    /// distribution of a circular section in elastic torsion. On part of a
    /// revolution — STEP splits a cylinder into two half shells — purely
    /// tangential forces about the axis would also add a net force of about
    /// (2/π)·M/r and bend the part; subtracting r̄ removes it, so the face
    /// carries a pure couple whose axial moment is still exactly M.
    static func distributedMomentForces(
        mesh: CalculiXMeshData,
        nodeIDs: [Int],
        axis: SIMD3<Double>,
        originMetres: SIMD3<Double>?,
        magnitudeNewtonMetres: Double
    ) -> [Int: SIMD3<Double>] {
        let a = simd_normalize(axis)
        let (weights, _) = weights(mesh: mesh, nodeIDs: nodeIDs)
        let positions = Dictionary(uniqueKeysWithValues: mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
        let origin = originMetres ?? centroid(of: Array(weights.keys), positions: positions)
        var radial: [(Int, Double, SIMD3<Double>)] = []
        var weightSum = 0.0
        var meanRadial = SIMD3<Double>.zero
        for (id, weight) in weights {
            guard let p = positions[id] else { continue }
            var r = p - origin
            r -= simd_dot(r, a) * a
            radial.append((id, weight, r))
            weightSum += weight
            meanRadial += weight * r
        }
        guard weightSum > 0 else { return [:] }
        meanRadial /= weightSum
        var denominator = 0.0
        for index in radial.indices {
            radial[index].2 -= meanRadial
            denominator += radial[index].1 * simd_length_squared(radial[index].2)
        }
        guard denominator > 1e-30 else { return [:] }
        var forces: [Int: SIMD3<Double>] = [:]
        for (id, weight, r) in radial {
            let f = simd_cross(a, r) * (magnitudeNewtonMetres * weight / denominator)
            if simd_length(f) > 0 { forces[id] = f }
        }
        return forces
    }

    static func centroid(of ids: [Int], positions: [Int: SIMD3<Double>]) -> SIMD3<Double> {
        let points = ids.compactMap { positions[$0] }
        guard !points.isEmpty else { return .zero }
        return points.reduce(.zero, +) / Double(points.count)
    }

    /// Resultant force and moment of nodal forces about a point [N, N·m].
    static func resultant(_ forces: [Int: SIMD3<Double>], mesh: CalculiXMeshData,
                          about point: SIMD3<Double>) -> (force: SIMD3<Double>, moment: SIMD3<Double>) {
        let positions = Dictionary(uniqueKeysWithValues: mesh.nodes.map { ($0.id, SIMD3($0.x, $0.y, $0.z)) })
        var force = SIMD3<Double>.zero, moment = SIMD3<Double>.zero
        for (id, f) in forces {
            guard let p = positions[id] else { continue }
            force += f
            moment += simd_cross(p - point, f)
        }
        return (force, moment)
    }
}
