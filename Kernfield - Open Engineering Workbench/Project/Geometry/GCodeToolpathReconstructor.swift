//
//  GCodeToolpathReconstructor.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

enum GCodeReconstructorError: LocalizedError {
    case noExtrusionMoves
    case onlySupportMaterial
    case emptySolid

    var errorDescription: String? {
        switch self {
        case .noExtrusionMoves:
            return L("G-code has no extrusion moves to reconstruct.")
        case .onlySupportMaterial:
            return L("G-code only contains support-material paths. Nothing left for the part solid after excluding support.")
        case .emptySolid:
            return L("Toolpath reconstruction produced an empty solid.")
        }
    }
}

struct GCodeReconstructionResult: Sendable {
    var solid: VoxelSolid
    var mesh: STLMesh
    var extrusionSegmentCount: Int
    /// Extrusion segments skipped because they were tagged as support (or support interface).
    var excludedSupportSegmentCount: Int
    var layerCount: Int
    var nozzleDiameterMm: Double
    var layerHeightMm: Double
    /// Position on the part the print was made from; nil without a match.
    var alignment: PrintAlignment? = nil
}

/// Builds a voxel solid with the real plastic content of every cell and its shell STL
/// from FFF extrusion moves (mm). Support, skirt, brim and purge lines are left out, so
/// FEM/CFD see the printed part only.
enum GCodeToolpathReconstructor {
    static func reconstruct(
        gcode: String,
        nozzleDiameterMm: Double? = nil,
        layerHeightMm: Double? = nil,
        maxCellsPerAxis: Int = 260,
        excludeSupportMaterial: Bool = true
    ) throws -> GCodeReconstructionResult {
        try reconstruct(path: PrintToolpathParser.parse(gcode: gcode, nozzleDiameter: nozzleDiameterMm, layerHeight: layerHeightMm),
                        maxCellsPerAxis: maxCellsPerAxis, excludeSupportMaterial: excludeSupportMaterial)
    }

    /// - Parameters:
    ///   - design: part the print was made from (or its design space). The result
    ///     then lies in its coordinates instead of on the print bed.
    ///   - contact: points on faces that carry loads or supports.
    ///   - targetCells: wanted size of the FEM mesh.
    static func reconstruct(
        path: PrintToolpath,
        design: STLMesh? = nil,
        contact: [SIMD3<Double>] = [],
        maxCellsPerAxis: Int = 260,
        targetCells: Double = 110_000,
        excludeSupportMaterial: Bool = true
    ) throws -> GCodeReconstructionResult {
        typealias V3 = SIMD3<Double>
        let excluded = excludeSupportMaterial ? path.count(.support) : 0
        var (segments, bed) = try partSegments(path, excludeSupportMaterial: excludeSupportMaterial)
        bed.solid = filled(bed)

        var alignment: PrintAlignment?
        if let design {
            func straight(_ s: PrintToolpath.Segment) -> Bool { simd_distance(s.start, s.end) > 1.5 }
            var wall = segments.filter { $0.role == .outerWall && straight($0) }
            if wall.count < 100 { wall = segments.filter(straight) }
            let step = max(1, wall.count / 12_000)
            let printed = PrintAlignment.Printed(
                wall: stride(from: 0, to: wall.count, by: step).map { i in
                    let s = wall[i], a = V3(s.start), b = V3(s.end)
                    return PrintAlignment.Wall(point: (a + b) / 2 - V3(0, 0, Double(s.height) / 2), direction: simd_normalize(b - a),
                                               length: simd_distance(a, b), width: Double(s.width), height: Double(s.height))
                },
                body: bed.cellCenters, field: PrintAlignment.DistanceField(bed))
            alignment = PrintAlignment.find(printed: printed, design: design, contact: contact)
            if let found = alignment, found.inside < 0.97 || found.coverage < 0.6 { alignment = nil }
        }
        let place = alignment?.placement ?? PrintPlacement()
        let up = place.buildDirection

        var (low, high) = bounds(segments, place)
        if alignment != nil, let box = design?.boundingBox {
            // Faces shared with the design lie exactly on cell boundaries.
            let designLow = V3(box.minX, box.minY, box.minZ), designHigh = V3(box.maxX, box.maxY, box.maxZ)
            for a in 0..<3 {
                if abs(low[a] - designLow[a]) < 0.7 { low[a] = designLow[a] }
                if abs(high[a] - designHigh[a]) < 0.7 { high[a] = designHigh[a] }
            }
        }
        let size = high - low
        let envelope = Double(bed.solidCellCount) * bed.dx * bed.dy * bed.dz
        let pitch = max(simd_reduce_max(size) / Double(max(8, maxCellsPerAxis)), 1.6 * path.nozzleDiameter, cbrt(envelope / targetCells))
        let n = SIMD3((0..<3).map { max(1, Int((size[$0] / pitch).rounded())) })
        let cell = V3(size.x / Double(n.x), size.y / Double(n.y), size.z / Double(n.z))
        let cellVolume = Float(cell.x * cell.y * cell.z)
        var solidShare = [Float](repeating: 0, count: n.x * n.y * n.z), infillShare = solidShare
        let side = simd_reduce_min(cell) / 2.5
        for s in segments {
            let a = V3(s.start), b = V3(s.end), length = simd_distance(a, b)
            let steps = max(1, Int((length / side).rounded(.up)))
            let direction = length > 1e-9 ? (b - a) / length : V3(1, 0, 0)
            let across = V3(-direction.y, direction.x, 0) * Double(s.width) / 4
            let share = s.volume / Float(steps * 4) / cellVolume
            for k in 0..<steps {
                let center = a + (b - a) * ((Double(k) + 0.5) / Double(steps))
                for (u, h) in [(-1.0, 0.25), (1.0, 0.25), (-1.0, 0.75), (1.0, 0.75)] {
                    let q = (place(center + u * across - V3(0, 0, h * Double(s.height))) - low) / cell
                    let x = min(n.x - 1, max(0, Int(q.x))), y = min(n.y - 1, max(0, Int(q.y))), z = min(n.z - 1, max(0, Int(q.z)))
                    let i = (z * n.y + y) * n.x + x
                    if s.role == .infill { infillShare[i] += share } else { solidShare[i] += share }
                }
            }
        }
        var voxel = VoxelSolid(nx: n.x, ny: n.y, nz: n.z, minX: low.x, minY: low.y, minZ: low.z, dx: cell.x, dy: cell.y, dz: cell.z,
                               solid: zip(solidShare, infillShare).map { $0 + $1 >= 0.1 })
        let outline = voxel.solid
        let outside = exterior(voxel)
        // Cells that only touch the surface with a corner are left out.
        voxel.solid = voxel.solid.indices.map { !outside[$0] && (!outline[$0] || solidShare[$0] + infillShare[$0] >= 0.25 || !touches(outside, voxel, $0)) }

        // Infill lines are far apart: spread over the space between the walls.
        let inner = voxel.solid.indices.map { voxel.solid[$0] && !touches(outside, voxel, $0) && solidShare[$0] < 0.7 }
        let reach = SIMD3((0..<3).map { max(1, Int((3.2 / cell[$0]).rounded())) })
        let plastic = boxSum(zip(infillShare, inner).map { $1 ? $0 : 0 }, voxel, reach)
        let room = boxSum(zip(solidShare, inner).map { $1 ? max(0, 1 - $0) : 0 }, voxel, reach)
        var stiffness = [Float](repeating: 0, count: outline.count), density = stiffness
        for i in outline.indices where voxel.solid[i] {
            let wall = min(1, Double(solidShare[i])), local = min(1 - wall, Double(infillShare[i]))
            if inner[i] {
                let infill = room[i] > 0 ? min(1, Double(plastic[i] / room[i])) : 0
                // Printed hollow: no material, no cell.
                if infill < 0.02, wall < 0.04 { voxel.solid[i] = false; continue }
                stiffness[i] = Float(PrintedFill.stiffness(solid: wall, infill: infill))
                density[i] = Float(wall + (1 - wall) * infill)
            } else {
                stiffness[i] = Float(min(1, max(0.005, wall + pow(local, 1.5))))
                density[i] = Float(wall + local)
            }
        }
        voxel = voxel.keepingLargestConnectedComponent()
        guard voxel.solidCellCount > 0 else { throw GCodeReconstructorError.emptySolid }
        // Plastic in the few cells left out at the surface still belongs to the part.
        let deposited = segments.reduce(0) { $0 + Double($1.volume) }
        let captured = voxel.solid.indices.reduce(0) { $0 + (voxel.solid[$1] ? Double(density[$1]) : 0) } * Double(cellVolume)
        let correction = Float(captured > 0 ? min(max(deposited / captured, 0.9), 1.1) : 1)
        density = density.map { $0 * correction }
        voxel.printed = PrintedFill(stiffness: stiffness, density: density, solid: voxel.solid, buildDirection: up, filamentType: path.filamentType,
                                    infillPercent: path.infillPercent, depositedVolume: deposited)
        voxel.printed?.lineWidth = lineWidth(segments)
        voxel.printed?.layerHeight = path.layerHeight

        return GCodeReconstructionResult(
            solid: voxel,
            mesh: try voxelShellSTL(voxel),
            extrusionSegmentCount: segments.count,
            excludedSupportSegmentCount: excluded,
            layerCount: path.layerCount,
            nozzleDiameterMm: path.nozzleDiameter,
            layerHeightMm: path.layerHeight,
            alignment: alignment
        )
    }

    /// Beads of the part itself: without support, helper lines and anything else on the bed.
    /// Also returns the coarse grid they fill.
    static func partSegments(_ path: PrintToolpath, excludeSupportMaterial: Bool = true) throws -> (segments: [PrintToolpath.Segment], bed: VoxelSolid) {
        var segments = path.segments.filter { $0.role != .helper && !(excludeSupportMaterial && $0.role == .support) }
        guard !segments.isEmpty else {
            throw excludeSupportMaterial && path.count(.support) > 0 ? GCodeReconstructorError.onlySupportMaterial : GCodeReconstructorError.noExtrusionMoves
        }
        useBeadVolumeIfNeeded(&segments)
        let bed = try bedGrid(segments)
        segments = segments.filter { bed.contains(($0.start + $0.end) / 2 - SIMD3(0, 0, $0.height / 2)) }
        guard !segments.isEmpty else { throw GCodeReconstructorError.emptySolid }
        return (segments, bed.solid)
    }

    /// Outer size including the width of the beads.
    static func bounds(_ segments: [PrintToolpath.Segment], _ place: PrintPlacement) -> (low: SIMD3<Double>, high: SIMD3<Double>) {
        typealias V3 = SIMD3<Double>
        let up = place.buildDirection
        let across = V3((0..<3).map { max(0, 1 - up[$0] * up[$0]).squareRoot() / 2 }), along = simd_abs(up) / 2
        var low = V3(repeating: .infinity), high = -low
        for s in segments {
            let round = Double(s.width) * across + Double(s.height) * along
            for p in [s.start, s.end] {
                let q = place(V3(p) - V3(0, 0, Double(s.height) / 2))
                low = simd_min(low, q - round); high = simd_max(high, q + round)
            }
        }
        return (low, high)
    }

    /// Mesh cells as wide as a print line and one or more layers high: walls, infill lines
    /// and the air between them stay separate instead of being averaged.
    /// - Parameters:
    ///   - path: beads of the part only (`partSegments`).
    ///   - box: outer size of the averaged part, so picked faces keep their place.
    static func lineResolved(path: PrintToolpath, placement place: PrintPlacement, box: STLBoundingBox, layersPerCell: Int,
                             maxGridCells: Int = 60_000_000) throws -> VoxelSolid {
        typealias V3 = SIMD3<Double>
        let segments = path.segments, up = place.buildDirection
        guard !segments.isEmpty else { throw GCodeReconstructorError.noExtrusionMoves }
        let axis = (0..<3).max { abs(up[$0]) < abs(up[$1]) }!
        guard abs(up[axis]) > cos(2 * Double.pi / 180) else { throw PrintPathError.tilted }
        var (low, high) = bounds(segments, place)
        for (a, edge) in [(box.minX, box.maxX), (box.minY, box.maxY), (box.minZ, box.maxZ)].enumerated() {
            if abs(low[a] - edge.0) < 0.7 { low[a] = edge.0 }
            if abs(high[a] - edge.1) < 0.7 { high[a] = edge.1 }
        }
        let size = high - low
        var pitch = V3(repeating: lineWidth(segments))
        pitch[axis] = path.layerHeight * Double(max(1, layersPerCell))
        let n = SIMD3((0..<3).map { max(1, Int((size[$0] / pitch[$0]).rounded())) })
        let total = n.x * n.y * n.z
        guard total <= maxGridCells else { throw PrintPathError.tooLarge(total) }
        let cell = V3(size.x / Double(n.x), size.y / Double(n.y), size.z / Double(n.z)), cellVolume = Float(cell.x * cell.y * cell.z)
        var share = [Float](repeating: 0, count: total)
        let side = simd_reduce_min(pitch) == pitch[axis] ? pitch[(axis + 1) % 3] / 3 : simd_reduce_min(pitch) / 3
        for s in segments {
            let a = V3(s.start), b = V3(s.end), length = simd_distance(a, b)
            let steps = max(1, Int((length / side).rounded(.up)))
            let direction = length > 1e-9 ? (b - a) / length : V3(1, 0, 0), across = V3(-direction.y, direction.x, 0) * Double(s.width)
            let part = s.volume / Float(steps * 10) / cellVolume
            for k in 0..<steps {
                let center = a + (b - a) * ((Double(k) + 0.5) / Double(steps))
                for u in 0..<5 { for h in [0.25, 0.75] {
                    let q = (place(center + (Double(u) - 2) / 5 * across - V3(0, 0, h * Double(s.height))) - low) / cell
                    let x = min(n.x - 1, max(0, Int(q.x))), y = min(n.y - 1, max(0, Int(q.y))), z = min(n.z - 1, max(0, Int(q.z)))
                    share[(z * n.y + y) * n.x + x] += part
                } }
            }
        }
        var voxel = VoxelSolid(nx: n.x, ny: n.y, nz: n.z, minX: low.x, minY: low.y, minZ: low.z, dx: cell.x, dy: cell.y, dz: cell.z,
                               solid: share.map { $0 >= 0.25 })
        voxel = voxel.keepingLargestConnectedComponent()
        guard voxel.solidCellCount > 0 else { throw GCodeReconstructorError.emptySolid }
        // A line between two cells fills both in part; together they carry like the line.
        let deposited = segments.reduce(0) { $0 + Double($1.volume) }
        let captured = voxel.solid.indices.reduce(0.0) { $0 + (voxel.solid[$1] ? Double(min(1, share[$1])) : 0) } * Double(cellVolume)
        let correction = Float(min(max(deposited / max(captured, 1e-9), 1), 1.15))
        let density = share.map { min(1, $0) * correction }
        voxel.printed = PrintedFill(stiffness: density.map { min(1, $0) }, density: density, solid: voxel.solid, buildDirection: up,
                                    filamentType: path.filamentType, infillPercent: path.infillPercent, depositedVolume: deposited)
        voxel.printed?.resolvesLines = true
        voxel.printed?.lineWidth = lineWidth(segments)
        voxel.printed?.layerHeight = path.layerHeight
        return voxel
    }

    /// Usual bead width, weighted by length [mm].
    static func lineWidth(_ segments: [PrintToolpath.Segment]) -> Double {
        var sum = 0.0, length = 0.0
        for s in segments { let l = Double(simd_distance(s.start, s.end)); sum += l * Double(s.width); length += l }
        return length > 0 ? sum / length : 0.45
    }

    /// Files with volumetric or missing extruder values: the bead size counts instead.
    private static func useBeadVolumeIfNeeded(_ segments: inout [PrintToolpath.Segment]) {
        func bead(_ s: PrintToolpath.Segment) -> Float { simd_distance(s.start, s.end) * s.width * s.height }
        var told = 0.0, drawn = 0.0
        for s in segments { told += Double(s.volume); drawn += Double(bead(s)) }
        guard told < 0.4 * drawn || told > 2.5 * drawn else { return }
        for i in segments.indices { segments[i].volume = bead(segments[i]) }
    }

    private struct BedGrid {
        var solid: VoxelSolid
        func contains(_ p: SIMD3<Float>) -> Bool { solid.solid[solid.cell(at: SIMD3<Double>(p))] }
    }

    /// Largest connected body on the bed.
    private static func bedGrid(_ segments: [PrintToolpath.Segment]) throws -> BedGrid {
        var low = SIMD3<Float>(repeating: .infinity), high = -low
        for s in segments { low = simd_min(low, simd_min(s.start, s.end)); high = simd_max(high, simd_max(s.start, s.end)) }
        let width = segments.reduce(0) { max($0, $1.width) }, height = segments.reduce(0) { max($0, $1.height) }
        low -= SIMD3(width, width, 2 * height); high += SIMD3(width, width, height)
        let size = SIMD3<Double>(high - low)
        let pitch = max(simd_reduce_max(size) / 110, 2 * Double(width), 1.2 * Double(height))
        let n = SIMD3((0..<3).map { max(1, Int((size[$0] / pitch).rounded(.up))) })
        var grid = VoxelSolid(nx: n.x, ny: n.y, nz: n.z, minX: Double(low.x), minY: Double(low.y), minZ: Double(low.z),
                              dx: pitch, dy: pitch, dz: pitch, solid: [Bool](repeating: false, count: n.x * n.y * n.z))
        for s in segments {
            let a = SIMD3<Double>(s.start) - SIMD3(0, 0, Double(s.height) / 2), b = SIMD3<Double>(s.end) - SIMD3(0, 0, Double(s.height) / 2)
            let steps = max(2, Int((simd_distance(a, b) / (0.4 * pitch)).rounded(.up)))
            for k in 0...steps { grid.solid[grid.cell(at: a + (b - a) * (Double(k) / Double(steps)))] = true }
        }
        grid = grid.keepingLargestConnectedComponent()
        guard grid.solidCellCount > 0 else { throw GCodeReconstructorError.emptySolid }
        return BedGrid(solid: grid)
    }

    /// Empty cells connected with the surroundings.
    private static func exterior(_ v: VoxelSolid) -> [Bool] {
        var out = [Bool](repeating: false, count: v.solid.count)
        var stack: [Int] = []
        func visit(_ x: Int, _ y: Int, _ z: Int) {
            guard x >= 0, y >= 0, z >= 0, x < v.nx, y < v.ny, z < v.nz else { return }
            let i = v.index(x, y, z)
            if !v.solid[i], !out[i] { out[i] = true; stack.append(i) }
        }
        for z in 0..<v.nz { for y in 0..<v.ny { visit(0, y, z); visit(v.nx - 1, y, z) } }
        for z in 0..<v.nz { for x in 0..<v.nx { visit(x, 0, z); visit(x, v.ny - 1, z) } }
        for y in 0..<v.ny { for x in 0..<v.nx { visit(x, y, 0); visit(x, y, v.nz - 1) } }
        while let i = stack.popLast() {
            let x = i % v.nx, y = (i / v.nx) % v.ny, z = i / (v.nx * v.ny)
            visit(x - 1, y, z); visit(x + 1, y, z); visit(x, y - 1, z); visit(x, y + 1, z); visit(x, y, z - 1); visit(x, y, z + 1)
        }
        return out
    }

    private static func filled(_ v: VoxelSolid) -> [Bool] { exterior(v).map { !$0 } }

    /// On the surface: beside an outside cell or at the edge of the grid.
    private static func touches(_ outside: [Bool], _ v: VoxelSolid, _ i: Int) -> Bool {
        let x = i % v.nx, y = (i / v.nx) % v.ny, z = i / (v.nx * v.ny)
        if x == 0 || y == 0 || z == 0 || x == v.nx - 1 || y == v.ny - 1 || z == v.nz - 1 { return true }
        return outside[i - 1] || outside[i + 1] || outside[i - v.nx] || outside[i + v.nx] || outside[i - v.nx * v.ny] || outside[i + v.nx * v.ny]
    }

    /// Sum over a box of ±reach cells around every cell.
    private static func boxSum(_ values: [Float], _ v: VoxelSolid, _ reach: SIMD3<Int>) -> [Float] {
        var out = values
        for (n, stride, r) in [(v.nx, 1, reach.x), (v.ny, v.nx, reach.y), (v.nz, v.nx * v.ny, reach.z)] {
            var sums = [Double](repeating: 0, count: n + 1)
            for start in out.indices where (start / stride) % n == 0 {
                for k in 0..<n { sums[k + 1] = sums[k] + Double(out[start + k * stride]) }
                for k in 0..<n { out[start + k * stride] = Float(sums[min(n, k + r + 1)] - sums[max(0, k - r)]) }
            }
        }
        return out
    }

    /// Returns `true`/`false` when a slicer comment declares a feature type; `nil` if unrelated.
    static func featureIsSupport(fromComment comment: String) -> Bool? {
        PrintToolpathParser.role(fromComment: comment.trimmingCharacters(in: .whitespaces)).map { $0 == .support }
    }

    /// Exposed faces of the voxel solid as an STL mesh (mm).
    static func voxelShellSTL(_ solid: VoxelSolid) throws -> STLMesh {
        var vertices: [Float] = []
        var indices: [UInt32] = []
        func addQuad(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>, _ d: SIMD3<Float>) {
            let base = UInt32(vertices.count / 3)
            // The face calls below list corners from inside the voxel. Reverse
            // winding so STL normals point out of the solid.
            for p in [a, c, b, a, d, c] {
                vertices.append(contentsOf: [p.x, p.y, p.z])
            }
            indices.append(contentsOf: [base, base + 1, base + 2, base + 3, base + 4, base + 5])
        }

        let nx = solid.nx, ny = solid.ny, nz = solid.nz
        for z in 0..<nz {
            for y in 0..<ny {
                for x in 0..<nx where solid.solid[solid.index(x, y, z)] {
                    let x0 = Float(solid.minX + Double(x) * solid.dx)
                    let y0 = Float(solid.minY + Double(y) * solid.dy)
                    let z0 = Float(solid.minZ + Double(z) * solid.dz)
                    let x1 = Float(solid.minX + Double(x + 1) * solid.dx)
                    let y1 = Float(solid.minY + Double(y + 1) * solid.dy)
                    let z1 = Float(solid.minZ + Double(z + 1) * solid.dz)
                    let p000 = SIMD3(x0, y0, z0), p001 = SIMD3(x0, y0, z1)
                    let p010 = SIMD3(x0, y1, z0), p011 = SIMD3(x0, y1, z1)
                    let p100 = SIMD3(x1, y0, z0), p101 = SIMD3(x1, y0, z1)
                    let p110 = SIMD3(x1, y1, z0), p111 = SIMD3(x1, y1, z1)
                    if x == 0 || !solid.solid[solid.index(x - 1, y, z)] {
                        addQuad(p000, p010, p011, p001)
                    }
                    if x + 1 >= nx || !solid.solid[solid.index(x + 1, y, z)] {
                        addQuad(p100, p101, p111, p110)
                    }
                    if y == 0 || !solid.solid[solid.index(x, y - 1, z)] {
                        addQuad(p000, p001, p101, p100)
                    }
                    if y + 1 >= ny || !solid.solid[solid.index(x, y + 1, z)] {
                        addQuad(p010, p110, p111, p011)
                    }
                    if z == 0 || !solid.solid[solid.index(x, y, z - 1)] {
                        addQuad(p000, p100, p110, p010)
                    }
                    if z + 1 >= nz || !solid.solid[solid.index(x, y, z + 1)] {
                        addQuad(p001, p011, p111, p101)
                    }
                }
            }
        }
        guard !indices.isEmpty else { throw GCodeReconstructorError.emptySolid }
        var minX = Double(vertices[0]), maxX = minX
        var minY = Double(vertices[1]), maxY = minY
        var minZ = Double(vertices[2]), maxZ = minZ
        for i in stride(from: 0, to: vertices.count, by: 3) {
            let x = Double(vertices[i]), y = Double(vertices[i + 1]), z = Double(vertices[i + 2])
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
            minZ = min(minZ, z); maxZ = max(maxZ, z)
        }
        return STLMesh(
            boundingBox: STLBoundingBox(minX: minX, maxX: maxX, minY: minY, maxY: maxY, minZ: minZ, maxZ: maxZ),
            vertices: vertices,
            indices: indices
        )
    }
}

extension VoxelSolid {
    /// Nearest cell of a point.
    func cell(at p: SIMD3<Double>) -> Int {
        index(min(nx - 1, max(0, Int((p.x - minX) / dx))), min(ny - 1, max(0, Int((p.y - minY) / dy))), min(nz - 1, max(0, Int((p.z - minZ) / dz))))
    }

    var cellCenters: [SIMD3<Double>] {
        var out: [SIMD3<Double>] = []
        for z in 0..<nz { for y in 0..<ny { for x in 0..<nx where solid[index(x, y, z)] {
            out.append(SIMD3(minX + (Double(x) + 0.5) * dx, minY + (Double(y) + 0.5) * dy, minZ + (Double(z) + 0.5) * dz))
        } } }
        return out
    }
}
