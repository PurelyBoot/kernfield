//
//  PrintSetupTransfer.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// Moves loads, supports and preserved faces from the design part to the same
/// places on its printed counterpart.
struct PrintSetupTransfer {
    typealias V3 = SIMD3<Double>
    private let design: STLMesh
    /// Size of the print relative to the design; `design` already has it.
    private let scale: Double
    private let centers: [V3], normals: [V3], areas: [Double]
    /// Largest distance between a face and the stairs of the printed surface [mm].
    private let reach: Double
    private var known: [UUID: FEMFaceRegion?] = [:]
    /// Names of loads and supports whose face was not printed.
    private(set) var lost: [String] = []

    init(design: STLMesh, printed: STLMesh, cell: Double, scale: Double = 1) {
        self.design = design.scaled(by: scale)
        self.scale = scale
        reach = cell
        var centers: [V3] = [], normals: [V3] = [], areas: [Double] = []
        for i in 0..<printed.triangleCount {
            let p = Self.corners(printed, i), n = simd_cross(p[1] - p[0], p[2] - p[0]), l = simd_length(n)
            centers.append((p[0] + p[1] + p[2]) / 3); normals.append(l > 0 ? n / l : .zero); areas.append(l / 2)
        }
        self.centers = centers; self.normals = normals; self.areas = areas
    }

    private static func corners(_ mesh: STLMesh, _ triangle: Int) -> [V3] {
        (0..<3).map { k in
            let v = 3 * Int(mesh.indices[3 * triangle + k])
            return V3(Double(mesh.vertices[v]), Double(mesh.vertices[v + 1]), Double(mesh.vertices[v + 2]))
        }
    }

    /// Points on a picked face, for finding the position of the print.
    static func points(on region: FEMFaceRegion, of mesh: STLMesh) -> [V3] {
        region.triangleIndices.filter { $0 >= 0 && $0 < mesh.triangleCount }.map { let p = corners(mesh, $0); return (p[0] + p[1] + p[2]) / 3 }
    }

    mutating func region(_ old: FEMFaceRegion) -> FEMFaceRegion? {
        if let found = known[old.id] { return found }
        var points: [V3] = [], triangles: [SIMD3<Int>] = []
        for t in old.triangleIndices where t >= 0 && t < design.triangleCount {
            triangles.append(SIMD3(points.count, points.count + 1, points.count + 2))
            points += Self.corners(design, t)
        }
        guard !triangles.isEmpty else { known[old.id] = .some(nil); return nil }
        let locator = TriangleLocator(points, triangles, cell: max(2 * reach, 1))
        let low = points.reduce(points[0], simd_min) - reach, high = points.reduce(points[0], simd_max) + reach
        var hits: [Int] = [], area = 0.0
        for (i, p) in centers.enumerated() where all(p .>= low) && all(p .<= high) {
            let near = locator.nearest(p, within: reach)
            guard near.triangle >= 0, near.distance <= 0.9 * reach else { continue }
            let along = simd_dot(normals[i], locator.normals[near.triangle])
            guard along > 0.5 else { continue }
            hits.append(i); area += areas[i] * along
        }
        var new = old
        new.cadFaceReference = nil
        new.cadFaceReferences = nil
        new.triangleIndices = hits
        new.area = area
        new.centroidX *= scale; new.centroidY *= scale; new.centroidZ *= scale
        let result = hits.count >= 2 && area > 0.05 * old.area * scale * scale ? new : nil
        known[old.id] = .some(result)
        return result
    }

    /// Loads and supports on their printed faces; bolts and bearings need the
    /// exact faces of a CAD part and are left out.
    mutating func settings(_ old: FEMAnalysisSettings, cell: Double) -> FEMAnalysisSettings {
        var s = old
        for bolt in old.bolts { lost.append(bolt.name) }
        for bearing in old.bearings { lost.append(bearing.name) }
        s.bolts = []; s.bearings = []; s.bodies = []; s.contact = .init(); s.cfdPressureLoad = nil
        s.tetMesh.refinements = []
        s.meshMethod = .voxel
        s.elementOrder = .first
        s.coordinateSystems = old.coordinateSystems.map { item in
            var item = item
            item.originX *= scale; item.originY *= scale; item.originZ *= scale
            item.fittedRadiusMillimetres = item.fittedRadiusMillimetres.map { $0 * scale }
            return item
        }
        s.rotation = scaled(old.rotation)
        s.elementSizeMillimetres = (cell * 100).rounded(.up) / 100
        s.surfaceLoads = loads(old.surfaceLoads)
        s.surfaceMoments = moments(old.surfaceMoments)
        s.surfaceSupports = supports(old.surfaceSupports)
        s.loadCases = old.loadCases.map { item in
            var item = item
            item.rotation = scaled(item.rotation)
            item.surfaceLoads = loads(item.surfaceLoads); item.surfaceMoments = moments(item.surfaceMoments); item.surfaceSupports = supports(item.surfaceSupports)
            return item
        }
        var seen = Set<String>()
        lost = lost.filter { seen.insert($0).inserted }
        return s
    }

    private func scaled(_ rotation: FEMRotationLoad?) -> FEMRotationLoad? {
        guard var item = rotation else { return nil }
        item.originX *= scale; item.originY *= scale; item.originZ *= scale
        return item
    }

    private mutating func loads(_ items: [FEMSurfaceLoad]) -> [FEMSurfaceLoad] {
        items.compactMap { item in
            var item = item
            guard let region = region(item.region) else { lost.append(item.name); return nil }
            item.region = region
            item.applicationRadiusMillimetres = item.applicationRadiusMillimetres.map { $0 * scale }
            return item
        }
    }

    private mutating func moments(_ items: [FEMSurfaceMoment]) -> [FEMSurfaceMoment] {
        items.compactMap { item in
            var item = item
            guard let region = region(item.region) else { lost.append(item.name); return nil }
            item.region = region
            item.axisOriginX = item.axisOriginX.map { $0 * scale }
            item.axisOriginY = item.axisOriginY.map { $0 * scale }
            item.axisOriginZ = item.axisOriginZ.map { $0 * scale }
            return item
        }
    }

    private mutating func supports(_ items: [FEMSurfaceSupport]) -> [FEMSurfaceSupport] {
        items.compactMap { item in
            var item = item
            guard let region = region(item.region) else { lost.append(L("Support")); return nil }
            item.region = region
            return item
        }
    }

    mutating func regions(_ items: [FEMFaceRegion]) -> [FEMFaceRegion] { items.compactMap { region($0) } }
}

extension FEMAnalysisSettings {
    /// Every face with a load or a support, over all load cases.
    var allLoadedRegions: [FEMFaceRegion] {
        var out = surfaceLoads.map(\.region) + surfaceMoments.map(\.region) + surfaceSupports.map(\.region)
        for item in loadCases { out += item.surfaceLoads.map(\.region) + item.surfaceMoments.map(\.region) + item.surfaceSupports.map(\.region) }
        out += bearings.map(\.region) + bolts.flatMap { [$0.headRegion, $0.threadRegion] }
        var seen = Set<UUID>()
        return out.filter { seen.insert($0.id).inserted }
    }
}
