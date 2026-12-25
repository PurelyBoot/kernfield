//
//  TopologyResultExport.swift
//  Kernfield - Open Engineering Workbench
//

import AppKit
import Foundation
import simd
import UniformTypeIdentifiers

enum TopologyResultExportError: LocalizedError {
    case noResult
    case emptyMesh
    case cancelled
    case writeFailed(String)
    case stepUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .noResult:
            return L("No topology result to export. Run Topo-Opt first.")
        case .emptyMesh:
            return L("Optimized solid produced an empty mesh.")
        case .cancelled:
            return L("Export cancelled.")
        case .writeFailed(let detail):
            return L("Export failed: \(detail)")
        case .stepUnavailable(let detail):
            return L("STEP export unavailable: \(detail)")
        }
    }
}

/// Builds exportable geometry from a Topo-Opt density field (kept voxels → shell → optional smooth).
enum TopologyResultExport {
    static func reportCSV(result: TopologyOptimizationResult, settings: TopologyOptimizationSettings) -> String {
        let total = result.solid.solidCellCount
        let kept = result.densities.filter { $0 >= 0.5 }.count
        let protectiveRadius = settings.geometryStyle == .stressGuided
            ? settings.filterRadiusMillimetres
            : max(settings.filterRadiusMillimetres, 2 * result.solid.effectiveCellMillimetres)
        let rows: [(String, String, String)] = [
            ("method", "original-FEM-stress-guided surface peel", "unvalidated"),
            ("design_cells", "\(total)", "voxel"),
            ("kept_cells", "\(kept)", "voxel"),
            ("removed_cells", "\(max(0, total - kept))", "voxel"),
            ("kept_volume_fraction", String(format: "%.6f", result.volumeFractionAchieved), "1"),
            ("safety_factor_input", String(format: "%.4f", result.safetyFactor), "1"),
            ("reference_allowable_stress", String(format: "%.6f", result.allowableStressPa), "Pa"),
            ("original_peak_stress_on_kept_cells", String(format: "%.6f", result.peakStressKeptPa), "Pa"),
            ("underused_threshold", String(format: "%.4f", settings.underutilizedThreshold), "fraction_of_reference_allowable"),
            ("protective_radius_requested", String(format: "%.4f", settings.filterRadiusMillimetres), "mm"),
            ("protective_radius_effective_max", String(format: "%.4f", min(max(0, protectiveRadius), 4 * result.solid.effectiveCellMillimetres)), "mm"),
            ("maximum_peel_passes", "\(settings.maxIterations)", "pass"),
            ("completed_peel_passes", "\(result.iterations)", "pass"),
            ("geometry_style", settings.geometryStyle.rawValue, ""),
            ("minimum_strut", String(format: "%.4f", settings.latticeStrutMillimetres), "mm"),
            ("preserved_face_regions", "\(settings.preserveRegions.count)", "region"),
            ("validation", "requires_new_FEM_mesh_and_solve", "")
        ]
        if let bionic = result.bionic { return bionicReport(result: result, settings: settings, summary: bionic, total: total, kept: kept) }
        return "metric,value,unit\n" + rows.map { "\($0.0),\($0.1),\($0.2)" }.joined(separator: "\n") + "\n"
    }

    private static func limitRows(settings: TopologyOptimizationSettings, summary: TopologyBionicSummary) -> [(String, String, String)] {
        let units: [TopologyLimit: String] = [.stress: "Pa", .displacement: "m", .frequency: "Hz", .buckling: "1"]
        var rows: [(String, String, String)] = [
            ("goal", settings.goal.rawValue, ""),
            ("mass", String(format: "%.6g", summary.massKilograms), "kg"),
            ("load_tilt", String(format: "%.4g", settings.limits.loadTiltDegrees), "deg")
        ]
        for check in summary.limits {
            rows.append(("limit_\(check.limit.rawValue)_reached", String(format: "%.6g", check.value), units[check.limit] ?? ""))
            rows.append(("limit_\(check.limit.rawValue)_allowed", String(format: "%.6g", check.allowed), units[check.limit] ?? ""))
            rows.append(("limit_\(check.limit.rawValue)_kept", check.isKept ? "yes" : "no", ""))
        }
        if let print = settings.limits.print {
            rows += [("print_direction", ["x", "y", "z"][min(2, max(0, print.layerAxis))], ""), ("print_nozzle", "\(print.nozzleMillimetres)", "mm"),
                     ("print_perimeters", "\(print.perimeters)", ""), ("print_infill", String(format: "%.0f", print.infillPercent), "%"),
                     ("print_smallest_wall", String(format: "%.4g", print.minimumWallMillimetres), "mm"),
                     ("print_share_of_thinner_members", String(format: "%.4f", summary.thinShare ?? 0), "1")]
        }
        return rows
    }

    private static func bionicReport(result: TopologyOptimizationResult, settings: TopologyOptimizationSettings,
                                     summary: TopologyBionicSummary, total: Int, kept: Int) -> String {
        let rows: [(String, String, String)] = [
            ("method", "SIMP compliance minimisation (re-solved every iteration)", ""),
            ("design_cells", "\(total)", "voxel"),
            ("kept_cells", "\(kept)", "voxel"),
            ("kept_volume_fraction", String(format: "%.6f", result.volumeFractionAchieved), "1"),
            ("volume_target_first", String(format: "%.4f", settings.bionicVolumeFraction), "1"),
            ("volume_target_accepted", String(format: "%.4f", summary.volumeTarget), "1"),
            ("attempts", "\(summary.attempts)", ""),
            ("iterations", "\(result.iterations)", ""),
            ("cell_size", String(format: "%.4f", summary.cellMillimetres), "mm"),
            ("stiffness_relative_to_design_space", String(format: "%.6f", summary.relativeStiffness), "1"),
            ("max_displacement", String(format: "%.6g", summary.maxDisplacementMetres * 1e3), "mm"),
            ("stress_p99_5_away_from_loads_and_supports", String(format: "%.6g", summary.designStressPa), "Pa"),
            ("stress_peak", String(format: "%.6g", summary.peakStressPa), "Pa"),
            ("allowable_stress", String(format: "%.6g", result.allowableStressPa), "Pa"),
            ("meets_allowable_stress", summary.meetsStressLimit ? "yes" : "no", ""),
            ("symmetry_plane_normal", settings.bionicSymmetry.rawValue, ""),
            ("validation", "voxel_solver_only_requires_FEM", "")
        ] + limitRows(settings: settings, summary: summary) + summary.cases.enumerated().flatMap { index, item -> [(String, String, String)] in
            let name = item.name.replacingOccurrences(of: "\"", with: "'")
            return [
                ("load_case_\(index + 1)", "\"\(name)\"", ""),
                ("load_case_\(index + 1)_weight", String(format: "%.4g", item.weight), "1"),
                ("load_case_\(index + 1)_stiffness_relative", String(format: "%.6f", item.relativeStiffness), "1"),
                ("load_case_\(index + 1)_stress_p99_5", String(format: "%.6g", item.designStressPa), "Pa"),
                ("load_case_\(index + 1)_max_displacement", String(format: "%.6g", item.maxDisplacementMetres * 1e3), "mm")
            ]
        }
        return "metric,value,unit\n" + rows.map { "\($0.0),\($0.1),\($0.2)" }.joined(separator: "\n") + "\n"
    }

    @MainActor
    static func exportReportCSV(
        result: TopologyOptimizationResult,
        settings: TopologyOptimizationSettings,
        projectBundleURL: URL?,
        projectName: String
    ) throws -> URL {
        let stem = ProjectExportNaming.sanitizeStem("\(projectName)-topo-opt-report")
        let url: URL
        if let bundle = projectBundleURL {
            let exports = try ProjectExportNaming.exportsDirectory(projectBundleURL: bundle, category: .topologyOptimization)
            url = ProjectExportNaming.nextVersionedURL(directory: exports, stem: stem, ext: "csv")
        } else {
            let panel = NSSavePanel()
            panel.title = L("Export Topo-Opt report")
            panel.nameFieldStringValue = "\(stem)_v001.csv"
            panel.allowedContentTypes = [UTType.commaSeparatedText]
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let selected = panel.url else {
                throw TopologyResultExportError.cancelled
            }
            url = selected
        }
        try reportCSV(result: result, settings: settings).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    static func keptSolid(
        designSpace: VoxelSolid,
        densities: [Float],
        threshold: Float = 0.5
    ) -> VoxelSolid {
        var copy = designSpace
        let n = min(copy.solid.count, densities.count)
        for i in 0..<n {
            copy.solid[i] = designSpace.solid[i] && densities[i] >= threshold
        }
        for i in n..<copy.solid.count {
            copy.solid[i] = false
        }
        closeDiagonalEdgeContacts(&copy, original: designSpace)
        // Do not collapse to a single island — load/support stubs may be separate until a full SIMP loop reconnects them.
        return copy
    }

    /// Two solid voxels touching only along an edge create four STL faces at
    /// that edge. Add one neighboring voxel to make the exported shell manifold.
    /// Adding material also leaves protected load and preserve regions intact.
    private static func closeDiagonalEdgeContacts(_ solid: inout VoxelSolid, original: VoxelSolid) {
        let nx = solid.nx, ny = solid.ny, nz = solid.nz
        guard (nx > 1 && ny > 1) || (nx > 1 && nz > 1) || (ny > 1 && nz > 1) else { return }
        let layer = nx * ny
        func repair(_ diagonal: Int, _ crossA: Int, _ crossB: Int) -> Bool {
            guard solid.solid[diagonal], !solid.solid[crossA], !solid.solid[crossB] else { return false }
            solid.solid[original.solid[crossA] ? crossA : crossB] = true
            return true
        }
        for _ in 0..<8 {
            var changed = false
            // Most design grids are sparse. Inspect only solid cells and the six
            // diagonals for which they are the lower x/y endpoint.
            for i in solid.solid.indices where solid.solid[i] {
                let x = i % nx
                let y = (i / nx) % ny
                let z = i / layer
                if x + 1 < nx {
                    if y + 1 < ny { changed = repair(i + nx + 1, i + 1, i + nx) || changed }
                    if y > 0 { changed = repair(i - nx + 1, i + 1, i - nx) || changed }
                    if z + 1 < nz { changed = repair(i + layer + 1, i + 1, i + layer) || changed }
                    if z > 0 { changed = repair(i - layer + 1, i + 1, i - layer) || changed }
                }
                if y + 1 < ny {
                    if z + 1 < nz { changed = repair(i + layer + nx, i + nx, i + layer) || changed }
                    if z > 0 { changed = repair(i - layer + nx, i + nx, i - layer) || changed }
                }
            }
            if !changed { break }
        }
    }

    /// Smooth display/export surface of the kept voxels: filtered density,
    /// sub-voxel iso-surface, Taubin smoothing and volume match (see
    /// `TopologySmoothSurface`). `.off` returns the exact voxel boundary.
    static func smoothedShellMesh(
        from solid: VoxelSolid,
        preserving original: VoxelSolid? = nil,
        smoothing: TopologySurfaceSmoothing = .strong,
        field: [Float]? = nil,
        preserved: TopologyPreservedFaces? = nil
    ) throws -> STLMesh {
        guard smoothing != .off else { return try exportShellMesh(from: solid) }
        return try TopologySmoothSurface.build(from: solid, original: original, smoothing: smoothing, field: field, preserved: preserved).mesh
    }

    private struct VertexKey: Hashable {
        let x: Int, y: Int, z: Int
    }

    private static func vertexKey(_ x: Float, _ y: Float, _ z: Float) -> VertexKey {
        VertexKey(x: Int((Double(x) * 1000).rounded()),
                  y: Int((Double(y) * 1000).rounded()),
                  z: Int((Double(z) * 1000).rounded()))
    }

    /// Export the exact kept-voxel boundary. Repeated Laplacian smoothing can
    /// shrink thin struts and move explicitly preserved faces into neighboring voids.
    static func exportShellMesh(from solid: VoxelSolid) throws -> STLMesh {
        try GCodeToolpathReconstructor.voxelShellSTL(solid)
    }

    /// Writes the same smoothed shell as Export STL into project geometry.
    /// No voxel sidecar is attached: the next FEM case must voxelize this STL
    /// anew, instead of silently solving the old unsmoothed occupancy field.
    static func writeIntoProject(
        designSpace: VoxelSolid,
        densities: [Float],
        projectBundleURL: URL,
        projectName: String,
        smoothing: TopologySurfaceSmoothing = .strong,
        field: [Float]? = nil,
        preserved: TopologyPreservedFaces? = nil
    ) throws -> (stlURL: URL, relativeSTL: String, mesh: STLMesh, displayName: String) {
        let solid = keptSolid(designSpace: designSpace, densities: densities)
        let mesh = try smoothedShellMesh(from: solid, preserving: designSpace, smoothing: smoothing, field: field, preserved: preserved)
        guard mesh.triangleCount > 0 else { throw TopologyResultExportError.emptyMesh }

        let geometryDir = try ProjectExportNaming.geometryDirectory(projectBundleURL: projectBundleURL)
        let stem = ProjectExportNaming.sanitizeStem("\(projectName)-topo-opt")
        let stlURL = ProjectExportNaming.nextVersionedURL(directory: geometryDir, stem: stem, ext: "stl")
        try STLMeshPrep.writeBinarySTL(mesh: mesh, to: stlURL)
        let displayName = stlURL.lastPathComponent
        return (
            stlURL,
            "\(ProjectExportNaming.geometryFolderName)/\(displayName)",
            mesh,
            displayName
        )
    }

    /// STEP solid with curved faces, or flat ones for the plain voxel surface. Prefer project `exports/` with versioned name when available.
    @MainActor
    static func exportSTEP(
        designSpace: VoxelSolid,
        densities: [Float],
        projectBundleURL: URL?,
        projectName: String,
        smoothing: TopologySurfaceSmoothing = .strong,
        field: [Float]? = nil,
        preserved: TopologyPreservedFaces? = nil
    ) async throws -> (url: URL, summary: SmoothSolidExport.Summary) {
        let stem = ProjectExportNaming.sanitizeStem("\(projectName)-topo-opt")
        let url: URL
        if let bundle = projectBundleURL {
            let exports = try ProjectExportNaming.exportsDirectory(projectBundleURL: bundle, category: .topologyOptimization)
            url = ProjectExportNaming.nextVersionedURL(directory: exports, stem: stem, ext: "step")
        } else {
            let panel = NSSavePanel()
            panel.title = L("Export optimized STEP")
            panel.nameFieldStringValue = "\(stem)_v001.step"
            panel.allowedContentTypes = [UTType(filenameExtension: "step"), UTType(filenameExtension: "stp")].compactMap { $0 }
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let chosen = panel.url else {
                throw TopologyResultExportError.cancelled
            }
            url = chosen
        }
        let summary = try await Task.detached(priority: .userInitiated) { () -> SmoothSolidExport.Summary in
            let solid = keptSolid(designSpace: designSpace, densities: densities)
            let mesh = try smoothedShellMesh(from: solid, preserving: designSpace, smoothing: smoothing, field: field, preserved: preserved)
            guard mesh.triangleCount > 0 else { throw TopologyResultExportError.emptyMesh }
            return try writeSTEP(mesh: mesh, smoothing: smoothing, to: url, name: stem, preserved: preserved)
        }.value
        return (url, summary)
    }

    /// Without smoothing the flat voxel faces are wanted as they are.
    nonisolated static func writeSTEP(mesh: STLMesh, smoothing: TopologySurfaceSmoothing, to url: URL, name: String, preserved: TopologyPreservedFaces? = nil) throws -> SmoothSolidExport.Summary {
        if smoothing != .off { return try SmoothSolidExport.write(mesh: mesh, to: url, name: name, preserved: preserved?.shell()) }
        try FacetedBRepSTEPWriter.write(mesh: mesh, to: url, name: name)
        return SmoothSolidExport.Summary(faces: 0, isSmooth: false)
    }

    /// Binary STL — versioned under project `exports/` when a project is open.
    @MainActor
    static func exportSTL(
        designSpace: VoxelSolid,
        densities: [Float],
        projectBundleURL: URL?,
        projectName: String,
        smoothing: TopologySurfaceSmoothing = .strong,
        field: [Float]? = nil,
        preserved: TopologyPreservedFaces? = nil
    ) throws -> URL {
        let solid = keptSolid(designSpace: designSpace, densities: densities)
        let mesh = try smoothedShellMesh(from: solid, preserving: designSpace, smoothing: smoothing, field: field, preserved: preserved)
        guard mesh.triangleCount > 0 else { throw TopologyResultExportError.emptyMesh }

        let stem = ProjectExportNaming.sanitizeStem("\(projectName)-topo-opt")
        let url: URL
        if let bundle = projectBundleURL {
            let exports = try ProjectExportNaming.exportsDirectory(projectBundleURL: bundle, category: .topologyOptimization)
            url = ProjectExportNaming.nextVersionedURL(directory: exports, stem: stem, ext: "stl")
        } else {
            let panel = NSSavePanel()
            panel.title = L("Export optimized STL")
            panel.nameFieldStringValue = "\(stem)_v001.stl"
            panel.allowedContentTypes = [UTType(filenameExtension: "stl")].compactMap { $0 }
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let chosen = panel.url else {
                throw TopologyResultExportError.cancelled
            }
            url = chosen
        }
        try STLMeshPrep.writeBinarySTL(mesh: mesh, to: url)
        return url
    }

    /// 3MF names its unit (millimetres), so other programs cannot misread the size.
    @MainActor
    static func export3MF(
        designSpace: VoxelSolid,
        densities: [Float],
        projectBundleURL: URL?,
        projectName: String,
        smoothing: TopologySurfaceSmoothing = .strong,
        field: [Float]? = nil,
        preserved: TopologyPreservedFaces? = nil
    ) throws -> URL {
        let solid = keptSolid(designSpace: designSpace, densities: densities)
        let mesh = try smoothedShellMesh(from: solid, preserving: designSpace, smoothing: smoothing, field: field, preserved: preserved)
        guard mesh.triangleCount > 0 else { throw TopologyResultExportError.emptyMesh }
        let stem = ProjectExportNaming.sanitizeStem("\(projectName)-topo-opt")
        let url: URL
        if let bundle = projectBundleURL {
            let exports = try ProjectExportNaming.exportsDirectory(projectBundleURL: bundle, category: .topologyOptimization)
            url = ProjectExportNaming.nextVersionedURL(directory: exports, stem: stem, ext: "3mf")
        } else {
            let panel = NSSavePanel()
            panel.title = L("Export 3MF")
            panel.nameFieldStringValue = "\(stem)_v001.3mf"
            panel.allowedContentTypes = [UTType(filenameExtension: "3mf")].compactMap { $0 }
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let chosen = panel.url else { throw TopologyResultExportError.cancelled }
            url = chosen
        }
        try GenerativeDesignExport.threeMFData(mesh: mesh, name: projectName).write(to: url, options: .atomic)
        return url
    }

    // MARK: - Mesh helpers

    private static func lengthSquared(_ v: SIMD3<Float>) -> Float {
        v.x * v.x + v.y * v.y + v.z * v.z
    }

    private static func weldVertices(_ mesh: STLMesh, tolerance: Float) -> STLMesh {
        let tol2 = max(tolerance * tolerance, 1e-12)
        var unique: [SIMD3<Float>] = []
        unique.reserveCapacity(mesh.vertices.count / 9)
        var remap: [Int] = []
        remap.reserveCapacity(mesh.vertices.count / 3)

        let cell = max(tolerance * 2, 1e-4)
        var buckets: [Int: [Int]] = [:]
        func hkey(_ p: SIMD3<Float>) -> Int {
            let ix = Int(floor(Double(p.x) / Double(cell)))
            let iy = Int(floor(Double(p.y) / Double(cell)))
            let iz = Int(floor(Double(p.z) / Double(cell)))
            return (iz &* 73856093) ^ (iy &* 19349663) ^ (ix &* 83492791)
        }

        for i in stride(from: 0, to: mesh.vertices.count, by: 3) {
            let p = SIMD3(mesh.vertices[i], mesh.vertices[i + 1], mesh.vertices[i + 2])
            let ix0 = Int(floor(Double(p.x) / Double(cell)))
            let iy0 = Int(floor(Double(p.y) / Double(cell)))
            let iz0 = Int(floor(Double(p.z) / Double(cell)))
            var found: Int?
            outer: for dz in -1...1 {
                for dy in -1...1 {
                    for dx in -1...1 {
                        let k = ((iz0 + dz) &* 73856093) ^ ((iy0 + dy) &* 19349663) ^ ((ix0 + dx) &* 83492791)
                        guard let list = buckets[k] else { continue }
                        for ui in list where lengthSquared(unique[ui] - p) <= tol2 {
                            found = ui
                            break outer
                        }
                    }
                }
            }
            if let found {
                remap.append(found)
            } else {
                let ui = unique.count
                unique.append(p)
                buckets[hkey(p), default: []].append(ui)
                remap.append(ui)
            }
        }

        var indices: [UInt32] = []
        indices.reserveCapacity(mesh.indices.count)
        for idx in mesh.indices {
            indices.append(UInt32(remap[Int(idx)]))
        }

        var verts: [Float] = []
        verts.reserveCapacity(unique.count * 3)
        for p in unique {
            verts.append(contentsOf: [p.x, p.y, p.z])
        }
        return STLMesh(boundingBox: mesh.boundingBox, vertices: verts, indices: indices)
    }

}
