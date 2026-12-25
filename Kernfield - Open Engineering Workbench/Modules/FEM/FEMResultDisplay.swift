//
//  FEMResultDisplay.swift
//  Kernfield - Open Engineering Workbench
//
//  What the FEM viewer draws: the results on the surface of the real part instead
//  of the voxel steps, and a movable section plane with the values inside.
//  Display only: the solver values and all numbers in the tables stay untouched.
//

import Foundation
import simd

struct FEMSectionPlane: Equatable, Sendable {
    enum Axis: Int, CaseIterable, Identifiable, Sendable {
        case x, y, z
        var id: Int { rawValue }
        var title: String { ["X", "Y", "Z"][rawValue] }
    }

    var isOn = false
    var axis: Axis = .x
    /// Position between the two ends of the part, 0…1.
    var fraction: Double = 0.5
    /// Shows the other half.
    var isFlipped = false
}

/// Finds the nodes around a point in a regular voxel mesh.
struct FEMVoxelSampler: Sendable {
    struct Weights: Sendable {
        var nodes = SIMD8<Int32>(repeating: 0)
        var values = SIMD8<Float>(repeating: 0)
    }

    let low: SIMD3<Float>
    let high: SIMD3<Float>
    let cell: SIMD3<Float>
    private let dims: SIMD3<Int>
    private let table: [Int32]

    /// nil when the mesh is not a regular grid of axis-aligned boxes.
    init?(positions: [SIMD3<Float>], elements: [[Int32]]) {
        guard let first = elements.first, first.count == 8 || first.count == 20 else { return nil }
        let size = abs(positions[Int(first[6])] - positions[Int(first[0])])
        guard size.min() > 0 else { return nil }
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for element in elements {
            guard element.count == first.count else { return nil }
            for corner in element.prefix(8) {
                low = simd_min(low, positions[Int(corner)])
                high = simd_max(high, positions[Int(corner)])
            }
        }
        let steps = ((high - low) / size).rounded(.toNearestOrAwayFromZero)
        guard steps.max() < 4000 else { return nil }
        let dims = SIMD3(Int(steps.x) + 1, Int(steps.y) + 1, Int(steps.z) + 1)
        guard dims.x * dims.y * dims.z <= 80_000_000 else { return nil }
        var table = [Int32](repeating: -1, count: dims.x * dims.y * dims.z)
        for element in elements {
            for corner in element.prefix(8) {
                let grid = (positions[Int(corner)] - low) / size
                let cell = grid.rounded(.toNearestOrAwayFromZero)
                guard abs(grid - cell).max() < 0.1 else { return nil }
                table[Int(cell.x) + dims.x * (Int(cell.y) + dims.y * Int(cell.z))] = corner
            }
        }
        self.low = low
        self.high = high
        self.cell = size
        self.dims = dims
        self.table = table
    }

    private func node(_ x: Int, _ y: Int, _ z: Int) -> Int32 {
        guard x >= 0, y >= 0, z >= 0, x < dims.x, y < dims.y, z < dims.z else { return -1 }
        return table[x + dims.x * (y + dims.y * z)]
    }

    /// Interpolates between the nodes of the cell; beside the mesh the nearest node
    /// within `reach` cells counts. nil when there is no material nearby.
    func weights(at point: SIMD3<Float>, reach: Int) -> Weights? {
        let grid = (point - low) / cell
        guard grid.x.isFinite, grid.y.isFinite, grid.z.isFinite, abs(grid).max() < 1e6 else { return nil }
        let base = grid.rounded(.down)
        let t = grid - base
        let x = Int(base.x), y = Int(base.y), z = Int(base.z)
        var result = Weights()
        var sum: Float = 0
        for corner in 0..<8 {
            let i = corner & 1, j = (corner >> 1) & 1, k = corner >> 2
            let found = node(x + i, y + j, z + k)
            guard found >= 0 else { continue }
            let wx = i == 1 ? t.x : 1 - t.x
            let wy = j == 1 ? t.y : 1 - t.y
            let wz = k == 1 ? t.z : 1 - t.z
            let weight = wx * wy * wz
            result.nodes[corner] = found
            result.values[corner] = weight
            sum += weight
        }
        if sum > 0.02 {
            result.values /= sum
            return result
        }
        var nearest: Int32 = -1
        var best = Float.infinity
        for k in -reach...(reach + 1) {
            for j in -reach...(reach + 1) {
                for i in -reach...(reach + 1) {
                    let found = node(x + i, y + j, z + k)
                    guard found >= 0 else { continue }
                    let distance = simd_length_squared(SIMD3(Float(i), Float(j), Float(k)) - t)
                    if distance < best { best = distance; nearest = found }
                }
            }
        }
        guard nearest >= 0 else { return nil }
        result = Weights()
        result.nodes[0] = nearest
        result.values[0] = 1
        return result
    }
}

/// Prepared once per result; cutting it at another position is quick.
struct FEMResultDisplay: Sendable {
    /// All nodes of the solved mesh, also the inner ones.
    private let nodes: ResultsMeshData
    private let elements: [[Int32]]
    private let surface: ResultsMeshData
    private let sampler: FEMVoxelSampler?
    /// Triangles of the real part [m]; empty when the solved mesh is drawn itself.
    private let body: (vertices: [SIMD3<Float>], indices: [UInt32])
    private let low: SIMD3<Float>
    private let high: SIMD3<Float>

    let source: FEMPartSurface.Source

    var showsRealSurface: Bool { !body.indices.isEmpty }

    /// `part` is the geometry in millimetres the mesh was made from. It is used only
    /// for voxel meshes, and only where it lies on the mesh.
    init(nodes: ResultsMeshData, elements: [[Int32]], part: STLMesh?, source: FEMPartSurface.Source = .part, highIsSafe: Bool = false) {
        self.source = source
        self.nodes = nodes
        self.elements = elements
        var body: (vertices: [SIMD3<Float>], indices: [UInt32]) = ([], [])
        var surface: ResultsMeshData?
        var sampler: FEMVoxelSampler?
        if let part, let grid = FEMVoxelSampler(positions: nodes.vertices, elements: elements) {
            let welded = Self.welded(part)
            if Self.lies(welded.vertices, on: grid),
               var painted = Self.painted(welded, nodes: nodes, sampler: grid) {
                // Corners of single cells stick out of the smooth shape and carry no load.
                if source != .part { painted.scalars = Self.withoutHarmlessSpecks(painted, highIsSafe: highIsSafe) }
                body = welded
                surface = painted
                sampler = grid
            }
        }
        self.body = body
        self.sampler = sampler
        let shown = surface ?? nodes.withoutUnusedVertices()
        self.surface = shown
        (low, high) = shown.bounds
    }

    func mesh(section: FEMSectionPlane) -> ResultsMeshData {
        var result: ResultsMeshData
        if section.isOn, !surface.vertices.isEmpty {
            let plane = Plane(section: section, low: low, high: high)
            var builder = Builder(like: nodes)
            builder.addKeptSide(of: surface, plane: plane)
            if !addPartCap(plane, to: &builder) { addElementCap(plane, to: &builder) }
            result = builder.mesh
        } else {
            result = surface
        }
        result.framingBox = [low, high]
        return result
    }

    // MARK: Section

    private struct Plane {
        let axis: Int
        let offset: Float
        let sign: Float
        let tolerance: Float

        init(section: FEMSectionPlane, low: SIMD3<Float>, high: SIMD3<Float>) {
            axis = section.axis.rawValue
            let extent = high[axis] - low[axis]
            // Just inside the ends, so there is always something to see.
            let fraction = Float(min(0.999, max(0.001, section.fraction)))
            offset = low[axis] + extent * fraction
            sign = section.isFlipped ? -1 : 1
            tolerance = max((high - low).max() * 1e-6, 1e-12)
        }

        /// Negative on the side that stays. Never exactly 0: a mesh layer lying in
        /// the plane then belongs to one side and is not drawn twice.
        func distance(_ point: SIMD3<Float>) -> Float {
            let d = (point[axis] - offset) * sign
            return abs(d) < tolerance ? tolerance : d
        }
    }

    private struct Builder {
        var mesh: ResultsMeshData

        init(like source: ResultsMeshData) {
            mesh = source
            mesh.vertices = []
            mesh.displacements = []
            mesh.scalars = []
            mesh.indices = []
        }

        mutating func add(_ position: SIMD3<Float>, _ displacement: SIMD3<Float>, _ scalar: Float) -> UInt32 {
            mesh.vertices.append(position)
            mesh.displacements?.append(displacement)
            mesh.scalars.append(scalar)
            return UInt32(mesh.vertices.count - 1)
        }

        /// Point on the edge a–b where the distance is 0.
        mutating func add(between a: Int, _ b: Int, distances: (Float, Float), of source: ResultsMeshData) -> UInt32 {
            let t = distances.0 / (distances.0 - distances.1)
            let ua = source.displacements?[a] ?? .zero, ub = source.displacements?[b] ?? .zero
            return add(source.vertices[a] + (source.vertices[b] - source.vertices[a]) * t, ua + (ub - ua) * t,
                       source.scalars[a] + (source.scalars[b] - source.scalars[a]) * t)
        }

        mutating func addKeptSide(of source: ResultsMeshData, plane: Plane) {
            let distances = source.vertices.map(plane.distance)
            var kept = [UInt32](repeating: .max, count: source.vertices.count)
            var cuts: [UInt64: UInt32] = [:]
            var corner = 0
            while corner + 2 < source.indices.count {
                let triangle = [Int(source.indices[corner]), Int(source.indices[corner + 1]), Int(source.indices[corner + 2])]
                corner += 3
                let inside = triangle.filter { distances[$0] < 0 }.count
                guard inside > 0 else { continue }
                var polygon: [UInt32] = []
                for index in 0..<3 {
                    let a = triangle[index], b = triangle[(index + 1) % 3]
                    if distances[a] < 0 {
                        if kept[a] == .max { kept[a] = add(source.vertices[a], source.displacements?[a] ?? .zero, source.scalars[a]) }
                        polygon.append(kept[a])
                    }
                    if (distances[a] < 0) != (distances[b] < 0) {
                        let key = FEMResultDisplay.edgeKey(a, b)
                        if let known = cuts[key] {
                            polygon.append(known)
                        } else {
                            let new = add(between: a, b, distances: (distances[a], distances[b]), of: source)
                            cuts[key] = new
                            polygon.append(new)
                        }
                    }
                }
                mesh.indices += [polygon[0], polygon[1], polygon[2]]
                if polygon.count == 4 { mesh.indices += [polygon[0], polygon[2], polygon[3]] }
            }
        }

        /// Turned so that every face of the cut looks the same way.
        mutating func addFace(_ a: UInt32, _ b: UInt32, _ c: UInt32, plane: Plane) {
            let p = mesh.vertices[Int(a)]
            let normal = simd_cross(mesh.vertices[Int(b)] - p, mesh.vertices[Int(c)] - p)
            mesh.indices += normal[plane.axis] * plane.sign >= 0 ? [a, b, c] : [a, c, b]
        }
    }

    private static let hexahedron = [[0, 1, 2, 6], [0, 2, 3, 6], [0, 3, 7, 6], [0, 7, 4, 6], [0, 4, 5, 6], [0, 5, 1, 6]]
    private static let wedge = [[0, 1, 2, 5], [0, 1, 5, 4], [0, 4, 5, 3]]
    private static let tetrahedron = [[0, 1, 2, 3]]

    /// Cut through the solved elements.
    private func addElementCap(_ plane: Plane, to builder: inout Builder) {
        let distances = nodes.vertices.map(plane.distance)
        var cuts: [UInt64: UInt32] = [:]
        for element in elements {
            let corners: Int
            let parts: [[Int]]
            switch element.count {
            case 8, 20: (corners, parts) = (8, Self.hexahedron)
            case 6, 15: (corners, parts) = (6, Self.wedge)
            case 4, 10: (corners, parts) = (4, Self.tetrahedron)
            default: continue
            }
            var below = 0
            for corner in 0..<corners where distances[Int(element[corner])] < 0 { below += 1 }
            guard below > 0, below < corners else { continue }
            func cut(_ a: Int, _ b: Int) -> UInt32 {
                let key = Self.edgeKey(a, b)
                if let known = cuts[key] { return known }
                let new = builder.add(between: a, b, distances: (distances[a], distances[b]), of: nodes)
                cuts[key] = new
                return new
            }
            for part in parts {
                let ids = part.map { Int(element[$0]) }
                let inside = ids.filter { distances[$0] < 0 }, outside = ids.filter { distances[$0] >= 0 }
                switch (inside.count, outside.count) {
                case (1, 3):
                    builder.addFace(cut(inside[0], outside[0]), cut(inside[0], outside[1]), cut(inside[0], outside[2]), plane: plane)
                case (3, 1):
                    builder.addFace(cut(inside[0], outside[0]), cut(inside[1], outside[0]), cut(inside[2], outside[0]), plane: plane)
                case (2, 2):
                    let a = cut(inside[0], outside[0]), b = cut(inside[0], outside[1])
                    let c = cut(inside[1], outside[1]), d = cut(inside[1], outside[0])
                    builder.addFace(a, b, c, plane: plane)
                    builder.addFace(a, c, d, plane: plane)
                default: break
                }
            }
        }
    }

    /// Cut through the real part, with its smooth outline. False when the outline is
    /// not closed; the caller then cuts the elements.
    private func addPartCap(_ plane: Plane, to builder: inout Builder) -> Bool {
        guard let sampler, showsRealSurface else { return false }
        let u = (plane.axis + 1) % 3, v = (plane.axis + 2) % 3
        var segments: [(a: SIMD2<Float>, b: SIMD2<Float>)] = []
        for corner in stride(from: 0, to: body.indices.count - 2, by: 3) {
            let points = (0..<3).map { body.vertices[Int(body.indices[corner + $0])] }
            let d = points.map(plane.distance)
            var ends: [SIMD2<Float>] = []
            for index in 0..<3 where (d[index] < 0) != (d[(index + 1) % 3] < 0) {
                let p = points[index], q = points[(index + 1) % 3]
                let cut = p + (q - p) * (d[index] / (d[index] - d[(index + 1) % 3]))
                ends.append(SIMD2(cut[u], cut[v]))
            }
            if ends.count == 2, ends[0].y != ends[1].y { segments.append((ends[0], ends[1])) }
        }
        guard !segments.isEmpty else { return true }
        let bottom = segments.map { min($0.a.y, $0.b.y) }.min() ?? 0
        let top = segments.map { max($0.a.y, $0.b.y) }.max() ?? 0
        let count = min(1500, max(1, Int(((top - bottom) / sampler.cell[v]).rounded(.up))))
        let height = (top - bottom) / Float(count)
        guard height > 0 else { return true }
        var rows = [[Int]](repeating: [], count: count)
        for (index, segment) in segments.enumerated() {
            let first = Int((min(segment.a.y, segment.b.y) - bottom) / height)
            let last = Int((max(segment.a.y, segment.b.y) - bottom) / height)
            let from = min(count - 1, max(0, first)), to = min(count - 1, max(from, last))
            for row in from...to { rows[row].append(index) }
        }
        func crossings(_ row: Int, _ y: Float) -> [Float] {
            var result: [Float] = []
            for index in rows[row] {
                let s = segments[index]
                guard (s.a.y <= y) != (s.b.y <= y) else { continue }
                result.append(s.a.x + (s.b.x - s.a.x) * ((y - s.a.y) / (s.b.y - s.a.y)))
            }
            return result.sorted()
        }
        var openRows = 0
        func addStrip(_ row: Int, _ y0: Float, _ y1: Float, depth: Int) {
            let inset = (y1 - y0) * 1e-3
            var lower = crossings(row, y0 + inset), upper = crossings(row, y1 - inset)
            if lower.count != upper.count {
                if depth < 5 {
                    let middle = (y0 + y1) / 2
                    addStrip(row, y0, middle, depth: depth + 1)
                    addStrip(row, middle, y1, depth: depth + 1)
                    return
                }
                lower = crossings(row, (y0 + y1) / 2)
                upper = lower
            }
            if lower.count % 2 == 1 { openRows += 1; return }
            for pair in stride(from: 0, to: lower.count, by: 2) {
                addSpan(plane, sampler: sampler, u: u, v: v, lower: (lower[pair], lower[pair + 1], y0),
                        upper: (upper[pair], upper[pair + 1], y1), to: &builder)
            }
        }
        let start = builder.mesh
        for row in 0..<count {
            addStrip(row, bottom + Float(row) * height, bottom + Float(row + 1) * height, depth: 0)
        }
        if openRows * 50 > count {
            builder.mesh = start
            return false
        }
        return true
    }

    private func addSpan(_ plane: Plane, sampler: FEMVoxelSampler, u: Int, v: Int, lower: (Float, Float, Float),
                         upper: (Float, Float, Float), to builder: inout Builder) {
        let width = max(lower.1 - lower.0, upper.1 - upper.0)
        guard width > 0 else { return }
        let columns = max(1, Int((width / sampler.cell[u]).rounded(.up)))
        func vertex(_ line: (Float, Float, Float), _ column: Int) -> UInt32? {
            var point = SIMD3<Float>.zero
            point[plane.axis] = plane.offset
            point[u] = line.0 + (line.1 - line.0) * Float(column) / Float(columns)
            point[v] = line.2
            // Hollow regions of the solved mesh stay open.
            guard let weights = sampler.weights(at: point, reach: 1) else { return nil }
            let value = Self.value(weights, nodes: nodes)
            return builder.add(point, value.displacement, value.scalar)
        }
        var previous = (vertex(lower, 0), vertex(upper, 0))
        for column in 1...columns {
            let next = (vertex(lower, column), vertex(upper, column))
            if let a = previous.0, let b = next.0, let c = next.1, let d = previous.1 {
                builder.addFace(a, b, c, plane: plane)
                builder.addFace(a, c, d, plane: plane)
            }
            previous = next
        }
    }

    // MARK: Real surface

    /// Fills spots that look safer than everything around them. No value becomes safer.
    static func withoutHarmlessSpecks(_ mesh: ResultsMeshData, highIsSafe: Bool) -> [Float] {
        func spread(_ values: [Float], largest: Bool) -> [Float] {
            var out = values
            for corner in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
                let t = (Int(mesh.indices[corner]), Int(mesh.indices[corner + 1]), Int(mesh.indices[corner + 2]))
                let v = largest ? max(values[t.0], values[t.1], values[t.2]) : min(values[t.0], values[t.1], values[t.2])
                for i in [t.0, t.1, t.2] { out[i] = largest ? max(out[i], v) : min(out[i], v) }
            }
            return out
        }
        return spread(spread(mesh.scalars, largest: !highIsSafe), largest: highIsSafe)
    }

    private static func edgeKey(_ a: Int, _ b: Int) -> UInt64 { UInt64(min(a, b)) << 32 | UInt64(max(a, b)) }

    private static func value(_ weights: FEMVoxelSampler.Weights, nodes: ResultsMeshData) -> (displacement: SIMD3<Float>, scalar: Float) {
        var displacement = SIMD3<Float>.zero
        var scalar: Float = 0
        for index in 0..<8 where weights.values[index] > 0 {
            let node = Int(weights.nodes[index])
            scalar += nodes.scalars[node] * weights.values[index]
            if let u = nodes.displacements?[node] { displacement += u * weights.values[index] }
        }
        return (displacement, scalar)
    }

    /// Shared corners, in metres.
    static func welded(_ part: STLMesh) -> (vertices: [SIMD3<Float>], indices: [UInt32]) {
        var known: [SIMD3<Float>: UInt32] = [:]
        var vertices: [SIMD3<Float>] = []
        var indices: [UInt32] = []
        for corner in stride(from: 0, to: part.indices.count - 2, by: 3) {
            var triangle: [UInt32] = []
            for offset in 0..<3 {
                let at = 3 * Int(part.indices[corner + offset])
                let point = SIMD3(part.vertices[at], part.vertices[at + 1], part.vertices[at + 2]) / 1000
                if let index = known[point] {
                    triangle.append(index)
                } else {
                    let index = UInt32(vertices.count)
                    known[point] = index
                    vertices.append(point)
                    triangle.append(index)
                }
            }
            if triangle[0] != triangle[1], triangle[1] != triangle[2], triangle[0] != triangle[2] { indices += triangle }
        }
        return (vertices, indices)
    }

    /// A moved or replaced geometry file must not be painted with foreign results.
    private static func lies(_ vertices: [SIMD3<Float>], on grid: FEMVoxelSampler) -> Bool {
        guard var low = vertices.first else { return false }
        var high = low
        for vertex in vertices {
            low = simd_min(low, vertex)
            high = simd_max(high, vertex)
        }
        return (abs(low - grid.low) / grid.cell).max() < 1.6 && (abs(high - grid.high) / grid.cell).max() < 1.6
    }

    private static func painted(_ body: (vertices: [SIMD3<Float>], indices: [UInt32]), nodes: ResultsMeshData,
                                sampler: FEMVoxelSampler) -> ResultsMeshData? {
        guard let fine = weighted(body, sampler: sampler) else { return nil }
        var mesh = nodes
        mesh.vertices = fine.vertices
        mesh.indices = fine.indices
        let values = fine.weights.map { value($0, nodes: nodes) }
        mesh.scalars = values.map(\.scalar)
        mesh.displacements = nodes.displacements == nil ? nil : values.map(\.displacement)
        return mesh
    }

    /// The surface fine enough for the mesh, with the nodes each corner takes its values from.
    private static func weighted(_ body: (vertices: [SIMD3<Float>], indices: [UInt32]), sampler: FEMVoxelSampler)
        -> (vertices: [SIMD3<Float>], indices: [UInt32], weights: [FEMVoxelSampler.Weights])? {
        let fine = refined(body, edge: sampler.cell.max())
        var weights: [FEMVoxelSampler.Weights] = []
        weights.reserveCapacity(fine.vertices.count)
        // Printed parts lose a few thin edges of their design.
        var spare = fine.vertices.count / 100
        for vertex in fine.vertices {
            var found = sampler.weights(at: vertex, reach: 3)
            if found == nil, spare > 0 {
                spare -= 1
                found = sampler.weights(at: vertex, reach: 10)
            }
            guard let found else { return nil }
            weights.append(found)
        }
        return (fine.vertices, fine.indices, weights)
    }

    /// Surface of the real part for a voxel mesh, for painting any number of fields.
    /// Parts read from a print are stepped themselves; their smoothed shape is used.
    static func realSurface(part: STLMesh, positions: [SIMD3<Float>], elements: [[Int32]])
        -> (surface: FieldSurface, weights: [FEMVoxelSampler.Weights])? {
        guard let sampler = FEMVoxelSampler(positions: positions, elements: elements),
              let chosen = FEMPartSurface.choose(part: part, candidates: [], positions: positions, elements: elements) else { return nil }
        let body = welded(chosen.mesh)
        guard lies(body.vertices, on: sampler), let fine = weighted(body, sampler: sampler) else { return nil }
        return (FieldSurface(points: fine.vertices, indices: fine.indices), fine.weights)
    }

    /// Splits long edges, so large flat faces also carry the colours of the mesh.
    /// Both neighbours split a shared edge alike; no gaps appear.
    static func refined(_ body: (vertices: [SIMD3<Float>], indices: [UInt32]), edge: Float) -> (vertices: [SIMD3<Float>], indices: [UInt32]) {
        var vertices = body.vertices, indices = body.indices
        var area: Float = 0
        for corner in stride(from: 0, to: indices.count - 2, by: 3) {
            let a = vertices[Int(indices[corner])]
            area += simd_length(simd_cross(vertices[Int(indices[corner + 1])] - a, vertices[Int(indices[corner + 2])] - a)) / 2
        }
        // About 400,000 triangles at most for the refinement.
        let limit = max(edge * 1.5, sqrt(area / 100_000))
        for _ in 0..<14 {
            var middles: [UInt64: UInt32] = [:]
            var next: [UInt32] = []
            next.reserveCapacity(indices.count)
            func middle(_ a: UInt32, _ b: UInt32) -> UInt32? {
                let p = vertices[Int(a)], q = vertices[Int(b)]
                guard simd_distance(p, q) > limit else { return nil }
                let key = edgeKey(Int(a), Int(b))
                if let known = middles[key] { return known }
                vertices.append((p + q) / 2)
                middles[key] = UInt32(vertices.count - 1)
                return UInt32(vertices.count - 1)
            }
            for corner in stride(from: 0, to: indices.count - 2, by: 3) {
                var (a, b, c) = (indices[corner], indices[corner + 1], indices[corner + 2])
                var (ab, bc, ca) = (middle(a, b), middle(b, c), middle(c, a))
                // Turn the triangle until its split edges come first.
                var turns = 0
                while turns < 2, (ab == nil && (bc != nil || ca != nil)) || (ab != nil && bc == nil && ca != nil) {
                    (a, b, c) = (b, c, a)
                    (ab, bc, ca) = (bc, ca, ab)
                    turns += 1
                }
                if let ab, let bc, let ca {
                    next += [a, ab, ca, ab, b, bc, ca, bc, c, ab, bc, ca]
                } else if let ab, let bc {
                    next += [ab, b, bc, a, ab, bc, a, bc, c]
                } else if let ab {
                    next += [a, ab, c, ab, b, c]
                } else {
                    next += [a, b, c]
                }
            }
            indices = next
            if middles.isEmpty || indices.count > 6_000_000 { break }
        }
        return (vertices, indices)
    }
}
