import Foundation
import simd

/// How strongly a Topo-Opt proposal is turned into a smooth surface.
enum TopologySurfaceSmoothing: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Exact voxel boundary (the FEM domain of the proposal).
    case off
    case light
    case strong

    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return L("Off (voxels)")
        case .light: return L("Light")
        case .strong: return L("Strong")
        }
    }
    /// Taubin smoothing passes.
    var iterations: Int { self == .strong ? 160 : 30 }
}

/// Smooth, closed surface of kept voxels: the 0.5 iso-surface of the occupancy
/// is extracted with surface nets (one vertex per boundary cube, so every strut
/// keeps its topology – a filtered field would let thin struts vanish), then
/// Taubin-smoothed without shrinking and offset so the enclosed volume matches
/// the voxel volume. Points on flat faces of the original design domain stay
/// exactly in those faces.
enum TopologySmoothSurface {
    struct Result: Sendable {
        var mesh: STLMesh
        /// Volume of the kept voxels and of the smooth surface (model units³).
        var voxelVolume: Double
        var surfaceVolume: Double
        var volumeDeviation: Double { voxelVolume > 0 ? surfaceVolume / voxelVolume - 1 : 0 }
    }

    enum Failure: LocalizedError {
        case empty
        var errorDescription: String? { L("The proposal has no material to build a surface from.") }
    }

    static func build(from solid: VoxelSolid, original: VoxelSolid?, smoothing: TopologySurfaceSmoothing, field density: [Float]? = nil) throws -> Result {
        let cellVolume = solid.dx * solid.dy * solid.dz
        let voxelVolume = Double(solid.solid.filter { $0 }.count) * cellVolume
        guard voxelVolume > 0 else { throw Failure.empty }

        // 1. Padded occupancy on the cell-centre lattice.
        let pad = 3
        let nx = solid.nx + 2 * pad, ny = solid.ny + 2 * pad, nz = solid.nz + 2 * pad
        func index(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * ny + y) * nx + x }
        var field = [Float](repeating: 0, count: nx * ny * nz)
        for z in 0..<solid.nz { for y in 0..<solid.ny { for x in 0..<solid.nx where solid.solid[solid.index(x, y, z)] {
            field[index(x + pad, y + pad, z + pad)] = 1
        } } }
        // A continuous density places the surface inside the cells. It is clamped
        // to the kept voxels, so connections and preserved faces stay as decided.
        if let density, density.count == solid.solid.count {
            for z in 0..<solid.nz { for y in 0..<solid.ny { for x in 0..<solid.nx {
                let i = solid.index(x, y, z)
                field[index(x + pad, y + pad, z + pad)] = solid.solid[i] ? max(0.55, density[i]) : min(0.45, density[i])
            } } }
        }

        // 2. Surface nets: one vertex per lattice cube that the iso-surface crosses.
        let iso: Float = 0.5
        func world(_ x: Double, _ y: Double, _ z: Double) -> SIMD3<Double> {
            SIMD3(solid.minX + (x - Double(pad) + 0.5) * solid.dx,
                  solid.minY + (y - Double(pad) + 0.5) * solid.dy,
                  solid.minZ + (z - Double(pad) + 0.5) * solid.dz)
        }
        var vertexOfCube = [Int32](repeating: -1, count: nx * ny * nz)
        var positions: [SIMD3<Double>] = []
        let corners = [(0, 0, 0), (1, 0, 0), (0, 1, 0), (1, 1, 0), (0, 0, 1), (1, 0, 1), (0, 1, 1), (1, 1, 1)]
        let cubeEdges = [(0, 1), (2, 3), (4, 5), (6, 7), (0, 2), (1, 3), (4, 6), (5, 7), (0, 4), (1, 5), (2, 6), (3, 7)]
        for z in 0..<(nz - 1) { for y in 0..<(ny - 1) { for x in 0..<(nx - 1) {
            let values = corners.map { field[index(x + $0.0, y + $0.1, z + $0.2)] }
            let inside = values.map { $0 > iso }
            guard inside.contains(true), inside.contains(false) else { continue }
            var sum = SIMD3<Double>.zero
            var count = 0.0
            for (a, b) in cubeEdges where inside[a] != inside[b] {
                let t = Double((iso - values[a]) / (values[b] - values[a]))
                let pa = SIMD3(Double(corners[a].0), Double(corners[a].1), Double(corners[a].2))
                let pb = SIMD3(Double(corners[b].0), Double(corners[b].1), Double(corners[b].2))
                sum += pa + (pb - pa) * t
                count += 1
            }
            let local = sum / count
            vertexOfCube[index(x, y, z)] = Int32(positions.count)
            positions.append(world(Double(x) + local.x, Double(y) + local.y, Double(z) + local.z))
        } } }

        // Quads across every lattice edge with a sign change.
        var triangles: [SIMD3<Int32>] = []
        func quad(_ a: Int32, _ b: Int32, _ c: Int32, _ d: Int32, flip: Bool) {
            guard a >= 0, b >= 0, c >= 0, d >= 0 else { return }
            if flip { triangles += [SIMD3(a, c, b), SIMD3(a, d, c)] } else { triangles += [SIMD3(a, b, c), SIMD3(a, c, d)] }
        }
        for z in 1..<(nz - 1) { for y in 1..<(ny - 1) { for x in 1..<(nx - 1) {
            let here = field[index(x, y, z)] > iso
            if x + 1 < nx, (field[index(x + 1, y, z)] > iso) != here {
                quad(vertexOfCube[index(x, y - 1, z - 1)], vertexOfCube[index(x, y, z - 1)], vertexOfCube[index(x, y, z)], vertexOfCube[index(x, y - 1, z)], flip: !here)
            }
            if y + 1 < ny, (field[index(x, y + 1, z)] > iso) != here {
                quad(vertexOfCube[index(x - 1, y, z - 1)], vertexOfCube[index(x - 1, y, z)], vertexOfCube[index(x, y, z)], vertexOfCube[index(x, y, z - 1)], flip: !here)
            }
            if z + 1 < nz, (field[index(x, y, z + 1)] > iso) != here {
                quad(vertexOfCube[index(x - 1, y - 1, z)], vertexOfCube[index(x, y - 1, z)], vertexOfCube[index(x, y, z)], vertexOfCube[index(x - 1, y, z)], flip: !here)
            }
        } } }
        guard !triangles.isEmpty else { throw Failure.empty }
        if signedVolume(positions, triangles) < 0 { triangles = triangles.map { SIMD3($0.x, $0.z, $0.y) } }

        // 3. Flat faces of the original domain: snap and keep vertices in them.
        var locks = [SIMD3<Double>](repeating: SIMD3(1, 1, 1), count: positions.count)
        if let original {
            let low = SIMD3(original.minX, original.minY, original.minZ)
            let cell = SIMD3(original.dx, original.dy, original.dz)
            let counts = SIMD3(original.nx, original.ny, original.nz)
            let high = low + cell * SIMD3(Double(counts.x), Double(counts.y), Double(counts.z))
            for i in positions.indices {
                var p = positions[i]
                func cellIndex(_ axis: Int) -> Int { min(counts[axis] - 1, max(0, Int(((p[axis] - low[axis]) / cell[axis]).rounded(.down)))) }
                for axis in 0..<3 {
                    for (plane, boundaryCell) in [(low[axis], 0), (high[axis], counts[axis] - 1)] where abs(p[axis] - plane) < 0.8 * cell[axis] {
                        var c = [cellIndex(0), cellIndex(1), cellIndex(2)]
                        c[axis] = boundaryCell
                        let boundary = original.index(c[0], c[1], c[2])
                        // With a density field the surface may curve away next to the domain face.
                        guard density == nil ? original.solid[boundary] : solid.solid[boundary] else { continue }
                        p[axis] = plane
                        locks[i][axis] = 0
                    }
                }
                positions[i] = p
            }
        }

        // 4. Taubin smoothing (λ/μ) – removes the terraces without shrinking.
        var neighbors = [Set<Int32>](repeating: [], count: positions.count)
        for t in triangles {
            neighbors[Int(t.x)].formUnion([t.y, t.z]); neighbors[Int(t.y)].formUnion([t.x, t.z]); neighbors[Int(t.z)].formUnion([t.x, t.y])
        }
        let adjacency = neighbors.map { Array($0) }
        let reference = positions
        let referenceNormals = vertexNormals(positions, triangles)
        let cell = max(solid.dx, solid.dy, solid.dz)
        // Bounded motion keeps thin struts: a vertex may round a corner inwards
        // by less than half a cell, so a two-cell strut keeps over one cell.
        let maxInward = 0.45 * cell, maxOutward = 0.75 * cell, maxShift = 0.9 * cell
        let lambda = 0.6, mu = -0.61
        for pass in 0..<(smoothing == .off ? 0 : smoothing.iterations * 2) {
            let step = pass.isMultiple(of: 2) ? lambda : mu
            var next = positions
            for i in positions.indices where !adjacency[i].isEmpty {
                var average = SIMD3<Double>.zero
                for j in adjacency[i] { average += positions[Int(j)] }
                average /= Double(adjacency[i].count)
                var candidate = positions[i] + (average - positions[i]) * step * locks[i]
                let n = referenceNormals[i]
                let along = simd_dot(candidate - reference[i], n)
                let bounded = min(maxOutward, max(-maxInward, along))
                candidate += n * (bounded - along) * locks[i]
                let shift = candidate - reference[i]
                if simd_length(shift) > maxShift { candidate = reference[i] + simd_normalize(shift) * maxShift }
                next[i] = candidate
            }
            positions = next
        }

        // 5. Volume match: offset free vertices along their normals.
        for _ in 0..<8 {
            let volume = signedVolume(positions, triangles)
            var normals = [SIMD3<Double>](repeating: .zero, count: positions.count)
            var area = 0.0
            for t in triangles {
                let a = positions[Int(t.x)], b = positions[Int(t.y)], c = positions[Int(t.z)]
                let n = simd_cross(b - a, c - a)
                area += simd_length(n) / 2
                normals[Int(t.x)] += n; normals[Int(t.y)] += n; normals[Int(t.z)] += n
            }
            guard area > 0 else { break }
            let offset = (voxelVolume - volume) / area
            guard abs(voxelVolume - volume) > 1e-4 * voxelVolume else { break }
            for i in positions.indices {
                let length = simd_length(normals[i])
                guard length > 0 else { continue }
                positions[i] += normals[i] / length * offset * locks[i]
            }
        }

        let surfaceVolume = signedVolume(positions, triangles)
        var vertices: [Float] = []
        vertices.reserveCapacity(positions.count * 3)
        var lo = positions[0], hi = positions[0]
        for p in positions {
            vertices += [Float(p.x), Float(p.y), Float(p.z)]
            lo = simd_min(lo, p); hi = simd_max(hi, p)
        }
        let mesh = STLMesh(
            boundingBox: STLBoundingBox(minX: lo.x, maxX: hi.x, minY: lo.y, maxY: hi.y, minZ: lo.z, maxZ: hi.z),
            vertices: vertices,
            indices: triangles.flatMap { [UInt32($0.x), UInt32($0.y), UInt32($0.z)] }
        )
        return Result(mesh: mesh, voxelVolume: voxelVolume, surfaceVolume: surfaceVolume)
    }

    static func vertexNormals(_ positions: [SIMD3<Double>], _ triangles: [SIMD3<Int32>]) -> [SIMD3<Double>] {
        var normals = [SIMD3<Double>](repeating: .zero, count: positions.count)
        for t in triangles {
            let a = positions[Int(t.x)], b = positions[Int(t.y)], c = positions[Int(t.z)]
            let n = simd_cross(b - a, c - a)
            normals[Int(t.x)] += n; normals[Int(t.y)] += n; normals[Int(t.z)] += n
        }
        return normals.map { simd_length($0) > 0 ? simd_normalize($0) : .zero }
    }

    static func signedVolume(_ positions: [SIMD3<Double>], _ triangles: [SIMD3<Int32>]) -> Double {
        triangles.reduce(0) { sum, t in
            sum + simd_dot(positions[Int(t.x)], simd_cross(positions[Int(t.y)], positions[Int(t.z)])) / 6
        }
    }
}
