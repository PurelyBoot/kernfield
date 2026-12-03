//
//  AeroVariantGeometry.swift
//  Kernfield - Open Engineering Workbench
//
//  STL per design variant (docs/AERO_VARIANTS.md §6). Route: voxel mask.
//  The base STL is voxelized once (`STLMeshPrep.voxelize`), the grid is grown
//  to cover additive edits, every edit is stamped in list order (add → solid,
//  remove → empty, decided at the cell centre), and the exposed voxel faces
//  are written as a closed binary STL (`GCodeToolpathReconstructor.voxelShellSTL`).
//  The result is watertight by construction but stair-stepped at the cell
//  size — fine for CFD screening, not for final surfaces.
//

import Foundation

enum AeroVariantGeometryError: LocalizedError, Equatable {
    case invalidCellSize
    case gridTooLarge(cells: Int)
    case emptyVariant

    var errorDescription: String? {
        switch self {
        case .invalidCellSize: return L("Voxel cell size must be positive.")
        case .gridTooLarge(let cells): return L("Variant grid needs \(cells) cells — use a coarser cell size.")
        case .emptyVariant: return L("The variant contains no material.")
        }
    }
}

struct AeroVariantGeometryResult: Sendable {
    var solid: VoxelSolid
    var mesh: STLMesh
    /// Occupied cells × cell volume [mm³].
    var volumeMm3: Double
}

enum AeroVariantGeometry {
    /// Upper bound for the grown grid (memory guard, ~40 MB of Bool).
    static let maxCells = 40_000_000

    /// Voxelizes the base body. `cellSizeMillimetres` sets the stair-step size.
    static func baseSolid(mesh: STLMesh, cellSizeMillimetres: Double) throws -> VoxelSolid {
        guard cellSizeMillimetres > 0, cellSizeMillimetres.isFinite else { throw AeroVariantGeometryError.invalidCellSize }
        return try STLMeshPrep.voxelize(mesh: mesh, cellSizeMillimetres: cellSizeMillimetres)
    }

    /// True when the point [mm] lies inside the edit's primitive.
    static func contains(_ edit: AeroMaterialEdit, x: Double, y: Double, z: Double) -> Bool {
        let c = edit.centerMm
        switch edit.shape {
        case .box(let s):
            return abs(x - c.x) <= s.x / 2 && abs(y - c.y) <= s.y / 2 && abs(z - c.z) <= s.z / 2
        case .cylinder(let axis, let r, let len):
            let (axial, u, v): (Double, Double, Double)
            switch axis {
            case .x: (axial, u, v) = (x - c.x, y - c.y, z - c.z)
            case .y: (axial, u, v) = (y - c.y, x - c.x, z - c.z)
            case .z: (axial, u, v) = (z - c.z, x - c.x, y - c.y)
            }
            return abs(axial) <= len / 2 && u * u + v * v <= r * r
        }
    }

    /// Applies the variant's edits to the base voxel solid. The grid keeps the
    /// base cell size and origin alignment and grows (plus one empty layer) to
    /// enclose every additive edit.
    static func apply(_ variant: AeroDesignVariant, to base: VoxelSolid) throws -> VoxelSolid {
        var lo = (x: 0, y: 0, z: 0)
        var hi = (x: base.nx, y: base.ny, z: base.nz)
        for edit in variant.edits where edit.kind == .add {
            let b = edit.bounds
            lo.x = min(lo.x, Int(floor((b.min.x - base.minX) / base.dx)) - 1)
            lo.y = min(lo.y, Int(floor((b.min.y - base.minY) / base.dy)) - 1)
            lo.z = min(lo.z, Int(floor((b.min.z - base.minZ) / base.dz)) - 1)
            hi.x = max(hi.x, Int(ceil((b.max.x - base.minX) / base.dx)) + 1)
            hi.y = max(hi.y, Int(ceil((b.max.y - base.minY) / base.dy)) + 1)
            hi.z = max(hi.z, Int(ceil((b.max.z - base.minZ) / base.dz)) + 1)
        }
        let nx = hi.x - lo.x, ny = hi.y - lo.y, nz = hi.z - lo.z
        let cells = nx * ny * nz
        guard cells <= maxCells else { throw AeroVariantGeometryError.gridTooLarge(cells: cells) }

        var out = VoxelSolid(
            nx: nx, ny: ny, nz: nz,
            minX: base.minX + Double(lo.x) * base.dx,
            minY: base.minY + Double(lo.y) * base.dy,
            minZ: base.minZ + Double(lo.z) * base.dz,
            dx: base.dx, dy: base.dy, dz: base.dz,
            solid: [Bool](repeating: false, count: cells))
        for z in 0..<base.nz {
            for y in 0..<base.ny {
                for x in 0..<base.nx where base.solid[base.index(x, y, z)] {
                    out.solid[out.index(x - lo.x, y - lo.y, z - lo.z)] = true
                }
            }
        }

        for edit in variant.edits {
            let b = edit.bounds
            let x0 = max(0, Int(floor((b.min.x - out.minX) / out.dx))), x1 = min(nx - 1, Int(ceil((b.max.x - out.minX) / out.dx)))
            let y0 = max(0, Int(floor((b.min.y - out.minY) / out.dy))), y1 = min(ny - 1, Int(ceil((b.max.y - out.minY) / out.dy)))
            let z0 = max(0, Int(floor((b.min.z - out.minZ) / out.dz))), z1 = min(nz - 1, Int(ceil((b.max.z - out.minZ) / out.dz)))
            guard x0 <= x1, y0 <= y1, z0 <= z1 else { continue }
            let fill = edit.kind == .add
            for z in z0...z1 {
                let cz = out.minZ + (Double(z) + 0.5) * out.dz
                for y in y0...y1 {
                    let cy = out.minY + (Double(y) + 0.5) * out.dy
                    for x in x0...x1 {
                        let cx = out.minX + (Double(x) + 0.5) * out.dx
                        if contains(edit, x: cx, y: cy, z: cz) {
                            out.solid[out.index(x, y, z)] = fill
                        }
                    }
                }
            }
        }
        return out
    }

    static func build(_ variant: AeroDesignVariant, base: VoxelSolid) throws -> AeroVariantGeometryResult {
        let solid = try apply(variant, to: base)
        let occupied = solid.solid.reduce(0) { $1 ? $0 + 1 : $0 }
        guard occupied > 0 else { throw AeroVariantGeometryError.emptyVariant }
        let mesh = try GCodeToolpathReconstructor.voxelShellSTL(solid)
        return AeroVariantGeometryResult(solid: solid, mesh: mesh,
                                         volumeMm3: Double(occupied) * solid.dx * solid.dy * solid.dz)
    }

    /// Writes the variant STL (and a voxel sidecar when possible) and returns
    /// its SHA-256 (for `AeroVariantResult` / CFD case provenance).
    @discardableResult
    static func writeSTL(_ variant: AeroDesignVariant, base: VoxelSolid, to url: URL) throws -> (result: AeroVariantGeometryResult, sha256: String) {
        let result = try build(variant, base: base)
        try STLMeshPrep.writeBinarySTL(mesh: result.mesh, to: url)
        _ = try? VoxelSolidStore.write(result.solid, nextToSTL: url)
        return (result, try GeometryFingerprint.sha256(at: url))
    }

    /// Enclosed volume of a closed, outward-oriented triangle mesh [mm³]
    /// (divergence theorem). Used to check written variant STLs.
    static func enclosedVolume(_ mesh: STLMesh) -> Double {
        var sum = 0.0
        for t in 0..<mesh.triangleCount {
            func p(_ k: Int) -> SIMD3<Double> {
                let o = Int(mesh.indices[t * 3 + k]) * 3
                return SIMD3(Double(mesh.vertices[o]), Double(mesh.vertices[o + 1]), Double(mesh.vertices[o + 2]))
            }
            let a = p(0), b = p(1), c = p(2)
            let cross = SIMD3(b.y * c.z - b.z * c.y, b.z * c.x - b.x * c.z, b.x * c.y - b.y * c.x)
            sum += (a.x * cross.x + a.y * cross.y + a.z * cross.z) / 6
        }
        return sum
    }
}
