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

    /// Both files are written by one Gmsh mesh operation. Match by triangle
    /// vertices because STL does not retain Gmsh's surface tags or ordering.
    static func build(mshText: String, stlMesh: STLMesh, meshSHA256: String) throws -> STEPFaceCatalog {
        let preview = try CADBRepPreviewReader.read(mshText: mshText, bodyMap: "")
        let span = max(stlMesh.boundingBox.length, stlMesh.boundingBox.width, stlMesh.boundingBox.height, 1)
        let quantum = max(span * 1e-7, 1e-4)
        var available: [TriangleKey: [Int]] = [:]
        for index in 0..<stlMesh.triangleCount {
            let base = index * 3
            let corners = (0..<3).map { offset -> SIMD3<Double> in
                let vertex = Int(stlMesh.indices[base + offset]) * 3
                return SIMD3(Double(stlMesh.vertices[vertex]), Double(stlMesh.vertices[vertex + 1]), Double(stlMesh.vertices[vertex + 2]))
            }
            available[TriangleKey(corners, quantum: quantum), default: []].append(index)
        }

        var mapped: [Face] = []
        for face in preview.faces {
            let positions = preview.bodies[face.bodyIndex].positions
            var indices: [Int] = []
            for triangle in face.triangles {
                let corners = (0..<3).map { SIMD3<Double>(positions[triangle * 3 + $0]) }
                let key = TriangleKey(corners, quantum: quantum)
                guard var matches = available[key], let index = matches.popLast() else {
                    throw MappingError.unmatchedTriangle(surface: face.surfaceTag)
                }
                available[key] = matches
                indices.append(index)
            }
            guard !indices.isEmpty else { continue }
            mapped.append(Face(surfaceTag: face.surfaceTag, reference: face.reference, triangleIndices: indices.sorted()))
        }
        guard !mapped.isEmpty else { throw MappingError.noFaces }
        return STEPFaceCatalog(meshSHA256: meshSHA256, faces: mapped)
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
