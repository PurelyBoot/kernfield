//
//  FEMConformingSurface.swift
//  Kernfield - Open Engineering Workbench
//
//  Exterior element faces of a tetrahedral mesh: picked CAD faces, contact
//  pairs between parts, and repair of folded quadratic elements.
//

import Foundation
import simd

/// One exterior element face; `side` is CalculiX's face number S1…S6.
struct FEMElementFace: Equatable, Sendable {
    var element: Int
    var body: Int
    var side: Int
    var corners: [Int]
    var mids: [Int]
    /// Outward unit normal.
    var normal: SIMD3<Double>
    var areaSquareMetres: Double
    var centre: SIMD3<Double>

    var nodes: [Int] { corners + mids }
    var edgeLength: Double { (areaSquareMetres * 2.3094).squareRoot() }
}

struct FEMConformingSurface: Sendable {
    let faces: [FEMElementFace]
    let positions: [Int: SIMD3<Double>]

    init(mesh: CalculiXMeshData) {
        var positions: [Int: SIMD3<Double>] = [:]
        positions.reserveCapacity(mesh.nodes.count)
        for n in mesh.nodes { positions[n.id] = SIMD3(n.x, n.y, n.z) }
        struct Key: Hashable { var a: Int, b: Int, c: Int, d: Int }
        func key(_ corners: [Int]) -> Key {
            let s = corners.sorted()
            return Key(a: s[0], b: s[1], c: s[2], d: s.count > 3 ? s[3] : 0)
        }
        // Element index × 8 + side; −1 once a second element shares the face.
        var owner: [Key: Int] = [:]
        owner.reserveCapacity(mesh.elements.count * 2)
        for (index, element) in mesh.elements.enumerated() {
            for (side, face) in FEMNodalLoadDistribution.elementFaces(element.nodeIDs).enumerated() {
                let k = key(face.corners)
                owner[k] = owner[k] == nil ? index * 8 + side : -1
            }
        }
        var result: [FEMElementFace] = []
        for code in owner.values.sorted() where code >= 0 {
            let element = mesh.elements[code / 8]
            let face = FEMNodalLoadDistribution.elementFaces(element.nodeIDs)[code % 8]
            let p = face.corners.compactMap { positions[$0] }
            guard p.count == face.corners.count else { continue }
            var area = simd_cross(p[1] - p[0], p[2] - p[0]) / 2
            if p.count == 4 { area += simd_cross(p[2] - p[0], p[3] - p[0]) / 2 }
            let size = simd_length(area)
            guard size > 0 else { continue }
            let onSurface = face.mids.isEmpty ? p : face.mids.compactMap { positions[$0] }
            let centre = onSurface.reduce(.zero, +) / Double(max(onSurface.count, 1))
            let cornerCount = element.nodeIDs.count == 10 ? 4 : element.nodeIDs.count
            let inside = element.nodeIDs.prefix(cornerCount).compactMap { positions[$0] }.reduce(.zero, +) / Double(cornerCount)
            var normal = area / size
            if simd_dot(normal, p[0] - inside) < 0 { normal = -normal }
            result.append(FEMElementFace(element: element.id, body: element.body, side: code % 8 + 1, corners: face.corners,
                                         mids: face.mids, normal: normal, areaSquareMetres: size, centre: centre))
        }
        faces = result
        self.positions = positions
    }

    /// Element faces lying on picked CAD triangles. The outward normal must
    /// agree, so of two touching parts only the picked one answers.
    func faces(on region: FEMFaceRegion, stlMesh: STLMesh) -> [FEMElementFace] {
        let scale = FEMRegionNodeMapper.stlToMetres
        typealias Triangle = (a: SIMD3<Double>, b: SIMD3<Double>, c: SIMD3<Double>, n: SIMD3<Double>)
        var triangles: [Triangle] = []
        var target = 0.0
        for index in region.triangleIndices where index >= 0 && index < stlMesh.triangleCount {
            let v = STLFaceClusterer.triangleVertices(mesh: stlMesh, triangle: index)
            let a = SIMD3(v.0.0, v.0.1, v.0.2) * scale, b = SIMD3(v.1.0, v.1.1, v.1.2) * scale, c = SIMD3(v.2.0, v.2.1, v.2.2) * scale
            let cross = simd_cross(b - a, c - a)
            let length = simd_length(cross)
            guard length > 0 else { continue }
            triangles.append((a, b, c, cross / length))
            target += length / 2
        }
        guard !triangles.isEmpty, !faces.isEmpty else { return [] }

        var low = triangles[0].a, high = triangles[0].a
        for t in triangles { for p in [t.a, t.b, t.c] { low = simd_min(low, p); high = simd_max(high, p) } }
        let reach = faces.map(\.edgeLength).max()! * 0.5
        low -= SIMD3(repeating: reach); high += SIMD3(repeating: reach)
        let near = faces.filter { all($0.centre .>= low) && all($0.centre .<= high) }
        guard !near.isEmpty else { return [] }
        // Half the edge length of the elements at the pick is the widest band.
        let widest = near.map(\.edgeLength).max()! * 0.5
        let grid = FEMSpatialGrid(low: low, high: high, cell: max(widest, simd_reduce_max(high - low) / 48))
        var buckets: [SIMD3<Int32>: [Int]] = [:]
        for (index, t) in triangles.enumerated() {
            let lo = simd_min(t.a, simd_min(t.b, t.c)) - SIMD3(repeating: widest)
            let hi = simd_max(t.a, simd_max(t.b, t.c)) + SIMD3(repeating: widest)
            grid.forEachCell(lo, hi) { buckets[$0, default: []].append(index) }
        }
        // Distance of each face centre to the pick, only from the outer side.
        // Some STL exports turn single surfaces inside out: then the other one.
        var distances: [(face: FEMElementFace, distance: Double)] = []
        for side in [1.0, -1.0] where distances.isEmpty {
            for face in near {
                var best = Double.infinity
                for index in buckets[grid.cell(of: face.centre)] ?? [] {
                    let t = triangles[index]
                    guard simd_dot(t.n, face.normal) * side > 0.5 else { continue }
                    best = min(best, FEMRegionNodeMapper.distance(face.centre, t.a, t.b, t.c))
                }
                if best < face.edgeLength * 0.5 { distances.append((face, best)) }
            }
        }
        // The CAD preview is faceted: widen the band until the area fits.
        var picked: [FEMElementFace] = []
        for fraction in [0.05, 0.12, 0.25, 0.5] {
            picked = distances.filter { $0.distance <= $0.face.edgeLength * fraction }.map(\.face)
            if picked.reduce(0, { $0 + $1.areaSquareMetres }) >= target * 0.97 { break }
        }
        return picked
    }

    /// Touching surfaces of different parts.
    struct ContactPair: Equatable, Sendable {
        var bodyA: Int
        var bodyB: Int
        var facesA: [FEMElementFace]
        var facesB: [FEMElementFace]
        var areaSquareMetres: Double { min(facesA.reduce(0) { $0 + $1.areaSquareMetres }, facesB.reduce(0) { $0 + $1.areaSquareMetres }) }
    }

    func contactPairs(toleranceMetres: Double) -> [ContactPair] {
        let bodies = Dictionary(grouping: faces.indices, by: { faces[$0].body })
        guard bodies.count > 1, let first = faces.first else { return [] }
        var low = first.centre, high = first.centre, longest = 0.0
        for face in faces { low = simd_min(low, face.centre); high = simd_max(high, face.centre); longest = max(longest, face.edgeLength) }
        let margin = longest + toleranceMetres
        low -= SIMD3(repeating: margin); high += SIMD3(repeating: margin)
        let grid = FEMSpatialGrid(low: low, high: high, cell: max(longest, simd_reduce_max(high - low) / 96))
        var buckets: [SIMD3<Int32>: [Int]] = [:]
        for (index, face) in faces.enumerated() {
            let p = face.corners.compactMap { positions[$0] }
            let lo = p.reduce(p[0]) { simd_min($0, $1) } - SIMD3(repeating: toleranceMetres)
            let hi = p.reduce(p[0]) { simd_max($0, $1) } + SIMD3(repeating: toleranceMetres)
            grid.forEachCell(lo, hi) { buckets[$0, default: []].append(index) }
        }
        struct Pair: Hashable { var a: Int, b: Int }
        var sides: [Pair: (a: Set<Int>, b: Set<Int>)] = [:]
        for (index, face) in faces.enumerated() {
            for other in buckets[grid.cell(of: face.centre)] ?? [] {
                let candidate = faces[other]
                guard candidate.body != face.body, simd_dot(candidate.normal, face.normal) < -0.5 else { continue }
                let p = candidate.corners.compactMap { positions[$0] }
                // Two flat facets on a curved seat are up to a chord height apart.
                let bow = max(chordHeight(face), chordHeight(candidate))
                guard FEMRegionNodeMapper.distance(face.centre, p[0], p[1], p[2]) <= toleranceMetres + bow else { continue }
                let pair = Pair(a: min(face.body, candidate.body), b: max(face.body, candidate.body))
                var entry = sides[pair] ?? ([], [])
                if face.body == pair.a { entry.a.insert(index); entry.b.insert(other) } else { entry.b.insert(index); entry.a.insert(other) }
                sides[pair] = entry
            }
        }
        return sides.sorted { ($0.key.a, $0.key.b) < ($1.key.a, $1.key.b) }.map { pair, entry in
            ContactPair(bodyA: pair.a, bodyB: pair.b, facesA: entry.a.sorted().map { faces[$0] }, facesB: entry.b.sorted().map { faces[$0] })
        }
    }

    /// Distance of the curved mid-side nodes from the flat corner triangle.
    private func chordHeight(_ face: FEMElementFace) -> Double {
        guard let origin = positions[face.corners[0]] else { return 0 }
        return face.mids.compactMap { positions[$0] }.map { abs(simd_dot($0 - origin, face.normal)) }.max() ?? 0
    }

    // MARK: Nodal weights

    /// Consistent area share of each node [m²].
    static func nodalAreas(_ faces: [FEMElementFace]) -> [Int: Double] {
        var areas: [Int: Double] = [:]
        for face in faces {
            let receivers = face.mids.isEmpty ? face.corners : face.mids
            for id in receivers { areas[id, default: 0] += face.areaSquareMetres / Double(receivers.count) }
        }
        return areas
    }

    /// Area-weighted outward unit normal at each node of the faces.
    static func nodalNormals(_ faces: [FEMElementFace]) -> [Int: SIMD3<Double>] {
        var normals: [Int: SIMD3<Double>] = [:]
        for face in faces { for id in face.nodes { normals[id, default: .zero] += face.normal * face.areaSquareMetres } }
        return normals.compactMapValues { simd_length($0) > 0 ? simd_normalize($0) : nil }
    }
}

/// Uniform cells for neighbour searches.
struct FEMSpatialGrid: Sendable {
    var low: SIMD3<Double>
    var high: SIMD3<Double>
    var cell: Double

    func cell(of p: SIMD3<Double>) -> SIMD3<Int32> {
        let q = (simd_clamp(p, low, high) - low) / cell
        return SIMD3(Int32(q.x), Int32(q.y), Int32(q.z))
    }

    func forEachCell(_ lo: SIMD3<Double>, _ hi: SIMD3<Double>, _ body: (SIMD3<Int32>) -> Void) {
        let a = cell(of: lo), b = cell(of: hi)
        for x in a.x...b.x { for y in a.y...b.y { for z in a.z...b.z { body(SIMD3(x, y, z)) } } }
    }
}

extension FEMRegionNodeMapper {
    static func distance(_ p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) -> Double {
        distancePointToTriangle((p.x, p.y, p.z), (a.x, a.y, a.z), (b.x, b.y, b.z), (c.x, c.y, c.z))
    }
}

/// Volume and position of one part of the mesh, for the part list.
struct FEMMeshBody: Codable, Equatable, Identifiable, Sendable {
    var id: Int
    var elementCount: Int
    var volumeCubicMillimetres: Double
    /// Centre of volume [mm].
    var centre: [Double]
}

struct FEMMeshContact: Codable, Equatable, Identifiable, Sendable {
    var id: String { "\(bodyA)-\(bodyB)" }
    var bodyA: Int
    var bodyB: Int
    var areaSquareMillimetres: Double
}

/// Parts and contact pairs found in the mesh, stored next to it.
struct FEMMeshAssembly: Codable, Equatable, Sendable {
    static let fileName = "kernfield-parts.json"
    var bodies: [FEMMeshBody] = []
    var contacts: [FEMMeshContact] = []

    static func load(casePath: String) -> FEMMeshAssembly? {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(fileName)
        return (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(FEMMeshAssembly.self, from: $0) }
    }

    func write(casePath: String) throws {
        try JSONEncoder().encode(self).write(to: URL(fileURLWithPath: casePath).appendingPathComponent(Self.fileName), options: .atomic)
    }

    static func bodies(of mesh: CalculiXMeshData, positions: [Int: SIMD3<Double>]) -> [FEMMeshBody] {
        var sums: [Int: (count: Int, volume: Double, moment: SIMD3<Double>)] = [:]
        for element in mesh.elements {
            let p = element.nodeIDs.prefix(4).compactMap { positions[$0] }
            guard p.count == 4 else { continue }
            let volume = abs(simd_dot(p[1] - p[0], simd_cross(p[2] - p[0], p[3] - p[0]))) / 6
            var entry = sums[element.body] ?? (0, 0, .zero)
            entry.count += 1
            entry.volume += volume
            entry.moment += (p[0] + p[1] + p[2] + p[3]) / 4 * volume
            sums[element.body] = entry
        }
        return sums.sorted { $0.key < $1.key }.map { id, sum in
            let centre = sum.moment / max(sum.volume, 1e-30) * 1000
            return FEMMeshBody(id: id, elementCount: sum.count, volumeCubicMillimetres: sum.volume * 1e9, centre: [centre.x, centre.y, centre.z])
        }
    }
}

/// Ten-node tetrahedra: derivatives, folded elements, straightening.
enum FEMTet10 {
    /// Corner pair of each mid-side node (CalculiX order).
    static let edges: [(Int, Int)] = [(0, 1), (1, 2), (2, 0), (0, 3), (1, 3), (2, 3)]
    static let gaussPoints: [SIMD3<Double>] = {
        let a = 0.1381966011250105, b = 0.5854101966249685
        return [SIMD3(a, a, a), SIMD3(b, a, a), SIMD3(a, b, a), SIMD3(a, a, b)]
    }()

    static func shape(_ p: SIMD3<Double>) -> [Double] {
        let r = p.x, s = p.y, t = p.z, u = 1 - r - s - t
        let corners: [Double] = [u * (2 * u - 1), r * (2 * r - 1), s * (2 * s - 1), t * (2 * t - 1)]
        let mids: [Double] = [4 * u * r, 4 * r * s, 4 * s * u, 4 * u * t, 4 * r * t, 4 * s * t]
        return corners + mids
    }

    static func derivatives(_ p: SIMD3<Double>) -> [SIMD3<Double>] {
        let r = p.x, s = p.y, t = p.z, u = 1 - r - s - t
        var d: [SIMD3<Double>] = []
        d.reserveCapacity(10)
        d.append(SIMD3(repeating: 1 - 4 * u))
        d.append(SIMD3(4 * r - 1, 0, 0))
        d.append(SIMD3(0, 4 * s - 1, 0))
        d.append(SIMD3(0, 0, 4 * t - 1))
        d.append(SIMD3(4 * (u - r), -4 * r, -4 * r))
        d.append(SIMD3(4 * s, 4 * r, 0))
        d.append(SIMD3(-4 * s, 4 * (u - s), -4 * s))
        d.append(SIMD3(-4 * t, -4 * t, 4 * (u - t)))
        d.append(SIMD3(4 * t, 0, 4 * r))
        d.append(SIMD3(0, 4 * t, 4 * s))
        return d
    }

    /// Columns are ∂x/∂r, ∂x/∂s, ∂x/∂t.
    static func jacobian(_ x: [SIMD3<Double>], _ d: [SIMD3<Double>]) -> simd_double3x3 {
        var j = simd_double3x3()
        for i in x.indices { j += simd_double3x3(columns: (x[i] * d[i].x, x[i] * d[i].y, x[i] * d[i].z)) }
        return j
    }

    private static let checkDerivatives: [[SIMD3<Double>]] = (gaussPoints + [.zero, SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)]).map(derivatives)

    /// CalculiX stops at a non-positive Jacobian. Mid-side nodes of elements
    /// folded over by a tight radius move to the middle of their edge.
    static func straightenFolded(_ mesh: CalculiXMeshData) -> (mesh: CalculiXMeshData, repaired: Int) {
        guard mesh.elementType == "C3D10" else { return (mesh, 0) }
        var index: [Int: Int] = [:]
        index.reserveCapacity(mesh.nodes.count)
        var points = mesh.nodes.map { SIMD3($0.x, $0.y, $0.z) }
        for (offset, node) in mesh.nodes.enumerated() { index[node.id] = offset }
        var repaired = 0
        // A moved node belongs to its neighbours too; a few sweeps settle that.
        for _ in 0..<5 {
            var changed = false
            for element in mesh.elements {
                let ids = element.nodeIDs.compactMap { index[$0] }
                guard ids.count == 10 else { continue }
                let x = ids.map { points[$0] }
                let straight = simd_dot(x[1] - x[0], simd_cross(x[2] - x[0], x[3] - x[0]))
                let worst = checkDerivatives.map { jacobian(x, $0).determinant }.min()!
                guard worst <= straight * 0.02, straight > 0 else { continue }
                for (k, edge) in edges.enumerated() { points[ids[4 + k]] = (x[edge.0] + x[edge.1]) / 2 }
                repaired += 1
                changed = true
            }
            if !changed { break }
        }
        guard repaired > 0 else { return (mesh, 0) }
        var out = mesh
        for i in out.nodes.indices { out.nodes[i].x = points[i].x; out.nodes[i].y = points[i].y; out.nodes[i].z = points[i].z }
        return (out, repaired)
    }
}
