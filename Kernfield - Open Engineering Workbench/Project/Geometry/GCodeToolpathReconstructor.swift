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
}

/// Builds a coarse voxel solid + shell STL from FFF extrusion moves (mm).
/// By default skips Prusa/Cura/Slic3r support (and support-interface) paths so FEM/CFD
/// see the printed part only.
enum GCodeToolpathReconstructor {
    static func reconstruct(
        gcode: String,
        nozzleDiameterMm: Double? = nil,
        layerHeightMm: Double? = nil,
        maxCellsPerAxis: Int = 160,
        excludeSupportMaterial: Bool = true
    ) throws -> GCodeReconstructionResult {
        let nozzle = max(0.2, nozzleDiameterMm ?? 0.4)
        let layerH = max(0.05, layerHeightMm ?? 0.2)

        var x = 0.0, y = 0.0, z = 0.0, e = 0.0
        var absoluteE = true
        var absoluteXYZ = true
        var segments: [(SIMD3<Double>, SIMD3<Double>)] = []
        var excludedSupportSegments = 0
        var layerZs = Set<Double>()
        /// Current slicer feature from `;TYPE:` / `;FEATURE:` comments (nil = unknown → keep).
        var currentFeatureIsSupport = false

        for rawLine in gcode.split(whereSeparator: \.isNewline) {
            let original = String(rawLine).trimmingCharacters(in: .whitespaces)
            if original.hasPrefix(";") {
                if excludeSupportMaterial, let support = featureIsSupport(fromComment: original) {
                    currentFeatureIsSupport = support
                }
                continue
            }

            var line = original
            if let sc = line.firstIndex(of: ";") {
                let comment = String(line[sc...])
                if excludeSupportMaterial, let support = featureIsSupport(fromComment: comment) {
                    currentFeatureIsSupport = support
                }
                line = String(line[..<sc])
            }
            line = line.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else { continue }
            let upper = line.uppercased()
            if upper.hasPrefix("G90") { absoluteXYZ = true; continue }
            if upper.hasPrefix("G91") { absoluteXYZ = false; continue }
            if upper.hasPrefix("M82") { absoluteE = true; continue }
            if upper.hasPrefix("M83") { absoluteE = false; continue }
            if upper.hasPrefix("G92") {
                if let ev = axis(upper, "E") { e = ev }
                continue
            }
            guard upper.hasPrefix("G0") || upper.hasPrefix("G00")
                    || upper.hasPrefix("G1") || upper.hasPrefix("G01") else { continue }

            let nx = axis(upper, "X").map { absoluteXYZ ? $0 : x + $0 } ?? x
            let ny = axis(upper, "Y").map { absoluteXYZ ? $0 : y + $0 } ?? y
            let nz = axis(upper, "Z").map { absoluteXYZ ? $0 : z + $0 } ?? z
            let ne: Double?
            if let ev = axis(upper, "E") {
                ne = absoluteE ? ev : e + ev
            } else {
                ne = nil
            }

            if let ne, ne > e + 1e-6 {
                let a = SIMD3(x, y, z)
                let b = SIMD3(nx, ny, nz)
                if simd_length(b - a) > 1e-6 {
                    if excludeSupportMaterial && currentFeatureIsSupport {
                        excludedSupportSegments += 1
                    } else {
                        segments.append((a, b))
                        layerZs.insert((z * 200).rounded() / 200)
                    }
                }
            }
            x = nx; y = ny; z = nz
            if let ne { e = ne }
        }

        guard !segments.isEmpty else {
            if excludedSupportSegments > 0 {
                throw GCodeReconstructorError.onlySupportMaterial
            }
            throw GCodeReconstructorError.noExtrusionMoves
        }

        var minP = segments[0].0
        var maxP = segments[0].0
        for (a, b) in segments {
            minP = simd_min(minP, simd_min(a, b))
            maxP = simd_max(maxP, simd_max(a, b))
        }
        let pad = max(nozzle, layerH) * 1.5
        minP -= SIMD3(repeating: pad)
        maxP += SIMD3(repeating: pad)

        let size = maxP - minP
        let target = Double(max(8, maxCellsPerAxis))
        let pitch = max(max(size.x, size.y, size.z) / target, nozzle * 0.45, layerH * 0.75)
        let nx = max(4, Int(ceil(size.x / pitch)))
        let ny = max(4, Int(ceil(size.y / pitch)))
        let nz = max(4, Int(ceil(size.z / pitch)))
        let dx = size.x / Double(nx)
        let dy = size.y / Double(ny)
        let dz = size.z / Double(nz)

        var solid = [Bool](repeating: false, count: nx * ny * nz)
        let radius = max(nozzle * 0.55, pitch * 0.6)
        let r2 = radius * radius

        func mark(_ p: SIMD3<Double>) {
            let ix = Int(floor((p.x - minP.x) / dx))
            let iy = Int(floor((p.y - minP.y) / dy))
            let iz = Int(floor((p.z - minP.z) / dz))
            let radCells = max(1, Int(ceil(radius / min(dx, dy, dz))))
            for kz in (iz - radCells)...(iz + radCells) {
                for ky in (iy - radCells)...(iy + radCells) {
                    for kx in (ix - radCells)...(ix + radCells) {
                        guard kx >= 0, ky >= 0, kz >= 0, kx < nx, ky < ny, kz < nz else { continue }
                        let cx = minP.x + (Double(kx) + 0.5) * dx
                        let cy = minP.y + (Double(ky) + 0.5) * dy
                        let cz = minP.z + (Double(kz) + 0.5) * dz
                        let d2 = (cx - p.x) * (cx - p.x) + (cy - p.y) * (cy - p.y) + (cz - p.z) * (cz - p.z)
                        if d2 <= r2 {
                            solid[(kz * ny + ky) * nx + kx] = true
                        }
                    }
                }
            }
        }

        for (a, b) in segments {
            let len = simd_length(b - a)
            let steps = max(1, Int(ceil(len / (pitch * 0.5))))
            for s in 0...steps {
                let t = Double(s) / Double(steps)
                mark(a + (b - a) * t)
            }
        }

        var voxel = VoxelSolid(
            nx: nx, ny: ny, nz: nz,
            minX: minP.x, minY: minP.y, minZ: minP.z,
            dx: dx, dy: dy, dz: dz,
            solid: solid
        )
        voxel = voxel.keepingLargestConnectedComponent()
        guard voxel.solidCellCount > 0 else { throw GCodeReconstructorError.emptySolid }

        let mesh = try voxelShellSTL(voxel)
        return GCodeReconstructionResult(
            solid: voxel,
            mesh: mesh,
            extrusionSegmentCount: segments.count,
            excludedSupportSegmentCount: excludedSupportSegments,
            layerCount: max(1, layerZs.count),
            nozzleDiameterMm: nozzle,
            layerHeightMm: layerH
        )
    }

    /// Returns `true`/`false` when a slicer comment declares a feature type; `nil` if unrelated.
    static func featureIsSupport(fromComment comment: String) -> Bool? {
        let trimmed = comment.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix(";") else { return nil }
        let body = String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces)
        let upper = body.uppercased()
        for prefix in ["TYPE:", "FEATURE:"] {
            guard let range = upper.range(of: prefix) else { continue }
            let valueStart = body.index(
                body.startIndex,
                offsetBy: upper.distance(from: upper.startIndex, to: range.upperBound)
            )
            let value = String(body[valueStart...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .uppercased()
            return isSupportFeatureName(value)
        }
        return nil
    }

    private static func isSupportFeatureName(_ name: String) -> Bool {
        let compact = name
            .replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
            .trimmingCharacters(in: .whitespaces)
        // Match Prusa / SuperSlicer / Cura support tags; do not treat "Overhang perimeter" as support.
        if compact.hasPrefix("SUPPORT") { return true }
        if compact.contains("SUPPORT MATERIAL") { return true }
        if compact.contains("SUPPORT INTERFACE") { return true }
        if compact == "SUPP" { return true }
        return false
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

    private static func axis(_ line: String, _ name: Character) -> Double? {
        guard let idx = line.firstIndex(of: name) else { return nil }
        var j = line.index(after: idx)
        var buf = ""
        while j < line.endIndex {
            let c = line[j]
            if c.isLetter { break }
            if c == " " || c == "\t" {
                if !buf.isEmpty { break }
                j = line.index(after: j)
                continue
            }
            buf.append(c)
            j = line.index(after: j)
        }
        return Double(buf)
    }
}
