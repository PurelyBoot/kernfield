import Foundation
import simd

/// The evaluated B-rep, tessellated for the CAD viewport. Bodies keep the
/// feature that produced them and edges keep their exact kernel bounding box,
/// which is what Fillet and Chamfer store as their edge reference.
struct CADBRepPreview: Equatable, Sendable {
    struct Body: Equatable, Sendable {
        var volumeTag: Int
        var featureID: UUID?
        /// Three vertices per triangle, oriented outwards.
        var positions: [SIMD3<Float>]
        var normals: [SIMD3<Float>]
    }

    struct Edge: Equatable, Sendable {
        var curveTag: Int
        var bodyFeatureID: UUID?
        var boundingBox: [Double]
        /// Line segments as consecutive point pairs.
        var segments: [SIMD3<Double>]

        var midpoint: SIMD3<Double> {
            guard !segments.isEmpty else { return .zero }
            var best = segments[0]
            let center = SIMD3((boundingBox[0] + boundingBox[3]) / 2, (boundingBox[1] + boundingBox[4]) / 2, (boundingBox[2] + boundingBox[5]) / 2)
            for p in segments where simd_distance(p, center) < simd_distance(best, center) { best = p }
            return best
        }

        var reference: CADEdgeReference {
            let m = midpoint
            return CADEdgeReference(boundingBox: boundingBox, midpoint: [m.x, m.y, m.z])
        }

        func matches(_ reference: CADEdgeReference, tolerance: Double = 1e-3) -> Bool {
            guard reference.boundingBox.count == 6, boundingBox.count == 6 else { return false }
            return zip(reference.boundingBox, boundingBox).allSatisfy { abs($0 - $1) <= tolerance }
        }
    }

    /// A B-rep face of a body: its triangles are `triangles` (indices into the
    /// body's triangle list, three positions each).
    struct Face: Equatable, Sendable {
        var surfaceTag: Int
        var bodyFeatureID: UUID?
        var bodyIndex: Int
        var triangles: Range<Int>
        var boundingBox: [Double]
        var normal: SIMD3<Double>
        var centroid: SIMD3<Double>
        var isPlanar: Bool

        var reference: CADFaceReference {
            CADFaceReference(boundingBox: boundingBox, normal: [normal.x, normal.y, normal.z], point: [centroid.x, centroid.y, centroid.z], isPlanar: isPlanar)
        }

        func matches(_ reference: CADFaceReference, tolerance: Double = 1e-3) -> Bool {
            guard reference.boundingBox.count == 6, boundingBox.count == 6 else { return false }
            return zip(reference.boundingBox, boundingBox).allSatisfy { abs($0 - $1) <= tolerance }
        }
    }

    var bodies: [Body]
    var edges: [Edge]
    var faces: [Face] = []

    func face(body: Int, triangle: Int) -> Face? {
        faces.first { $0.bodyIndex == body && $0.triangles.contains(triangle) }
    }

    var boundingBox: (min: SIMD3<Double>, max: SIMD3<Double>)? {
        let points = bodies.flatMap(\.positions)
        guard let first = points.first else { return nil }
        var lo = SIMD3<Double>(first), hi = lo
        for p in points { let d = SIMD3<Double>(p); lo = simd_min(lo, d); hi = simd_max(hi, d) }
        return (lo, hi)
    }

    func edges(of featureID: UUID) -> [Edge] { edges.filter { $0.bodyFeatureID == featureID } }
}

/// Reads a Gmsh MSH 4.1 ASCII file plus the "volumeTag featureUUID" map
/// written by the preview script.
enum CADBRepPreviewReader {
    enum Failure: LocalizedError {
        case malformed(String)
        var errorDescription: String? {
            switch self {
            case .malformed(let section): return L("The B-rep preview mesh could not be read (\(section)).")
            }
        }
    }

    static func read(mshText: String, bodyMap: String) throws -> CADBRepPreview {
        var featureByVolume: [Int: UUID] = [:]
        for line in bodyMap.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ")
            guard parts.count == 2, let tag = Double(parts[0]), let id = UUID(uuidString: String(parts[1])) else { continue }
            featureByVolume[Int(tag)] = id
        }

        var tokens = Tokenizer(mshText)
        var curveBoxes: [Int: [Double]] = [:]
        var surfaceCurves: [Int: [Int]] = [:]
        var surfaceBoxes: [Int: [Double]] = [:]
        var volumeSurfaces: [Int: [(tag: Int, sign: Double)]] = [:]
        var nodes: [Int: SIMD3<Double>] = [:]
        var curveSegments: [Int: [(Int, Int)]] = [:]
        var surfaceTriangles: [Int: [(Int, Int, Int)]] = [:]

        while let token = tokens.next() {
            switch token {
            case "$Entities":
                guard let np = tokens.int(), let nc = tokens.int(), let ns = tokens.int(), let nv = tokens.int() else { throw Failure.malformed("Entities") }
                for _ in 0..<np {
                    _ = tokens.int(); _ = tokens.double(); _ = tokens.double(); _ = tokens.double()
                    tokens.skip(tokens.int() ?? 0)
                }
                for _ in 0..<nc {
                    guard let tag = tokens.int() else { throw Failure.malformed("curves") }
                    curveBoxes[tag] = (0..<6).map { _ in tokens.double() ?? 0 }
                    tokens.skip(tokens.int() ?? 0)
                    tokens.skip(tokens.int() ?? 0)
                }
                for _ in 0..<ns {
                    guard let tag = tokens.int() else { throw Failure.malformed("surfaces") }
                    surfaceBoxes[tag] = (0..<6).map { _ in tokens.double() ?? 0 }
                    tokens.skip(tokens.int() ?? 0)
                    let count = tokens.int() ?? 0
                    surfaceCurves[tag] = (0..<count).map { _ in abs(tokens.int() ?? 0) }
                }
                for _ in 0..<nv {
                    guard let tag = tokens.int() else { throw Failure.malformed("volumes") }
                    tokens.skip(6)
                    tokens.skip(tokens.int() ?? 0)
                    let count = tokens.int() ?? 0
                    volumeSurfaces[tag] = (0..<count).map { _ in
                        let signed = tokens.int() ?? 0
                        return (abs(signed), signed < 0 ? -1 : 1)
                    }
                }
            case "$Nodes":
                guard let blocks = tokens.int() else { throw Failure.malformed("Nodes") }
                tokens.skip(3)
                for _ in 0..<blocks {
                    _ = tokens.int(); _ = tokens.int()
                    let parametric = tokens.int() ?? 0
                    let count = tokens.int() ?? 0
                    let tags = (0..<count).map { _ in tokens.int() ?? 0 }
                    // The preview script does not request parametric coordinates.
                    guard parametric == 0 else { throw Failure.malformed("parametric nodes") }
                    for tag in tags {
                        nodes[tag] = SIMD3(tokens.double() ?? 0, tokens.double() ?? 0, tokens.double() ?? 0)
                    }
                }
            case "$Elements":
                guard let blocks = tokens.int() else { throw Failure.malformed("Elements") }
                tokens.skip(3)
                for _ in 0..<blocks {
                    let dim = tokens.int() ?? 0
                    let entity = tokens.int() ?? 0
                    let type = tokens.int() ?? 0
                    let count = tokens.int() ?? 0
                    let nodesPerElement: Int
                    switch type {
                    case 15: nodesPerElement = 1
                    case 1: nodesPerElement = 2
                    case 2: nodesPerElement = 3
                    case 3: nodesPerElement = 4
                    case 4: nodesPerElement = 4
                    case 8: nodesPerElement = 3
                    case 9: nodesPerElement = 6
                    default: throw Failure.malformed("element type \(type)")
                    }
                    for _ in 0..<count {
                        _ = tokens.int()
                        let ids = (0..<nodesPerElement).map { _ in tokens.int() ?? 0 }
                        if dim == 1, type == 1 { curveSegments[entity, default: []].append((ids[0], ids[1])) }
                        if dim == 2, type == 2 { surfaceTriangles[entity, default: []].append((ids[0], ids[1], ids[2])) }
                    }
                }
            default:
                continue
            }
        }

        var bodies: [CADBRepPreview.Body] = []
        var faces: [CADBRepPreview.Face] = []
        var curveOwner: [Int: UUID?] = [:]
        for volume in volumeSurfaces.keys.sorted() {
            let featureID = featureByVolume[volume]
            var triangles: [(face: Int, nodes: [Int])] = []
            for (surface, _) in volumeSurfaces[volume] ?? [] {
                for curve in surfaceCurves[surface] ?? [] where curveOwner[curve] == nil { curveOwner[curve] = featureID }
                for t in surfaceTriangles[surface] ?? [] where nodes[t.0] != nil && nodes[t.1] != nil && nodes[t.2] != nil {
                    triangles.append((surface, [t.0, t.1, t.2]))
                }
            }
            guard !triangles.isEmpty else { continue }
            orientConsistently(&triangles, nodes: nodes)
            // Smooth normals within a face, crisp edges between faces.
            var vertexNormals: [Int: [Int: SIMD3<Double>]] = [:]
            for t in triangles {
                let a = nodes[t.nodes[0]]!, b = nodes[t.nodes[1]]!, c = nodes[t.nodes[2]]!
                let n = simd_cross(b - a, c - a)
                for id in t.nodes { vertexNormals[t.face, default: [:]][id, default: .zero] += n }
            }
            var positions: [SIMD3<Float>] = []
            var normals: [SIMD3<Float>] = []
            // Faces: contiguous triangle ranges per surface, with an outward mean normal.
            var start = 0
            while start < triangles.count {
                let surface = triangles[start].face
                var end = start
                var area = SIMD3<Double>.zero, centre = SIMD3<Double>.zero, weight = 0.0
                var planar = true
                while end < triangles.count && triangles[end].face == surface { end += 1 }
                var firstNormal: SIMD3<Double>?
                for t in triangles[start..<end] {
                    let a = nodes[t.nodes[0]]!, b = nodes[t.nodes[1]]!, c = nodes[t.nodes[2]]!
                    let n = simd_cross(b - a, c - a)
                    let w = simd_length(n)
                    guard w > 0 else { continue }
                    area += n; centre += (a + b + c) / 3 * w; weight += w
                    let unit = n / w
                    if let firstNormal { if simd_dot(unit, firstNormal) < 0.9999 { planar = false } } else { firstNormal = unit }
                }
                if weight > 0 {
                    faces.append(CADBRepPreview.Face(surfaceTag: surface, bodyFeatureID: featureID, bodyIndex: bodies.count,
                                                     triangles: start..<end, boundingBox: surfaceBoxes[surface] ?? [],
                                                     normal: simd_normalize(area), centroid: centre / weight, isPlanar: planar))
                }
                start = end
            }
            positions.reserveCapacity(triangles.count * 3)
            normals.reserveCapacity(triangles.count * 3)
            for t in triangles {
                for id in t.nodes {
                    positions.append(SIMD3<Float>(nodes[id]!))
                    let n = vertexNormals[t.face]?[id] ?? .zero
                    let length = simd_length(n)
                    normals.append(SIMD3<Float>(length > 0 ? n / length : SIMD3(0, 0, 1)))
                }
            }
            bodies.append(CADBRepPreview.Body(volumeTag: volume, featureID: featureID, positions: positions, normals: normals))
        }

        let edges = curveSegments.keys.sorted().compactMap { curve -> CADBRepPreview.Edge? in
            guard let box = curveBoxes[curve], let owner = curveOwner[curve] else { return nil }
            let points = (curveSegments[curve] ?? []).flatMap { pair -> [SIMD3<Double>] in
                guard let a = nodes[pair.0], let b = nodes[pair.1] else { return [] }
                return [a, b]
            }
            return CADBRepPreview.Edge(curveTag: curve, bodyFeatureID: owner, boundingBox: box, segments: points)
        }
        return CADBRepPreview(bodies: bodies, edges: edges, faces: faces)
    }

    /// Gmsh does not orient surface triangles consistently with the volume.
    /// Propagate one orientation over shared edges, then make the enclosed
    /// volume positive so every triangle faces outwards.
    private static func orientConsistently(_ triangles: inout [(face: Int, nodes: [Int])], nodes: [Int: SIMD3<Double>]) {
        struct EdgeKey: Hashable { let a: Int; let b: Int }
        var byEdge: [EdgeKey: [Int]] = [:]
        for (index, t) in triangles.enumerated() {
            for k in 0..<3 {
                let a = t.nodes[k], b = t.nodes[(k + 1) % 3]
                byEdge[EdgeKey(a: min(a, b), b: max(a, b)), default: []].append(index)
            }
        }
        var visited = Array(repeating: false, count: triangles.count)
        for seed in triangles.indices where !visited[seed] {
            visited[seed] = true
            var queue = [seed]
            var componentMembers = [seed]
            while let current = queue.popLast() {
                let t = triangles[current].nodes
                for k in 0..<3 {
                    let a = t[k], b = t[(k + 1) % 3]
                    for neighbor in byEdge[EdgeKey(a: min(a, b), b: max(a, b))] ?? [] where !visited[neighbor] {
                        let n = triangles[neighbor].nodes
                        // A consistent neighbour runs the shared edge as b→a.
                        let sameDirection = (0..<3).contains { n[$0] == a && n[($0 + 1) % 3] == b }
                        if sameDirection { triangles[neighbor].nodes = [n[0], n[2], n[1]] }
                        visited[neighbor] = true
                        queue.append(neighbor)
                        componentMembers.append(neighbor)
                    }
                }
            }
            let enclosed = componentMembers.reduce(0.0) { sum, index in
                let t = triangles[index].nodes
                return sum + simd_dot(nodes[t[0]]!, simd_cross(nodes[t[1]]!, nodes[t[2]]!))
            }
            if enclosed < 0 {
                for index in componentMembers {
                    let n = triangles[index].nodes
                    triangles[index].nodes = [n[0], n[2], n[1]]
                }
            }
        }
    }

    private struct Tokenizer {
        private var scanner: [Substring]
        private var index = 0
        init(_ text: String) { scanner = text.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\r" || $0 == "\t" }) }
        mutating func next() -> String? {
            guard index < scanner.count else { return nil }
            defer { index += 1 }
            return String(scanner[index])
        }
        mutating func int() -> Int? { next().flatMap { Int($0) } }
        mutating func double() -> Double? { next().flatMap { Double($0) } }
        mutating func skip(_ count: Int) { index += max(0, count) }
    }
}
