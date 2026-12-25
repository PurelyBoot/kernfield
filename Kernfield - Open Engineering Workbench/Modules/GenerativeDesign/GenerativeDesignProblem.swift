//
//  GenerativeDesignProblem.swift
//  Kernfield - Open Engineering Workbench
//
//  Turns the FEM case (voxel design space, face loads, supports, moments,
//  preserve faces) into a structured-grid problem for the voxel solver.
//

import Foundation
import simd

enum GenerativeDesignError: LocalizedError, Equatable {
    case noDesignSpace
    case emptyDesignSpace
    case missingMaterial
    case noLoads
    case noSupports
    case unmappedRegion(String)

    var errorDescription: String? {
        switch self {
        case .noDesignSpace:
            return L("No design-space voxels. Import a geometry and create a FEM case (voxel mesh) first.")
        case .emptyDesignSpace:
            return L("The design space is empty.")
        case .missingMaterial:
            return L("Select a FEM material with Young's modulus first (FEM → Setup).")
        case .noLoads:
            return L("Define at least one surface load or moment in FEM → Setup. Self-weight alone is not used by the optimiser.")
        case .noSupports:
            return L("Define a support in FEM → Setup (or enable “fix min-Z”). Without supports the part is free to move.")
        case .unmappedRegion(let name):
            return L("\(name) does not touch the design-space voxels. Pick the face again or refine the voxel size.")
        }
    }
}

/// FEM boundary conditions in the form the generative design needs.
struct GenerativeDesignInput: Sendable {
    struct Load: Sendable {
        var name: String
        var region: FEMFaceRegion
        /// Total force [N].
        var force: SIMD3<Double>
        var radiusMillimetres: Double?
    }

    struct Support: Sendable {
        var name: String
        var region: FEMFaceRegion
        var normalOnly: Bool
    }

    struct Moment: Sendable {
        var name: String
        var region: FEMFaceRegion
        var axis: SIMD3<Double>
        var newtonMetres: Double
    }

    /// Loads that act together; several cases act one after the other.
    struct LoadCase: Sendable {
        var id = UUID()
        var name: String
        var weight = 1.0
        var loads: [Load] = []
        var supports: [Support] = []
        var moments: [Moment] = []
        var fixMinZ = false
    }

    var designSpace: VoxelSolid
    var stlMesh: STLMesh?
    /// Used when `loadCases` is empty.
    var loads: [Load] = []
    var supports: [Support] = []
    var moments: [Moment] = []
    var preserveRegions: [FEMFaceRegion] = []
    var fixMinZ = false
    var youngsModulusPa: Double
    var poissonsRatio: Double
    var densityKgM3: Double
    var yieldStrengthPa: Double?
    /// Printed parts: stiffness and strength across the layers ÷ within a layer.
    var layerStiffnessRatio: Double?
    var layerStrengthRatio: Double?
    var loadCases: [LoadCase] = []

    var allCases: [LoadCase] {
        loadCases.isEmpty ? [LoadCase(name: L("Current loads"), loads: loads, supports: supports, moments: moments, fixMinZ: fixMinZ)] : loadCases
    }

    /// Faces of all cases that must stay solid.
    var boundaryRegions: [FEMFaceRegion] {
        var result: [FEMFaceRegion] = []
        for item in allCases {
            let regions = item.loads.filter { $0.radiusMillimetres == nil }.map(\.region) + item.supports.map(\.region) + item.moments.map(\.region)
            for region in regions where !result.contains(where: { $0.triangleIndices == region.triangleIndices }) { result.append(region) }
        }
        return result
    }

    init(designSpace: VoxelSolid, stlMesh: STLMesh?, youngsModulusPa: Double, poissonsRatio: Double, densityKgM3: Double, yieldStrengthPa: Double? = nil) {
        self.designSpace = designSpace
        self.stlMesh = stlMesh
        self.youngsModulusPa = youngsModulusPa
        self.poissonsRatio = poissonsRatio
        self.densityKgM3 = densityKgM3
        self.yieldStrengthPa = yieldStrengthPa
    }

    init(designSpace: VoxelSolid, stlMesh: STLMesh?, fem: FEMAnalysisSettings, material: EngineeringMaterial, preserveRegions: [FEMFaceRegion]) {
        self.init(designSpace: designSpace, stlMesh: stlMesh, youngsModulusPa: material.youngsModulusPa,
                  poissonsRatio: material.poissonsRatio, densityKgM3: material.densityKgM3, yieldStrengthPa: material.yieldStrengthPa)
        if let e = material.youngsModulusDirectionalPa, let across = e.v3 { layerStiffnessRatio = across / (e.v1 ?? material.youngsModulusPa) }
        if let s = material.tensileStrengthDirectionalPa, let across = s.v3, let within = s.v1 ?? material.ultimateTensileStrengthPa, within > 0 {
            layerStrengthRatio = across / within
        }
        loadCases = fem.includedLoadCases.map { Self.loadCase($0, systems: fem.coordinateSystems) }
        self.preserveRegions = preserveRegions
    }

    private static func loadCase(_ item: FEMLoadCase, systems: [FEMCoordinateSystem]) -> LoadCase {
        let loads = item.surfaceLoads.map { load -> Load in
            let f = load.forceVectorNewtons(coordinateSystems: systems)
            return Load(name: load.name, region: load.region, force: SIMD3(f.0, f.1, f.2), radiusMillimetres: load.applicationRadiusMillimetres)
        }
        let supports = item.surfaceSupports.map { Support(name: $0.name, region: $0.region, normalOnly: $0.restraint == .fixedNormal) }
        let moments = item.surfaceMoments.map { moment -> Moment in
            let axis = moment.resolvedAxis(in: systems)?.axis ?? SIMD3(moment.axisX, moment.axisY, moment.axisZ)
            return Moment(name: moment.name, region: moment.region, axis: axis, newtonMetres: moment.magnitudeNewtonMetres)
        }
        return LoadCase(id: item.id, name: item.name, weight: item.weight, loads: loads, supports: supports, moments: moments, fixMinZ: item.autoFixMinZ)
    }
}

/// The voxel grid problem: geometry in millimetres, solver in SI units.
struct GenerativeDesignDomain: Sendable {
    var grid: VoxelHexGrid
    /// Corner of element (0, 0, 0) [mm].
    var originMillimetres: SIMD3<Double>
    var cellMillimetres: SIMD3<Double>
    /// Elements the optimiser may fill or empty.
    var designable: [Bool]
    /// Elements that stay solid (load, support and preserve faces).
    var passiveSolid: [Bool]
    /// Elements touching a loaded or held node.
    var anchors: [Bool]
    /// Loads of the first case.
    var loads: VoxelHexLoads
    /// Every load case that carries a force.
    var cases: [LoadCase] = []
    /// Coarsening factor applied to the FEM voxel grid.
    var coarsening: Int
    var notes: [String]

    struct LoadCase: Sendable {
        var id: UUID
        var name: String
        var weight: Double
        var loads: VoxelHexLoads
    }

    var dims: SIMD3<Int> { SIMD3(grid.nx, grid.ny, grid.nz) }
    var inMesh: [Bool] { zip(designable, passiveSolid).map { $0 || $1 } }

    func elementCentreMillimetres(_ e: Int) -> SIMD3<Double> {
        let x = e % grid.nx, y = (e / grid.nx) % grid.ny, z = e / (grid.nx * grid.ny)
        return originMillimetres + (SIMD3(Double(x), Double(y), Double(z)) + 0.5) * cellMillimetres
    }

    func voxelSolid(_ solid: [Bool]) -> VoxelSolid {
        VoxelSolid(nx: grid.nx, ny: grid.ny, nz: grid.nz, minX: originMillimetres.x, minY: originMillimetres.y, minZ: originMillimetres.z,
                   dx: cellMillimetres.x, dy: cellMillimetres.y, dz: cellMillimetres.z, solid: solid)
    }

    /// Builds the grid problem. The FEM voxel grid is coarsened by an integer
    /// factor until the design space has at most `maxElements` elements.
    static func build(input: GenerativeDesignInput, settings: GenerativeDesignSettings) throws -> GenerativeDesignDomain {
        guard input.youngsModulusPa > 0, input.poissonsRatio > -1, input.poissonsRatio < 0.5 else { throw GenerativeDesignError.missingMaterial }
        let input = withFittingGrid(input, maxElements: settings.maxElements)
        let fine = input.designSpace
        guard fine.solidCellCount > 0 else { throw GenerativeDesignError.emptyDesignSpace }
        let inputCases = input.allCases
        guard inputCases.contains(where: { !$0.loads.isEmpty || !$0.moments.isEmpty }) else { throw GenerativeDesignError.noLoads }
        guard inputCases.allSatisfy({ !$0.supports.isEmpty || $0.fixMinZ }) else { throw GenerativeDesignError.noSupports }

        let target = max(500, settings.maxElements)
        var factor = 1
        while Double(fine.solidCellCount) / pow(Double(factor), 3) > Double(target)
                || Double(fine.solid.count) / pow(Double(factor), 3) > Double(target) * 6 {
            factor += 1
        }
        let solid = factor == 1 ? fine : coarsen(fine, factor: factor)
        var notes: [String] = []
        if factor > 1 {
            notes.append(String(format: L("Design grid coarsened %d× to %.1f mm cells (%d elements) for the optimisation loop."),
                                factor, solid.effectiveCellMillimetres, solid.solidCellCount))
        }
        let cell = SIMD3(solid.dx, solid.dy, solid.dz)
        let grid = VoxelHexGrid(nx: solid.nx, ny: solid.ny, nz: solid.nz, dx: cell.x * 1e-3, dy: cell.y * 1e-3, dz: cell.z * 1e-3)
        let origin = SIMD3(solid.minX, solid.minY, solid.minZ)

        let bcRegions = input.boundaryRegions + input.preserveRegions
        var passive = TopologyOptimizationPipeline.buildPassiveMask(
            designSpace: solid, regions: bcRegions, stlMesh: input.stlMesh,
            freezeMinZ: false, freezeGravityTop: false, dilateCells: max(0, settings.preserveDilateCells))
        // A load with an application radius keeps its patch solid, not the whole face.
        for load in inputCases.flatMap(\.loads) {
            guard let radius = load.radiusMillimetres else { continue }
            let mask = TopologyOptimizationPipeline.buildPassiveMask(
                designSpace: solid, regions: [load.region], stlMesh: input.stlMesh,
                freezeMinZ: false, freezeGravityTop: false, dilateCells: max(0, settings.preserveDilateCells))
            let centroid = SIMD3(load.region.centroidX, load.region.centroidY, load.region.centroidZ)
            for e in mask.indices where mask[e] {
                let x = e % grid.nx, y = (e / grid.nx) % grid.ny, z = e / (grid.nx * grid.ny)
                let p = origin + (SIMD3(Double(x), Double(y), Double(z)) + 0.5) * cell
                if simd_distance(p, centroid) <= radius + simd_length(cell) { passive[e] = true }
            }
        }
        var designable = solid.solid
        for i in designable.indices where passive[i] { designable[i] = false }

        func centre(_ e: Int) -> SIMD3<Double> {
            let x = e % grid.nx, y = (e / grid.nx) % grid.ny, z = e / (grid.nx * grid.ny)
            return origin + (SIMD3(Double(x), Double(y), Double(z)) + 0.5) * cell
        }
        if !settings.keepOutBoxes.isEmpty {
            var conflicts = 0
            for e in designable.indices where solid.solid[e] {
                let p = centre(e)
                guard settings.keepOutBoxes.contains(where: { $0.contains(p) }) else { continue }
                if passive[e] { conflicts += 1 } else { designable[e] = false }
            }
            if conflicts > 0 {
                notes.append(String(format: L("%d preserved voxels lie inside a keep-out box; the preserved face wins there."), conflicts))
            }
        }

        let inMesh = zip(designable, passive).map { $0 || $1 }
        var anchors = [Bool](repeating: false, count: grid.elementCount)

        // Cases usually share their faces; each face is mapped once.
        var mapped: [(region: [Int], radius: Double?, nodes: [Int])] = []
        /// Exterior nodes of the voxels a face region touches.
        func regionNodes(_ region: FEMFaceRegion, radius: Double?) -> [Int] {
            if let known = mapped.first(where: { $0.radius == radius && $0.region == region.triangleIndices }) { return known.nodes }
            var mask = TopologyOptimizationPipeline.buildPassiveMask(
                designSpace: solid, regions: [region], stlMesh: input.stlMesh,
                freezeMinZ: false, freezeGravityTop: false, dilateCells: 0)
            if let radius {
                let c = SIMD3(region.centroidX, region.centroidY, region.centroidZ)
                for e in mask.indices where mask[e] && simd_distance(centre(e), c) > radius + simd_length(cell) * 0.5 { mask[e] = false }
            }
            var nodes = Set<Int>()
            var fallback = Set<Int>()
            for e in mask.indices where mask[e] && inMesh[e] {
                let x = e % grid.nx, y = (e / grid.nx) % grid.ny, z = e / (grid.nx * grid.ny)
                let corners = grid.elementNodes(e)
                fallback.formUnion(corners)
                // Six faces: (axis, side) → its four corners in local order.
                let faces: [(SIMD3<Int>, [Int])] = [
                    ([-1, 0, 0], [0, 3, 4, 7]), ([1, 0, 0], [1, 2, 5, 6]),
                    ([0, -1, 0], [0, 1, 4, 5]), ([0, 1, 0], [2, 3, 6, 7]),
                    ([0, 0, -1], [0, 1, 2, 3]), ([0, 0, 1], [4, 5, 6, 7]),
                ]
                for (offset, local) in faces {
                    let nx = x + offset.x, ny = y + offset.y, nz = z + offset.z
                    let outside = nx < 0 || ny < 0 || nz < 0 || nx >= grid.nx || ny >= grid.ny || nz >= grid.nz
                        || !inMesh[grid.element(nx, ny, nz)]
                    if outside { for a in local { nodes.insert(corners[a]) } }
                }
                anchors[e] = true
            }
            let found = (nodes.isEmpty ? fallback : nodes).sorted()
            if !region.triangleIndices.isEmpty { mapped.append((region.triangleIndices, radius, found)) }
            return found
        }
        func position(_ n: Int) -> SIMD3<Double> {
            let i = n % (grid.nx + 1), j = (n / (grid.nx + 1)) % (grid.ny + 1), k = n / ((grid.nx + 1) * (grid.ny + 1))
            return origin + SIMD3(Double(i), Double(j), Double(k)) * cell
        }

        var cases: [LoadCase] = []
        for input in inputCases {
            var loads = VoxelHexLoads(grid: grid)
            var anyForce = false
            for load in input.loads {
                let nodes = regionNodes(load.region, radius: load.radiusMillimetres)
                guard !nodes.isEmpty else { throw GenerativeDesignError.unmappedRegion(load.name) }
                let share = load.force / Double(nodes.count)
                for n in nodes { for c in 0..<3 { loads.force[3 * n + c] += share[c] } }
                if simd_length(load.force) > 0 { anyForce = true }
            }
            for moment in input.moments {
                let nodes = regionNodes(moment.region, radius: nil)
                guard !nodes.isEmpty, simd_length(moment.axis) > 0 else { throw GenerativeDesignError.unmappedRegion(moment.name) }
                let axis = simd_normalize(moment.axis)
                let c = SIMD3(moment.region.centroidX, moment.region.centroidY, moment.region.centroidZ)
                let tangents = nodes.map { simd_cross(axis, (position($0) - c) * 1e-3) }
                let sum = tangents.reduce(0) { $0 + simd_length_squared($1) }
                guard sum > 0 else { throw GenerativeDesignError.unmappedRegion(moment.name) }
                // Fᵢ = M (a × rᵢ) / Σ|a × rᵢ|² gives Σ rᵢ × Fᵢ · a = M.
                for (n, t) in zip(nodes, tangents) {
                    let f = t * (moment.newtonMetres / sum)
                    for k in 0..<3 { loads.force[3 * n + k] += f[k] }
                }
                if moment.newtonMetres != 0 { anyForce = true }
            }
            guard anyForce else {
                notes.append(L("Load case “\(input.name)” has no force and was left out."))
                continue
            }

            for support in input.supports {
                let nodes = regionNodes(support.region, radius: nil)
                guard !nodes.isEmpty else { throw GenerativeDesignError.unmappedRegion(support.name) }
                let normal = SIMD3(abs(support.region.normalX), abs(support.region.normalY), abs(support.region.normalZ))
                let dominant = normal.x >= normal.y && normal.x >= normal.z ? 0 : (normal.y >= normal.z ? 1 : 2)
                for n in nodes {
                    if support.normalOnly { loads.fixed[3 * n + dominant] = true } else { for c in 0..<3 { loads.fixed[3 * n + c] = true } }
                }
            }
            if input.fixMinZ, let lowest = (0..<grid.nz).first(where: { z in (0..<grid.nx * grid.ny).contains { inMesh[z * grid.nx * grid.ny + $0] } }) {
                for y in 0..<grid.ny {
                    for x in 0..<grid.nx where inMesh[grid.element(x, y, lowest)] {
                        let e = grid.element(x, y, lowest)
                        for n in grid.elementNodes(e).prefix(4) { for c in 0..<3 { loads.fixed[3 * n + c] = true } }
                        anchors[e] = true
                        // The clamped base layer cannot be optimised away.
                        if designable[e] { designable[e] = false; passive[e] = true }
                    }
                }
            }
            let sideways = L("Only normal supports are defined; the part may still move sideways. Add a fixed support if the solver does not converge.")
            if input.supports.allSatisfy(\.normalOnly) && !input.fixMinZ, !notes.contains(sideways) { notes.append(sideways) }
            cases.append(LoadCase(id: input.id, name: input.name, weight: input.weight, loads: loads))
        }
        guard let first = cases.first else { throw GenerativeDesignError.noLoads }
        guard designable.contains(true) else { throw GenerativeDesignError.emptyDesignSpace }
        return GenerativeDesignDomain(grid: grid, originMillimetres: origin, cellMillimetres: cell, designable: designable,
                                      passiveSolid: passive, anchors: anchors, loads: first.loads, cases: cases, coarsening: factor, notes: notes)
    }

    /// Merges `factor³` blocks; a block is solid when at least half of its cells are.
    /// Merging whole blocks of cells makes the part grow by up to a cell on every
    /// side and overshoots the limit. With the part at hand the grid is built anew
    /// just below the limit; its outer cells end exactly on the part.
    static func withFittingGrid(_ input: GenerativeDesignInput, maxElements: Int) -> GenerativeDesignInput {
        let limit = Double(max(500, maxElements))
        func excess(_ solid: VoxelSolid) -> Double { max(Double(solid.solidCellCount) / limit, Double(solid.solid.count) / (6 * limit)) }
        let start = excess(input.designSpace)
        guard start > 1, let mesh = input.stlMesh else { return input }
        var cell = input.designSpace.effectiveCellMillimetres * cbrt(start) * 1.01
        for _ in 0..<8 {
            guard let solid = try? STLMeshPrep.voxelize(mesh: mesh, cellSizeMillimetres: cell), solid.solidCellCount > 0 else { return input }
            let rest = excess(solid)
            if rest <= 1 {
                var fitted = input
                fitted.designSpace = solid
                return fitted
            }
            cell *= max(1.03, cbrt(rest))
        }
        return input
    }

    static func coarsen(_ solid: VoxelSolid, factor f: Int) -> VoxelSolid {
        let nx = (solid.nx + f - 1) / f, ny = (solid.ny + f - 1) / f, nz = (solid.nz + f - 1) / f
        var out = [Bool](repeating: false, count: nx * ny * nz)
        for z in 0..<nz {
            for y in 0..<ny {
                for x in 0..<nx {
                    var filled = 0, total = 0
                    for kz in (z * f)..<min(solid.nz, z * f + f) {
                        for ky in (y * f)..<min(solid.ny, y * f + f) {
                            for kx in (x * f)..<min(solid.nx, x * f + f) {
                                total += 1
                                if solid.solid[solid.index(kx, ky, kz)] { filled += 1 }
                            }
                        }
                    }
                    out[(z * ny + y) * nx + x] = total > 0 && 2 * filled >= total
                }
            }
        }
        return VoxelSolid(nx: nx, ny: ny, nz: nz, minX: solid.minX, minY: solid.minY, minZ: solid.minZ,
                          dx: solid.dx * Double(f), dy: solid.dy * Double(f), dz: solid.dz * Double(f), solid: out)
    }
}
