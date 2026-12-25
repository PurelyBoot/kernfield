//
//  FEMPartSurface.swift
//  Kernfield - Open Engineering Workbench
//
//  Chooses the surface on which a voxel result is painted. A part read from a print
//  file brings only the steps of its cells along; its smooth shape is the design the
//  print was laid onto, at the size it was printed.
//

import Foundation
import simd

struct FEMPartSurface: Sendable {
    enum Source: Equatable, Sendable {
        /// Geometry the mesh was made from.
        case part
        /// Design behind a print; name of its geometry.
        case design(String)
        /// Smoothed steps, no exact shape.
        case smoothed
    }

    /// A design that may belong to the print. Without a scale it follows from the size.
    struct Candidate: Sendable {
        var name: String
        var path: String
        var scale: Double?
    }

    var mesh: STLMesh
    var source: Source

    /// nil keeps the solved mesh. `part` is in millimetres, `positions` in metres.
    static func choose(part: STLMesh?, candidates: [Candidate], positions: [SIMD3<Float>], elements: [[Int32]],
                       load: (String) -> STLMesh? = { try? STLAnalyzer().parseSTL(at: $0) }) -> FEMPartSurface? {
        guard let part, let grid = FEMVoxelSampler(positions: positions, elements: elements) else { return nil }
        guard isStepped(part, cell: grid.cell * 1000) else { return FEMPartSurface(mesh: part, source: .part) }
        let boundary = boundaryNodes(positions: positions, elements: elements)
        var best: (surface: FEMPartSurface, fit: Double)?
        for candidate in candidates {
            guard let raw = load(candidate.path), let scale = candidate.scale ?? scale(of: raw, on: grid) else { continue }
            let mesh = raw.scaled(by: scale)
            guard !isStepped(mesh, cell: grid.cell * 1000) else { continue }
            let fit = fit(of: mesh, boundary: boundary, grid: grid)
            guard fit >= 0.95 else { continue }
            let surface = FEMPartSurface(mesh: mesh, source: .design(candidate.name))
            // The design noted at the import needs no comparison with others.
            if candidate.scale != nil { return surface }
            if fit > best?.fit ?? 0 { best = (surface, fit) }
        }
        return best?.surface ?? smoothed(positions: positions, elements: elements, grid: grid)
    }

    /// Every face is a side of one cell: the surface shows the grid, not the part.
    static func isStepped(_ mesh: STLMesh, cell: SIMD3<Float>) -> Bool {
        guard mesh.triangleCount > 200 else { return false }
        let faces = SIMD3(cell.y * cell.z, cell.z * cell.x, cell.x * cell.y) / 2
        var steps = 0
        for triangle in 0..<mesh.triangleCount {
            let p = (0..<3).map { corner(mesh, 3 * triangle + $0) }
            let size = abs(simd_cross(p[1] - p[0], p[2] - p[0])) / 2
            for axis in 0..<3 where abs(size[axis] - faces[axis]) < 0.05 * faces[axis] && size.sum() - size[axis] < 0.02 * faces[axis] { steps += 1 }
        }
        return Double(steps) > 0.95 * Double(mesh.triangleCount)
    }

    private static func corner(_ mesh: STLMesh, _ index: Int) -> SIMD3<Float> {
        let at = 3 * Int(mesh.indices[index])
        return SIMD3(mesh.vertices[at], mesh.vertices[at + 1], mesh.vertices[at + 2])
    }

    /// Size of the print relative to a design, when all three directions agree.
    private static func scale(of mesh: STLMesh, on grid: FEMVoxelSampler) -> Double? {
        let b = mesh.boundingBox
        let size = SIMD3(b.maxX - b.minX, b.maxY - b.minY, b.maxZ - b.minZ)
        guard size.min() > 0 else { return nil }
        let solved = SIMD3<Double>(grid.high - grid.low) * 1000, cell = SIMD3<Double>(grid.cell) * 1000
        let axis = size.x >= size.y && size.x >= size.z ? 0 : (size.y >= size.z ? 1 : 2)
        var scale = solved[axis] / size[axis]
        // Slicers scale in whole percent; the grid ends on whole cells.
        let round = (scale * 100).rounded() / 100
        if round > 0, abs(round - scale) * size[axis] < cell[axis] { scale = round }
        return (abs(size * scale - solved) / cell).max() < 1.6 ? scale : nil
    }

    /// Corners on the outside of the solved mesh [m].
    private static func boundaryNodes(positions: [SIMD3<Float>], elements: [[Int32]]) -> [SIMD3<Float>] {
        var uses = [UInt8](repeating: 0, count: positions.count)
        for element in elements { for corner in element.prefix(8) { uses[Int(corner)] += 1 } }
        return positions.indices.filter { uses[$0] > 0 && uses[$0] < 8 }.map { positions[$0] }
    }

    /// Share of both surfaces that lies next to the other one; the smaller share counts.
    /// Two proposals with the same outer size but other struts are told apart by it.
    private static func fit(of mesh: STLMesh, boundary: [SIMD3<Float>], grid: FEMVoxelSampler) -> Double {
        let low = grid.low - grid.cell * 4
        let dims = SIMD3<Int>(((grid.high - grid.low) / grid.cell).rounded(.up)) &+ SIMD3(repeating: 9)
        func cell(_ p: SIMD3<Float>) -> SIMD3<Int>? {
            let at = ((p - low) / grid.cell).rounded(.down)
            guard at.min() >= 0, at.x < Float(dims.x), at.y < Float(dims.y), at.z < Float(dims.z) else { return nil }
            return SIMD3<Int>(at)
        }
        func marked(_ points: [SIMD3<Float>]) -> [Bool] {
            var set = [Bool](repeating: false, count: dims.x * dims.y * dims.z)
            for p in points { if let c = cell(p) { set[(c.z * dims.y + c.y) * dims.x + c.x] = true } }
            return set
        }
        func near(_ p: SIMD3<Float>, _ set: [Bool]) -> Bool {
            guard let c = cell(p) else { return false }
            for z in max(0, c.z - 1)...min(dims.z - 1, c.z + 1) {
                for y in max(0, c.y - 1)...min(dims.y - 1, c.y + 1) {
                    for x in max(0, c.x - 1)...min(dims.x - 1, c.x + 1) where set[(z * dims.y + y) * dims.x + x] { return true }
                }
            }
            return false
        }
        // Points spread over the faces, so large flat triangles count by their area.
        var points: [SIMD3<Float>] = []
        let edge = grid.cell.min()
        for triangle in 0..<mesh.triangleCount {
            let a = corner(mesh, 3 * triangle) / 1000, b = corner(mesh, 3 * triangle + 1) / 1000, c = corner(mesh, 3 * triangle + 2) / 1000
            let n = min(400, max(1, Int((max(simd_distance(a, b), simd_distance(b, c), simd_distance(c, a)) / edge).rounded(.up))))
            for i in 0..<n { for j in 0..<(n - i) {
                points.append(a + (b - a) * ((Float(i) + 1 / 3) / Float(n)) + (c - a) * ((Float(j) + 1 / 3) / Float(n)))
            } }
            if points.count > 20_000_000 { return 0 }
        }
        guard !points.isEmpty, !boundary.isEmpty else { return 0 }
        let steps = marked(boundary), faces = marked(points)
        return min(Double(points.filter { near($0, steps) }.count) / Double(points.count),
                   Double(boundary.filter { near($0, faces) }.count) / Double(boundary.count))
    }

    private static func smoothed(positions: [SIMD3<Float>], elements: [[Int32]], grid: FEMVoxelSampler) -> FEMPartSurface? {
        let n = SIMD3<Int>(((grid.high - grid.low) / grid.cell).rounded(.toNearestOrAwayFromZero))
        let low = SIMD3<Double>(grid.low) * 1000, cell = SIMD3<Double>(grid.high - grid.low) * 1000 / SIMD3<Double>(n)
        var solid = VoxelSolid(nx: n.x, ny: n.y, nz: n.z, minX: low.x, minY: low.y, minZ: low.z, dx: cell.x, dy: cell.y, dz: cell.z,
                               solid: [Bool](repeating: false, count: n.x * n.y * n.z))
        for element in elements {
            let center = (positions[Int(element[0])] + positions[Int(element[6])]) / 2
            let at = simd_clamp(SIMD3<Int>(((center - grid.low) / grid.cell).rounded(.down)), .zero, n &- 1)
            solid.solid[solid.index(at.x, at.y, at.z)] = true
        }
        guard let surface = try? TopologySmoothSurface.build(from: solid, original: solid, smoothing: .strong) else { return nil }
        return FEMPartSurface(mesh: surface.mesh, source: .smoothed)
    }
}
