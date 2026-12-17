import Foundation
import simd

/// Maps B-rep surfaces to a particular display tessellation. The CAD face
/// reference survives remeshing; triangle indices never serve as its identity.
struct STEPFaceCatalog: Codable, Sendable {
    struct Face: Codable, Sendable {
        var surfaceTag: Int
        var reference: CADFaceReference
        var triangleIndices: [Int]
    }

    var meshSHA256: String
    var faces: [Face]
    /// Scale chosen at import. A solver case can regenerate its surface from
    /// the STEP master without guessing units from a display tessellation.
    var unitScale: Double? = nil

    static func sidecarURL(forSTL url: URL) -> URL {
        url.deletingPathExtension().appendingPathExtension("faces.json")
    }

    static func load(forSTL url: URL) throws -> STEPFaceCatalog? {
        let sidecar = sidecarURL(forSTL: url)
        guard FileManager.default.fileExists(atPath: sidecar.path) else { return nil }
        let catalog = try JSONDecoder().decode(STEPFaceCatalog.self, from: Data(contentsOf: sidecar))
        guard catalog.meshSHA256 == (try GeometryFingerprint.sha256(at: url)) else { return nil }
        return catalog
    }

    func face(containing triangle: Int) -> Face? {
        faces.first { $0.triangleIndices.contains(triangle) }
    }

    /// Faces whose triangles were not all found in the work mesh. They stay
    /// unselectable as CAD faces; picks there use the triangle fallback.
    var unmappedSurfaceTags: [Int]? = nil

    /// Both files are written by one Gmsh mesh operation. Match by triangle
    /// vertices because STL does not retain Gmsh's surface tags or ordering.
    /// Exact (quantised) corner keys first; a corner-wise tolerance search
    /// catches rounding at a quantum boundary. A face that still cannot be
    /// matched completely is left out instead of discarding the whole catalog.
    static func build(mshText: String, stlMesh: STLMesh, meshSHA256: String) throws -> STEPFaceCatalog {
        let preview = try CADBRepPreviewReader.read(mshText: mshText, bodyMap: "")
        let box = stlMesh.boundingBox
        let span = max(box.length, box.width, box.height, 1)
        let magnitude = max(abs(box.minX), abs(box.maxX), abs(box.minY), abs(box.maxY), abs(box.minZ), abs(box.maxZ), 1)
        let quantum = max(span * 1e-7, 1e-4)
        // Float32 work-mesh coordinates carry ~6e-8 relative error.
        let tolerance = max(quantum, magnitude * 4e-7)
        var available: [TriangleKey: [Int]] = [:]
        var corners: [[SIMD3<Double>]] = []
        corners.reserveCapacity(stlMesh.triangleCount)
        for index in 0..<stlMesh.triangleCount {
            let base = index * 3
            let points = (0..<3).map { offset -> SIMD3<Double> in
                let vertex = Int(stlMesh.indices[base + offset]) * 3
                return SIMD3(Double(stlMesh.vertices[vertex]), Double(stlMesh.vertices[vertex + 1]), Double(stlMesh.vertices[vertex + 2]))
            }
            corners.append(points)
            available[TriangleKey(points, quantum: quantum), default: []].append(index)
        }
        var used = [Bool](repeating: false, count: stlMesh.triangleCount)
        // Centroid buckets for the tolerance search.
        let cell = max(tolerance * 4, span / 4096)
        func cellOf(_ p: SIMD3<Double>) -> SIMD3<Int> {
            SIMD3(Int(floor(p.x / cell)), Int(floor(p.y / cell)), Int(floor(p.z / cell)))
        }
        var centroidBuckets: [SIMD3<Int>: [Int]] = [:]
        for (index, points) in corners.enumerated() {
            centroidBuckets[cellOf((points[0] + points[1] + points[2]) / 3), default: []].append(index)
        }
        func toleranceMatch(_ points: [SIMD3<Double>]) -> Int? {
            let centre = cellOf((points[0] + points[1] + points[2]) / 3)
            for dx in -1...1 { for dy in -1...1 { for dz in -1...1 {
                for candidate in centroidBuckets[centre &+ SIMD3(dx, dy, dz)] ?? [] where !used[candidate] {
                    let other = corners[candidate]
                    let matchesAll = points.allSatisfy { p in other.contains { simd_distance($0, p) <= tolerance } }
                    if matchesAll { return candidate }
                }
            } } }
            return nil
        }

        var mapped: [Face] = []
        var unmapped: [Int] = []
        for face in preview.faces {
            let positions = preview.bodies[face.bodyIndex].positions
            var indices: [Int] = []
            var complete = true
            for triangle in face.triangles {
                let points = (0..<3).map { SIMD3<Double>(positions[triangle * 3 + $0]) }
                let key = TriangleKey(points, quantum: quantum)
                var match: Int?
                if var matches = available[key] {
                    while match == nil, let candidate = matches.popLast() {
                        if !used[candidate] { match = candidate }
                    }
                    available[key] = matches
                }
                if match == nil { match = toleranceMatch(points) }
                guard let index = match else { complete = false; break }
                used[index] = true
                indices.append(index)
            }
            guard complete else {
                for index in indices { used[index] = false }
                unmapped.append(face.surfaceTag)
                continue
            }
            guard !indices.isEmpty else { continue }
            mapped.append(Face(surfaceTag: face.surfaceTag, reference: face.reference, triangleIndices: indices.sorted()))
        }
        guard !mapped.isEmpty else {
            if let first = unmapped.first { throw MappingError.unmatchedTriangle(surface: first) }
            throw MappingError.noFaces
        }
        var catalog = STEPFaceCatalog(meshSHA256: meshSHA256, faces: mapped)
        catalog.unmappedSurfaceTags = unmapped.isEmpty ? nil : unmapped
        return catalog
    }

    enum MappingError: LocalizedError {
        case noFaces
        case unmatchedTriangle(surface: Int)
        var errorDescription: String? {
            switch self {
            case .noFaces: return "STEP contains no meshed solid faces."
            case .unmatchedTriangle(let surface): return "STEP surface \(surface) could not be mapped to its preview triangles."
            }
        }
    }

    private struct TriangleKey: Hashable {
        var vertices: [[Int64]]

        init(_ points: [SIMD3<Double>], quantum: Double) {
            vertices = points.map { point in
                [point.x, point.y, point.z].map { Int64(($0 / quantum).rounded()) }
            }.sorted { lhs, rhs in lhs.lexicographicallyPrecedes(rhs) }
        }
    }
}
