//
//  STLMeshPrep.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum STLMeshPrepError: LocalizedError {
    case emptyAfterHeal
    case emptyVoxelization

    var errorDescription: String? {
        switch self {
        case .emptyAfterHeal:
            return L("STL had no usable triangles after removing degenerates.")
        case .emptyVoxelization:
            return L("Voxelization produced an empty solid — check the STL.")
        }
    }
}

/// Separates surface shells whose triangles share no vertex. STL repeats vertex
/// coordinates per facet, so connectivity must use positions rather than indices.
enum STLObjectSeparator {
    private struct VertexKey: Hashable {
        let x: UInt32, y: UInt32, z: UInt32

        init(_ x: Float, _ y: Float, _ z: Float) {
            self.x = x == 0 ? 0 : x.bitPattern
            self.y = y == 0 ? 0 : y.bitPattern
            self.z = z == 0 ? 0 : z.bitPattern
        }
    }

    static func separate(_ mesh: STLMesh) -> [STLMesh] {
        let count = mesh.triangleCount
        guard count > 1 else { return [mesh] }
        var parents = Array(0..<count)
        var firstTriangleAtVertex: [VertexKey: Int] = [:]

        func root(_ triangle: Int) -> Int {
            var current = triangle
            while parents[current] != current {
                parents[current] = parents[parents[current]]
                current = parents[current]
            }
            return current
        }

        for triangle in 0..<count {
            for corner in 0..<3 {
                let vertexIndex = Int(mesh.indices[triangle * 3 + corner]) * 3
                let key = VertexKey(
                    mesh.vertices[vertexIndex], mesh.vertices[vertexIndex + 1], mesh.vertices[vertexIndex + 2]
                )
                if let prior = firstTriangleAtVertex[key] {
                    parents[root(triangle)] = root(prior)
                } else {
                    firstTriangleAtVertex[key] = triangle
                }
            }
        }

        var groups: [Int: [Int]] = [:]
        for triangle in 0..<count { groups[root(triangle), default: []].append(triangle) }
        guard groups.count > 1 else { return [mesh] }

        return groups.values.sorted { $0[0] < $1[0] }.map { triangles in
            var vertices: [Float] = []
            var indices: [UInt32] = []
            vertices.reserveCapacity(triangles.count * 9)
            indices.reserveCapacity(triangles.count * 3)
            var minX = Double.infinity, minY = Double.infinity, minZ = Double.infinity
            var maxX = -Double.infinity, maxY = -Double.infinity, maxZ = -Double.infinity
            for triangle in triangles {
                for corner in 0..<3 {
                    let offset = Int(mesh.indices[triangle * 3 + corner]) * 3
                    let x = mesh.vertices[offset], y = mesh.vertices[offset + 1], z = mesh.vertices[offset + 2]
                    vertices.append(contentsOf: [x, y, z])
                    indices.append(UInt32(indices.count))
                    minX = min(minX, Double(x)); minY = min(minY, Double(y)); minZ = min(minZ, Double(z))
                    maxX = max(maxX, Double(x)); maxY = max(maxY, Double(y)); maxZ = max(maxZ, Double(z))
                }
            }
            return STLMesh(
                boundingBox: .init(minX: minX, maxX: maxX, minY: minY, maxY: maxY, minZ: minZ, maxZ: maxZ),
                vertices: vertices,
                indices: indices
            )
        }
    }
}

/// Axis-aligned voxel solid (millimetres) used for shell STL + direct tet meshing.
struct VoxelSolid: Equatable, Sendable, Codable {
    var nx: Int
    var ny: Int
    var nz: Int
    /// Origin of cell (0,0,0) corner in millimetres.
    var minX: Double
    var minY: Double
    var minZ: Double
    var dx: Double
    var dy: Double
    var dz: Double
    /// Occupancy in z-major layout: `(z * ny + y) * nx + x`.
    var solid: [Bool]
    /// Material of a part read from a print file; nil = solid everywhere.
    var printed: PrintedFill? = nil

    enum CodingKeys: String, CodingKey {
        case nx, ny, nz, minX, minY, minZ, dx, dy, dz, solidBitsBase64, printed
    }

    init(
        nx: Int, ny: Int, nz: Int,
        minX: Double, minY: Double, minZ: Double,
        dx: Double, dy: Double, dz: Double,
        solid: [Bool]
    ) {
        self.nx = nx; self.ny = ny; self.nz = nz
        self.minX = minX; self.minY = minY; self.minZ = minZ
        self.dx = dx; self.dy = dy; self.dz = dz
        self.solid = solid
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nx = try c.decode(Int.self, forKey: .nx)
        ny = try c.decode(Int.self, forKey: .ny)
        nz = try c.decode(Int.self, forKey: .nz)
        minX = try c.decode(Double.self, forKey: .minX)
        minY = try c.decode(Double.self, forKey: .minY)
        minZ = try c.decode(Double.self, forKey: .minZ)
        dx = try c.decode(Double.self, forKey: .dx)
        dy = try c.decode(Double.self, forKey: .dy)
        dz = try c.decode(Double.self, forKey: .dz)
        let b64 = try c.decode(String.self, forKey: .solidBitsBase64)
        guard let packed = Data(base64Encoded: b64) else {
            throw DecodingError.dataCorruptedError(forKey: .solidBitsBase64, in: c, debugDescription: "Invalid base64")
        }
        let count = nx * ny * nz
        var bits = [Bool](repeating: false, count: count)
        for i in 0..<count {
            let byte = packed[i / 8]
            bits[i] = ((byte >> (i % 8)) & 1) == 1
        }
        solid = bits
        printed = try c.decodeIfPresent(PrintedFill.self, forKey: .printed)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(nx, forKey: .nx)
        try c.encode(ny, forKey: .ny)
        try c.encode(nz, forKey: .nz)
        try c.encode(minX, forKey: .minX)
        try c.encode(minY, forKey: .minY)
        try c.encode(minZ, forKey: .minZ)
        try c.encode(dx, forKey: .dx)
        try c.encode(dy, forKey: .dy)
        try c.encode(dz, forKey: .dz)
        var packed = Data(count: (solid.count + 7) / 8)
        for (i, flag) in solid.enumerated() where flag {
            packed[i / 8] |= (1 << (i % 8))
        }
        try c.encode(packed.base64EncodedString(), forKey: .solidBitsBase64)
        try c.encodeIfPresent(printed, forKey: .printed)
    }

    func index(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * ny + y) * nx + x }

    var solidCellCount: Int { solid.reduce(0) { $0 + ($1 ? 1 : 0) } }

    /// Largest axis cell size after grid capping (what the user actually gets).
    var effectiveCellMillimetres: Double { max(dx, dy, dz) }

    /// Number of 6-connected solid islands (ignores tiny noise below `minCells`).
    func connectedComponentCount(minCells: Int = 8) -> Int {
        let n = solid.count
        var seen = [Bool](repeating: false, count: n)
        var count = 0
        for seed in 0..<n where solid[seed] && !seen[seed] {
            var stack = [seed]
            var size = 0
            seen[seed] = true
            while let i = stack.popLast() {
                size += 1
                let x = i % nx
                let y = (i / nx) % ny
                let z = i / (nx * ny)
                let neigh = [(x - 1, y, z), (x + 1, y, z), (x, y - 1, z), (x, y + 1, z), (x, y, z - 1), (x, y, z + 1)]
                for (xx, yy, zz) in neigh {
                    guard xx >= 0, yy >= 0, zz >= 0, xx < nx, yy < ny, zz < nz else { continue }
                    let ni = index(xx, yy, zz)
                    guard solid[ni], !seen[ni] else { continue }
                    seen[ni] = true
                    stack.append(ni)
                }
            }
            if size >= minCells { count += 1 }
        }
        return count
    }

    /// Drop floating islands — keep only the largest 6-connected solid component.
    func keepingLargestConnectedComponent() -> VoxelSolid {
        droppingTinyComponents(relativeToLargest: 1.0)
    }

    /// Drop components smaller than `fraction` of the largest (e.g. 0.02 = keep ≥2%).
    func droppingTinyComponents(relativeToLargest fraction: Double) -> VoxelSolid {
        let n = solid.count
        var seen = [Bool](repeating: false, count: n)
        var components: [[Int]] = []
        func neighbors(_ i: Int) -> [Int] {
            let x = i % nx
            let y = (i / nx) % ny
            let z = i / (nx * ny)
            var out: [Int] = []
            if x > 0 { out.append(index(x - 1, y, z)) }
            if x + 1 < nx { out.append(index(x + 1, y, z)) }
            if y > 0 { out.append(index(x, y - 1, z)) }
            if y + 1 < ny { out.append(index(x, y + 1, z)) }
            if z > 0 { out.append(index(x, y, z - 1)) }
            if z + 1 < nz { out.append(index(x, y, z + 1)) }
            return out
        }
        for start in 0..<n where solid[start] && !seen[start] {
            var stack = [start]
            var component: [Int] = []
            seen[start] = true
            while let i = stack.popLast() {
                component.append(i)
                for j in neighbors(i) where solid[j] && !seen[j] {
                    seen[j] = true
                    stack.append(j)
                }
            }
            components.append(component)
        }
        guard let largest = components.map(\.count).max(), largest > 0 else { return self }
        let minKeep = max(1, Int((Double(largest) * min(max(fraction, 0), 1)).rounded()))
        var kept = [Bool](repeating: false, count: n)
        for component in components where component.count >= minKeep {
            for i in component { kept[i] = true }
        }
        var copy = self
        copy.solid = kept
        return copy
    }
}

struct MeshPrepResult: Equatable, Sendable {
    var triangleCount: Int
    var usedVoxelization: Bool
    var voxelSolid: VoxelSolid?
}

/// Prep print/CAD STLs for FEM. gmsh's CreateGeometry remeshing often hangs on
/// thin CAD (cranes, lattices) and dense organic STLs ("Partitioning face" loops).
/// For CalculiX we therefore voxelize at the FEM element size and hex-mesh locally
/// (no gmsh Surface Loop). Pass `denseTriangleThreshold: 0` to always voxelize.
enum STLMeshPrep {
    static let minCellMillimetres = 0.15
    /// Higher budget so toy-scale CAD (~0.5–1 m) can keep ~2 mm cells without forced coarsening.
    static let maxCellsPerAxisDefault = 360
    /// FEM grids: a slender part (a 150 mm shaft at 0.25 mm needs ~600 cells
    /// along its axis) must not be coarsened by the per-axis cap; the total
    /// grid budget below bounds memory and run time instead.
    static let femMaxCellsPerAxis = 1_200
    /// Total grid cells (solid and empty) of an FEM voxel grid, ~3 bytes each.
    static let femMaxGridCells = 40_000_000

    /// When `triangleCount >= denseTriangleThreshold`, voxelize; use `0` to always voxelize.
    @discardableResult
    static func writeMeshReadyBinarySTL(
        from sourceURL: URL,
        to destinationURL: URL,
        targetEdgeMillimetres: Double,
        denseTriangleThreshold: Int = 25_000,
        maxCellsPerAxis: Int = maxCellsPerAxisDefault,
        maxGridCells: Int? = nil
    ) throws -> MeshPrepResult {
        let mesh = try STLAnalyzer().parseSTL(at: sourceURL.path)
        let healed = stripDegenerateTriangles(mesh)
        guard healed.triangleCount > 0 else { throw STLMeshPrepError.emptyAfterHeal }

        if healed.triangleCount >= denseTriangleThreshold {
            // Honor fine element sizes; only clamp absurdly small values.
            let solid = try voxelize(
                mesh: healed,
                cellSizeMillimetres: max(targetEdgeMillimetres, minCellMillimetres),
                maxCellsPerAxis: maxCellsPerAxis,
                maxGridCells: maxGridCells
            )
            let count = try writeVoxelShellBinarySTL(solid: solid, sourceBounds: healed.boundingBox, to: destinationURL)
            return MeshPrepResult(triangleCount: count, usedVoxelization: true, voxelSolid: solid)
        }

        try writeBinarySTL(mesh: healed, to: destinationURL)
        return MeshPrepResult(triangleCount: healed.triangleCount, usedVoxelization: false, voxelSolid: nil)
    }

    /// Axis-aligned voxel occupancy with interior fill.
    static func voxelize(
        mesh: STLMesh,
        cellSizeMillimetres: Double,
        maxCellsPerAxis: Int = maxCellsPerAxisDefault,
        maxGridCells: Int? = nil
    ) throws -> VoxelSolid {
        let grid = gridLayout(boundingBox: mesh.boundingBox, requestedMillimetres: cellSizeMillimetres,
                              maxCellsPerAxis: maxCellsPerAxis, maxGridCells: maxGridCells)
        let nx = grid.counts.x, ny = grid.counts.y, nz = grid.counts.z
        let minX = grid.minimum.x, minY = grid.minimum.y, minZ = grid.minimum.z
        let dx = grid.cell.x, dy = grid.cell.y, dz = grid.cell.z
        let step = 0.45 * min(dx, dy, dz)

        var solid = [Bool](repeating: false, count: nx * ny * nz)
        func index(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * ny + y) * nx + x }

        func stamp(_ px: Double, _ py: Double, _ pz: Double) {
            let ix = min(nx - 1, max(0, Int(floor((px - minX) / dx))))
            let iy = min(ny - 1, max(0, Int(floor((py - minY) / dy))))
            let iz = min(nz - 1, max(0, Int(floor((pz - minZ) / dz))))
            solid[index(ix, iy, iz)] = true
        }

        func stampEdge(
            _ a: (Float, Float, Float),
            _ b: (Float, Float, Float)
        ) {
            let ax = Double(a.0), ay = Double(a.1), az = Double(a.2)
            let bx = Double(b.0), by = Double(b.1), bz = Double(b.2)
            let len = hypot(hypot(bx - ax, by - ay), bz - az)
            let n = max(1, Int(ceil(len / step)))
            for i in 0...n {
                let t = Double(i) / Double(n)
                stamp(ax + (bx - ax) * t, ay + (by - ay) * t, az + (bz - az) * t)
            }
        }

        /// Dense face fill so large CAD triangles leave a continuous shell (not 7 dots).
        func stampTriangle(
            _ a: (Float, Float, Float),
            _ b: (Float, Float, Float),
            _ c: (Float, Float, Float)
        ) {
            stampEdge(a, b)
            stampEdge(b, c)
            stampEdge(c, a)

            let ax = Double(a.0), ay = Double(a.1), az = Double(a.2)
            let bx = Double(b.0), by = Double(b.1), bz = Double(b.2)
            let cx = Double(c.0), cy = Double(c.1), cz = Double(c.2)
            let ab = hypot(hypot(bx - ax, by - ay), bz - az)
            let ac = hypot(hypot(cx - ax, cy - ay), cz - az)
            let bc = hypot(hypot(cx - bx, cy - by), cz - bz)
            let longest = max(ab, max(ac, bc))
            let divisions = max(1, Int(ceil(longest / step)))
            for i in 0...divisions {
                for j in 0...(divisions - i) {
                    let u = Double(i) / Double(divisions)
                    let v = Double(j) / Double(divisions)
                    let px = ax + (bx - ax) * u + (cx - ax) * v
                    let py = ay + (by - ay) * u + (cy - ay) * v
                    let pz = az + (bz - az) * u + (cz - az) * v
                    stamp(px, py, pz)
                }
            }
        }

        let triCount = mesh.triangleCount
        for t in 0..<triCount {
            let i0 = Int(mesh.indices[t * 3])
            let i1 = Int(mesh.indices[t * 3 + 1])
            let i2 = Int(mesh.indices[t * 3 + 2])
            stampTriangle(vertex(mesh, i0), vertex(mesh, i1), vertex(mesh, i2))
        }
        let stamped = solid

        // Dilate only to seal residual pinholes. Erode severs 1-voxel CAD bridges
        // (crane mast/jib junctions) and must not run on thin solids.
        let minAxis = min(nx, ny, nz)
        if minAxis >= 3 {
            let dilateRadius = min(2, max(1, (minAxis - 1) / 4))
            solid = dilateOccupancy(solid, nx: nx, ny: ny, nz: nz, radius: dilateRadius)
        }

        // Flood-fill exterior from boundary, then fill interior cavities as solid.
        var exterior = [Bool](repeating: false, count: solid.count)
        var queue: [(Int, Int, Int)] = []
        func enqueue(_ x: Int, _ y: Int, _ z: Int) {
            guard x >= 0, y >= 0, z >= 0, x < nx, y < ny, z < nz else { return }
            let i = index(x, y, z)
            if solid[i] || exterior[i] { return }
            exterior[i] = true
            queue.append((x, y, z))
        }
        for x in 0..<nx {
            for y in 0..<ny {
                enqueue(x, y, 0); enqueue(x, y, nz - 1)
            }
        }
        for x in 0..<nx {
            for z in 0..<nz {
                enqueue(x, 0, z); enqueue(x, ny - 1, z)
            }
        }
        for y in 0..<ny {
            for z in 0..<nz {
                enqueue(0, y, z); enqueue(nx - 1, y, z)
            }
        }
        var q = 0
        while q < queue.count {
            let (x, y, z) = queue[q]; q += 1
            enqueue(x - 1, y, z); enqueue(x + 1, y, z)
            enqueue(x, y - 1, z); enqueue(x, y + 1, z)
            enqueue(x, y, z - 1); enqueue(x, y, z + 1)
        }
        for i in 0..<solid.count where !exterior[i] {
            solid[i] = true
        }
        solid = classifyByCellCentre(
            mesh: mesh, enclosed: solid, stamped: stamped,
            counts: grid.counts, minimum: grid.minimum, cell: grid.cell
        )

        guard solid.contains(true) else { throw STLMeshPrepError.emptyVoxelization }

        // Drop only tiny noise islands — keep secondary parts of multi-body CAD.
        return VoxelSolid(
            nx: nx, ny: ny, nz: nz,
            minX: minX, minY: minY, minZ: minZ,
            dx: dx, dy: dy, dz: dz,
            solid: solid
        ).droppingTinyComponents(relativeToLargest: 0.002)
    }

    /// Morphological dilate (Chebyshev) to seal gaps in a triangle shell.
    private static func dilateOccupancy(
        _ solid: [Bool],
        nx: Int,
        ny: Int,
        nz: Int,
        radius: Int
    ) -> [Bool] {
        guard radius > 0 else { return solid }
        var out = solid
        func index(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * ny + y) * nx + x }
        for z in 0..<nz {
            for y in 0..<ny {
                for x in 0..<nx where solid[index(x, y, z)] {
                    for dk in -radius...radius {
                        for dj in -radius...radius {
                            for di in -radius...radius {
                                let xx = x + di, yy = y + dj, zz = z + dk
                                guard xx >= 0, yy >= 0, zz >= 0, xx < nx, yy < ny, zz < nz else { continue }
                                out[index(xx, yy, zz)] = true
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    /// Morphological erode (Chebyshev) — pair with dilate for closing.
    private static func erodeOccupancy(
        _ solid: [Bool],
        nx: Int,
        ny: Int,
        nz: Int,
        radius: Int
    ) -> [Bool] {
        guard radius > 0 else { return solid }
        var out = solid
        func index(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * ny + y) * nx + x }
        for z in 0..<nz {
            for y in 0..<ny {
                for x in 0..<nx where solid[index(x, y, z)] {
                    var keep = true
                    outer: for dk in -radius...radius {
                        for dj in -radius...radius {
                            for di in -radius...radius {
                                let xx = x + di, yy = y + dj, zz = z + dk
                                if xx < 0 || yy < 0 || zz < 0 || xx >= nx || yy >= ny || zz >= nz
                                    || !solid[index(xx, yy, zz)] {
                                    keep = false
                                    break outer
                                }
                            }
                        }
                    }
                    if !keep { out[index(x, y, z)] = false }
                }
            }
        }
        return out
    }

    /// Outer quad shell as triangles (watertight) from a filled voxel solid.
    @discardableResult
    static func writeVoxelShellBinarySTL(
        solid: VoxelSolid,
        sourceBounds: STLBoundingBox,
        to destinationURL: URL
    ) throws -> Int {
        let nx = solid.nx, ny = solid.ny, nz = solid.nz
        let minX = solid.minX, minY = solid.minY, minZ = solid.minZ
        let dx = solid.dx, dy = solid.dy, dz = solid.dz

        var triangles: [((Float, Float, Float), (Float, Float, Float), (Float, Float, Float))] = []
        func emitFace(
            _ p0: (Float, Float, Float),
            _ p1: (Float, Float, Float),
            _ p2: (Float, Float, Float),
            _ p3: (Float, Float, Float)
        ) {
            triangles.append((p0, p1, p2))
            triangles.append((p0, p2, p3))
        }

        for z in 0..<nz {
            for y in 0..<ny {
                for x in 0..<nx {
                    guard solid.solid[solid.index(x, y, z)] else { continue }
                    let x0 = Float(minX + Double(x) * dx)
                    let y0 = Float(minY + Double(y) * dy)
                    let z0 = Float(minZ + Double(z) * dz)
                    let x1 = Float(minX + Double(x + 1) * dx)
                    let y1 = Float(minY + Double(y + 1) * dy)
                    let z1 = Float(minZ + Double(z + 1) * dz)

                    func empty(_ xx: Int, _ yy: Int, _ zz: Int) -> Bool {
                        guard xx >= 0, yy >= 0, zz >= 0, xx < nx, yy < ny, zz < nz else { return true }
                        return !solid.solid[solid.index(xx, yy, zz)]
                    }

                    if empty(x - 1, y, z) {
                        emitFace((x0, y0, z0), (x0, y1, z0), (x0, y1, z1), (x0, y0, z1))
                    }
                    if empty(x + 1, y, z) {
                        emitFace((x1, y0, z0), (x1, y0, z1), (x1, y1, z1), (x1, y1, z0))
                    }
                    if empty(x, y - 1, z) {
                        emitFace((x0, y0, z0), (x0, y0, z1), (x1, y0, z1), (x1, y0, z0))
                    }
                    if empty(x, y + 1, z) {
                        emitFace((x0, y1, z0), (x1, y1, z0), (x1, y1, z1), (x0, y1, z1))
                    }
                    if empty(x, y, z - 1) {
                        emitFace((x0, y0, z0), (x1, y0, z0), (x1, y1, z0), (x0, y1, z0))
                    }
                    if empty(x, y, z + 1) {
                        emitFace((x0, y0, z1), (x0, y1, z1), (x1, y1, z1), (x1, y0, z1))
                    }
                }
            }
        }

        guard !triangles.isEmpty else { throw STLMeshPrepError.emptyVoxelization }

        var vertices: [Float] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity(triangles.count * 9)
        indices.reserveCapacity(triangles.count * 3)
        for tri in triangles {
            let base = UInt32(vertices.count / 3)
            vertices.append(contentsOf: [tri.0.0, tri.0.1, tri.0.2, tri.1.0, tri.1.1, tri.1.2, tri.2.0, tri.2.1, tri.2.2])
            indices.append(contentsOf: [base, base + 1, base + 2])
        }

        let out = STLMesh(boundingBox: sourceBounds, vertices: vertices, indices: indices)
        try writeBinarySTL(mesh: out, to: destinationURL)
        return out.triangleCount
    }

    /// Convenience: voxelize then write shell STL.
    @discardableResult
    static func writeVoxelShellBinarySTL(
        mesh: STLMesh,
        to destinationURL: URL,
        cellSizeMillimetres: Double,
        maxCellsPerAxis: Int = maxCellsPerAxisDefault
    ) throws -> Int {
        let solid = try voxelize(
            mesh: mesh,
            cellSizeMillimetres: cellSizeMillimetres,
            maxCellsPerAxis: maxCellsPerAxis
        )
        return try writeVoxelShellBinarySTL(solid: solid, sourceBounds: mesh.boundingBox, to: destinationURL)
    }

    /// Effective cell size after the per-axis and total caps (matches `voxelize`).
    static func effectiveCellMillimetres(
        boundingBox: STLBoundingBox,
        requestedMillimetres: Double,
        maxCellsPerAxis: Int = maxCellsPerAxisDefault,
        maxGridCells: Int? = nil
    ) -> Double {
        let cell = gridLayout(boundingBox: boundingBox, requestedMillimetres: requestedMillimetres,
                              maxCellsPerAxis: maxCellsPerAxis, maxGridCells: maxGridCells).cell
        return max(cell.x, cell.y, cell.z)
    }

    struct GridLayout: Equatable {
        var counts: SIMD3<Int>
        var minimum: SIMD3<Double>
        var cell: SIMD3<Double>
    }

    /// Cell faces coincide with the bounding box (one padding cell on each side),
    /// so axis-aligned faces of the part land on cell boundaries and cell centres
    /// never lie on such a face.
    static func gridLayout(
        boundingBox bb: STLBoundingBox,
        requestedMillimetres: Double,
        maxCellsPerAxis: Int = maxCellsPerAxisDefault,
        maxGridCells: Int? = nil
    ) -> GridLayout {
        let cell = max(requestedMillimetres, minCellMillimetres)
        let low = SIMD3(bb.minX, bb.minY, bb.minZ)
        let size = SIMD3(bb.maxX - bb.minX, bb.maxY - bb.minY, bb.maxZ - bb.minZ)
        var inner = SIMD3<Int>(1, 1, 1)
        for axis in 0..<3 { inner[axis] = max(1, Int((size[axis] / cell).rounded())) }
        let cap = max(1, maxCellsPerAxis - 2)
        var scale = max(Double(inner.max()) / Double(cap), 1)
        if let maxGridCells, maxGridCells > 0 {
            // Total budget: coarsen all axes together by the cube root of the excess.
            let total = Double(inner.x + 2) * Double(inner.y + 2) * Double(inner.z + 2)
            scale = max(scale, cbrt(total / Double(maxGridCells)))
        }
        if scale > 1 {
            let requested = inner
            func coarsened(_ scale: Double) -> SIMD3<Int> {
                var result = requested
                for axis in 0..<3 { result[axis] = max(1, Int(ceil(Double(requested[axis]) / scale))) }
                return result
            }
            inner = coarsened(scale)
            // Rounding up per axis can overshoot the total budget slightly.
            if let maxGridCells, maxGridCells > 0 {
                while Double(inner.x + 2) * Double(inner.y + 2) * Double(inner.z + 2) > Double(maxGridCells),
                      inner.max() > 1 {
                    scale *= 1.01
                    inner = coarsened(scale)
                }
            }
        }
        var counts = SIMD3<Int>(0, 0, 0)
        var minimum = SIMD3<Double>(0, 0, 0)
        var step = SIMD3<Double>(0, 0, 0)
        for axis in 0..<3 {
            let flat = size[axis] < cell * 1e-3
            step[axis] = flat ? cell * scale : size[axis] / Double(inner[axis])
            counts[axis] = inner[axis] + 2
            minimum[axis] = low[axis] + size[axis] / 2 - Double(counts[axis]) * step[axis] / 2
        }
        return GridLayout(counts: counts, minimum: minimum, cell: step)
    }

    /// A voxel is solid when its centre lies inside the surface (ray parity along
    /// x, y and z, majority of the rays that crossed the surface an even number of
    /// times). Rows with an odd count (holes in the mesh) fall back to the
    /// flood-filled shell. Stamped surface voxels are kept only where no voxel
    /// nearby has its centre inside, so walls thinner than a cell survive while
    /// thick parts keep their true size instead of growing by a cell.
    static func classifyByCellCentre(
        mesh: STLMesh,
        enclosed: [Bool],
        stamped: [Bool],
        counts: SIMD3<Int>,
        minimum: SIMD3<Double>,
        cell: SIMD3<Double>
    ) -> [Bool] {
        let nx = counts.x, ny = counts.y, nz = counts.z
        func index(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * ny + y) * nx + x }
        var insideVotes = [UInt8](repeating: 0, count: enclosed.count)
        var validVotes = [UInt8](repeating: 0, count: enclosed.count)
        let triangles = (0..<mesh.triangleCount).map { t -> (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>) in
            func p(_ k: Int) -> SIMD3<Double> {
                let v = vertex(mesh, Int(mesh.indices[t * 3 + k]))
                return SIMD3(Double(v.0), Double(v.1), Double(v.2))
            }
            return (p(0), p(1), p(2))
        }
        for axis in 0..<3 {
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            let nu = counts[u], nv = counts[v], na = counts[axis]
            var hits = [[Double]](repeating: [], count: nu * nv)
            for (a, b, c) in triangles {
                // Project onto the (u, v) plane and orient counter-clockwise.
                var p0 = SIMD2(a[u], a[v]), p1 = SIMD2(b[u], b[v]), p2 = SIMD2(c[u], c[v])
                var h0 = a[axis], h1 = b[axis], h2 = c[axis]
                let area = (p1.x - p0.x) * (p2.y - p0.y) - (p1.y - p0.y) * (p2.x - p0.x)
                guard abs(area) > 1e-18 else { continue }
                if area < 0 { swap(&p1, &p2); swap(&h1, &h2) }
                let twiceArea = abs(area)
                let lowU = max(0, Int(ceil((min(p0.x, p1.x, p2.x) - minimum[u]) / cell[u] - 0.5)))
                let highU = min(nu - 1, Int(floor((max(p0.x, p1.x, p2.x) - minimum[u]) / cell[u] - 0.5)))
                let lowV = max(0, Int(ceil((min(p0.y, p1.y, p2.y) - minimum[v]) / cell[v] - 0.5)))
                let highV = min(nv - 1, Int(floor((max(p0.y, p1.y, p2.y) - minimum[v]) / cell[v] - 0.5)))
                guard lowU <= highU, lowV <= highV else { continue }
                // Top-left rule: a point on an edge shared by two triangles counts once.
                func edge(_ s: SIMD2<Double>, _ e: SIMD2<Double>, _ q: SIMD2<Double>) -> Double {
                    (e.x - s.x) * (q.y - s.y) - (e.y - s.y) * (q.x - s.x)
                }
                func owns(_ s: SIMD2<Double>, _ e: SIMD2<Double>) -> Bool {
                    let d = e - s
                    return d.y < 0 || (d.y == 0 && d.x > 0)
                }
                let own0 = owns(p1, p2), own1 = owns(p2, p0), own2 = owns(p0, p1)
                for j in lowV...highV {
                    let qv = minimum[v] + (Double(j) + 0.5) * cell[v]
                    for i in lowU...highU {
                        let q = SIMD2(minimum[u] + (Double(i) + 0.5) * cell[u], qv)
                        let w0 = edge(p1, p2, q), w1 = edge(p2, p0, q), w2 = edge(p0, p1, q)
                        guard (w0 > 0 || (w0 == 0 && own0)),
                              (w1 > 0 || (w1 == 0 && own1)),
                              (w2 > 0 || (w2 == 0 && own2)) else { continue }
                        hits[j * nu + i].append((w0 * h0 + w1 * h1 + w2 * h2) / twiceArea)
                    }
                }
            }
            for j in 0..<nv {
                for i in 0..<nu {
                    var row = hits[j * nu + i]
                    guard row.count.isMultiple(of: 2) else { continue }
                    row.sort()
                    var coordinate = SIMD3<Int>(0, 0, 0)
                    coordinate[u] = i
                    coordinate[v] = j
                    var pair = 0
                    for k in 0..<na {
                        let centre = minimum[axis] + (Double(k) + 0.5) * cell[axis]
                        while pair < row.count, row[pair + 1] < centre { pair += 2 }
                        coordinate[axis] = k
                        let cellIndex = index(coordinate.x, coordinate.y, coordinate.z)
                        validVotes[cellIndex] += 1
                        if pair < row.count, row[pair] < centre { insideVotes[cellIndex] += 1 }
                    }
                }
            }
        }
        var inside = [Bool](repeating: false, count: enclosed.count)
        for i in 0..<inside.count {
            inside[i] = validVotes[i] == 0 ? enclosed[i] : Int(insideVotes[i]) * 2 > Int(validVotes[i])
        }
        var result = inside
        for z in 0..<nz {
            for y in 0..<ny {
                for x in 0..<nx where stamped[index(x, y, z)] && !inside[index(x, y, z)] {
                    var nearInside = false
                    search: for dz in -1...1 {
                        for dy in -1...1 {
                            for dx in -1...1 {
                                let xx = x + dx, yy = y + dy, zz = z + dz
                                guard xx >= 0, yy >= 0, zz >= 0, xx < nx, yy < ny, zz < nz else { continue }
                                if inside[index(xx, yy, zz)] { nearInside = true; break search }
                            }
                        }
                    }
                    if !nearInside { result[index(x, y, z)] = true }
                }
            }
        }
        return result
    }

    static func stripDegenerateTriangles(_ mesh: STLMesh) -> STLMesh {
        var vertices: [Float] = []
        var indices: [UInt32] = []
        vertices.reserveCapacity(mesh.vertices.count)
        indices.reserveCapacity(mesh.indices.count)

        let triCount = mesh.triangleCount
        for t in 0..<triCount {
            let i0 = Int(mesh.indices[t * 3])
            let i1 = Int(mesh.indices[t * 3 + 1])
            let i2 = Int(mesh.indices[t * 3 + 2])
            let a = vertex(mesh, i0)
            let b = vertex(mesh, i1)
            let c = vertex(mesh, i2)
            guard triangleArea2(a, b, c) > 1e-12 else { continue }
            let base = UInt32(vertices.count / 3)
            vertices.append(contentsOf: [a.0, a.1, a.2, b.0, b.1, b.2, c.0, c.1, c.2])
            indices.append(contentsOf: [base, base + 1, base + 2])
        }

        return STLMesh(boundingBox: mesh.boundingBox, vertices: vertices, indices: indices)
    }

    static func writeBinarySTL(mesh: STLMesh, to url: URL) throws {
        var data = Data(count: 84)
        let header = "Kernfield mesh-ready STL"
        if let headerData = header.data(using: .utf8) {
            data.replaceSubrange(0..<min(80, headerData.count), with: headerData.prefix(80))
        }

        let triCount = UInt32(mesh.triangleCount)
        withUnsafeBytes(of: triCount.littleEndian) { data.replaceSubrange(80..<84, with: $0) }

        data.reserveCapacity(84 + mesh.triangleCount * 50)
        for t in 0..<mesh.triangleCount {
            let i0 = Int(mesh.indices[t * 3])
            let i1 = Int(mesh.indices[t * 3 + 1])
            let i2 = Int(mesh.indices[t * 3 + 2])
            let a = vertex(mesh, i0)
            let b = vertex(mesh, i1)
            let c = vertex(mesh, i2)
            let n = normal(a, b, c)

            func appendFloat(_ value: Float) {
                var le = value.bitPattern.littleEndian
                withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
            }

            appendFloat(n.0); appendFloat(n.1); appendFloat(n.2)
            appendFloat(a.0); appendFloat(a.1); appendFloat(a.2)
            appendFloat(b.0); appendFloat(b.1); appendFloat(b.2)
            appendFloat(c.0); appendFloat(c.1); appendFloat(c.2)
            data.append(contentsOf: [0, 0])
        }

        try data.write(to: url, options: .atomic)
    }

    private static func vertex(_ mesh: STLMesh, _ index: Int) -> (Float, Float, Float) {
        let o = index * 3
        return (mesh.vertices[o], mesh.vertices[o + 1], mesh.vertices[o + 2])
    }

    private static func triangleArea2(
        _ a: (Float, Float, Float),
        _ b: (Float, Float, Float),
        _ c: (Float, Float, Float)
    ) -> Float {
        let n = normal(a, b, c)
        return abs(n.0) + abs(n.1) + abs(n.2)
    }

    private static func normal(
        _ a: (Float, Float, Float),
        _ b: (Float, Float, Float),
        _ c: (Float, Float, Float)
    ) -> (Float, Float, Float) {
        let ux = b.0 - a.0, uy = b.1 - a.1, uz = b.2 - a.2
        let vx = c.0 - a.0, vy = c.1 - a.1, vz = c.2 - a.2
        var nx = uy * vz - uz * vy
        var ny = uz * vx - ux * vz
        var nz = ux * vy - uy * vx
        let len = sqrt(nx * nx + ny * ny + nz * nz)
        if len > 1e-20 {
            nx /= len; ny /= len; nz /= len
        }
        return (nx, ny, nz)
    }
}
