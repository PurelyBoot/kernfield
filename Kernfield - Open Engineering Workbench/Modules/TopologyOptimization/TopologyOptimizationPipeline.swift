//
//  TopologyOptimizationPipeline.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

enum TopologyOptimizationError: LocalizedError {
    case noDesignSpace
    case emptyDomain
    case missingYieldStrength
    case missingFEMStress
    /// Bionic run: loads and supports are not joined by the optimised material.
    case disconnected
    /// Not even the full design space keeps a limit.
    case limitOutOfReach(String)
    case alreadyOverAllowable(peakPa: Double, allowablePa: Double, position: SIMD3<Double>, overloadedNodes: Int, totalNodes: Int)

    var errorDescription: String? {
        switch self {
        case .noDesignSpace:
            return L("No design-space voxel solid. Create a FEM case (voxel mesh) first.")
        case .emptyDomain:
            return L("Design space is empty.")
        case .missingYieldStrength:
            return L("Selected FEM material has no yield strength (Rp). Pick a catalog material with Rp, or enter yield in Materials.")
        case .missingFEMStress:
            return L("No FEM von Mises field yet. Run a FEM solve on this geometry first, then Topo-Opt can remove underused material.")
        case .disconnected:
            return L("The optimised material does not connect loads and supports. Allow more volume or a finer grid.")
        case .limitOutOfReach(let text):
            return text
        case .alreadyOverAllowable(let peak, let allow, let position, let overloaded, let total):
            return String(
                format: L("Original FEM peak is %.1f MPa at (%.1f, %.1f, %.1f) mm; allowable is %.1f MPa. %d of %d FEM nodes exceed the allowable. The FEM color legend shows p95, not this peak. Check loads and supports before removing material."),
                peak / 1e6, position.x * 1e3, position.y * 1e3, position.z * 1e3,
                allow / 1e6, overloaded, total
            )
        }
    }
}

struct TopologyOptimizationResult: Sendable {
    var id = UUID()
    /// Binary occupancy per voxel (same layout as `VoxelSolid.solid`).
    var densities: [Float]
    /// Original FEM von Mises at each voxel, before any material was removed.
    var originalStressPa: [Float]
    var solid: VoxelSolid
    /// Achieved solid volume / design-space volume (report only — not the design driver).
    var volumeFractionAchieved: Double
    var allowableStressPa: Double
    /// Original-field stress sampled on retained voxels, not the stress of the proposal.
    var peakStressKeptPa: Double
    var safetyFactor: Double
    var iterations: Int
    var notes: String
    var stopReason: String = ""
    var protectedCellCount: Int = 0
    /// Bionic runs: filtered density whose 0.5 contour is the smooth surface.
    var surfaceField: [Float]? = nil
    /// Bionic runs: von Mises of the proposal itself, per voxel.
    var proposalStressPa: [Float]? = nil
    var bionic: TopologyBionicSummary? = nil
    /// Exact load, support and preserve faces the smooth surface is laid onto.
    var preservedFaces: TopologyPreservedFaces? = nil
}

/// Experimental geometry proposal: peel underused surface voxels using a prior FEM
/// von Mises field. The modified geometry has NOT been structurally validated.
/// Load/support (and min-Z) faces are passive — never peeled.
/// `TopologyBionicOptimizer` is the variant that re-solves in every iteration.
enum TopologyOptimizationPipeline {
    static func run(
        designSpace: VoxelSolid,
        settings: TopologyOptimizationSettings,
        yieldStrengthPa: Double,
        femNodes: [FEMNodalResults.Node],
        loadRegions: [FEMFaceRegion] = [],
        mirrorEqualLoads: Bool = false,
        frozenRegions: [FEMFaceRegion] = [],
        stlMesh: STLMesh? = nil,
        freezeMinZ: Bool = false,
        freezeGravityTop: Bool = false,
        freezeDilateCells: Int = 2,
        onProgress: @escaping @Sendable (String, Double) -> Void
    ) throws -> TopologyOptimizationResult {
        guard designSpace.solidCellCount > 0 else { throw TopologyOptimizationError.emptyDomain }
        guard yieldStrengthPa > 0 else { throw TopologyOptimizationError.missingYieldStrength }

        let stressNodes = femNodes.compactMap { node -> (SIMD3<Double>, Double)? in
            guard let vm = node.vonMises, vm >= 0 else { return nil }
            return (node.position, vm)
        }
        guard !stressNodes.isEmpty else { throw TopologyOptimizationError.missingFEMStress }

        let allowable = settings.allowableStressPa(yieldStrengthPa: yieldStrengthPa)
        let peakFEM = stressNodes.max { $0.1 < $1.1 }!
        if peakFEM.1 > allowable * 1.02 {
            let overloaded = stressNodes.reduce(0) { $0 + ($1.1 > allowable ? 1 : 0) }
            throw TopologyOptimizationError.alreadyOverAllowable(
                peakPa: peakFEM.1, allowablePa: allowable, position: peakFEM.0,
                overloadedNodes: overloaded, totalNodes: stressNodes.count
            )
        }

        onProgress(L("Mapping von Mises onto design voxels…"), 0.12)
        let voxelStress = mapVonMisesToVoxels(designSpace: designSpace, samples: stressNodes)
        // A lattice must not cut directly beside its original high-stress path,
        // even when an older saved project still has a zero protective radius.
        let protectiveRadius = settings.geometryStyle == .stressGuided
            ? settings.filterRadiusMillimetres
            : max(settings.filterRadiusMillimetres, 2 * designSpace.effectiveCellMillimetres)
        let protectedStress = conservativeStressNeighborhood(
            voxelStress,
            designSpace: designSpace,
            radiusMillimetres: protectiveRadius
        )

        onProgress(L("Freezing load/support boundary voxels…"), 0.22)
        let frozen = buildPassiveMask(
            designSpace: designSpace,
            regions: frozenRegions,
            stlMesh: stlMesh,
            freezeMinZ: freezeMinZ,
            freezeGravityTop: freezeGravityTop,
            dilateCells: freezeDilateCells
        )
        let frozenCount = frozen.reduce(0) { $0 + ($1 ? 1 : 0) }
        let mirrorX = mirrorEqualLoads && approximatelyMirroredInX(designSpace, loadRegions: loadRegions)
        let loadCenters = loadRegions.map { SIMD2($0.centroidX, $0.centroidY) }

        onProgress(settings.geometryStyle != .stressGuided ? L("Forming stress-guided lattice…") : L("Peeling underused surface material…"), 0.35)
        let nx = designSpace.nx, ny = designSpace.ny, nz = designSpace.nz
        let count = designSpace.solid.count
        var active = designSpace.solid
        let initialCount = designSpace.solidCellCount
        let utilizationCut = max(0.02, min(0.95, settings.underutilizedThreshold))
        let stressCut = allowable * utilizationCut

        var remaining = initialCount
        var peelPass = 0
        var stopReason = L("Maximum peel passes reached.")
        // Never peel below frozen set size; keep a small design-space floor otherwise.
        let floorCount = max(frozenCount, max(1, Int((Double(initialCount) * 0.05).rounded())))

        while remaining > floorCount && peelPass < max(0, settings.maxIterations) {
            peelPass += 1
            var candidates: [(index: Int, stress: Float, exposure: Int)] = []
            candidates.reserveCapacity(max(64, remaining / 8))
            for i in 0..<count where active[i] {
                if frozen[i] { continue } // passive BC faces stay
                let exp = surfaceExposure(i, active: active, nx: nx, ny: ny, nz: nz)
                guard exp > 0 else { continue }
                let s = protectedStress[i]
                // Only peel clearly underused skin — never high-stress load paths.
                if s < Float(stressCut), !isRequiredLatticeStrut(
                    index: i,
                    designSpace: designSpace,
                    settings: settings,
                    stressFraction: Double(s) / max(stressCut, 1),
                    loadCenters: loadCenters
                ) {
                    candidates.append((i, s, exp))
                }
            }
            if candidates.isEmpty {
                stopReason = frozenCount == initialCount
                    ? L("All cells are protected by load/support or preserve regions. Review those regions and mesh resolution.")
                    : L("No unprotected surface cells lie below the original-stress threshold (including the protective radius).")
                break
            }

            // Lowest stress first; prefer more exposed cells when stress ties.
            candidates.sort {
                if $0.stress != $1.stress { return $0.stress < $1.stress }
                if $0.exposure != $1.exposure { return $0.exposure > $1.exposure }
                return $0.index < $1.index
            }

            // Cap batch so we don't delete an entire soft region in one gulp.
            let batch = min(candidates.count, max(1, remaining / 20), remaining - floorCount)
            // A blocked bridge must not stop removal of every unrelated surface.
            // Bisect failed batches with a bounded number of connectivity checks.
            var checks = 0
            let removed = removeConnectedBatch(Array(candidates.prefix(batch).map(\.index)), active: &active,
                                               original: designSpace.solid, protected: frozen,
                                               nx: nx, ny: ny, nz: nz, checks: &checks)
            guard removed > 0 else {
                stopReason = L("Connectivity protection blocked this batch. No safe removal found within the bounded subdivision search.")
                break
            }
            remaining -= removed

            // Drop debris, but never drop components that carry frozen BC voxels.
            let pruned = prunePreservingFrozen(active, frozen: frozen, nx: nx, ny: ny, nz: nz)
            let keptNow = pruned.reduce(0) { $0 + ($1 ? 1 : 0) }
            if keptNow < remaining {
                active = pruned
                remaining = keptNow
            }

            if peelPass % 3 == 0 {
                let label = settings.geometryStyle != .stressGuided ? L("Forming stress-guided lattice…") : L("Peeling underused material…")
                onProgress(label, min(0.75, 0.35 + Double(peelPass) * 0.02))
            }
        }

        onProgress(L("Preserving boundary components…"), 0.85)
        active = prunePreservingFrozen(active, frozen: frozen, nx: nx, ny: ny, nz: nz)
        // Ensure passive cells that are still in the design space remain solid.
        for i in 0..<count where frozen[i] {
            active[i] = true
        }
        if mirrorX {
            // Only add original material. Mirror the retained side so a greedy
            // peel order or tiny FEM differences cannot create unlike struts.
            for z in 0..<nz {
                for y in 0..<ny {
                    for x in 0..<(nx / 2) {
                        let a = designSpace.index(x, y, z)
                        let b = designSpace.index(nx - 1 - x, y, z)
                        if designSpace.solid[a] && designSpace.solid[b] && (active[a] || active[b]) {
                            active[a] = true
                            active[b] = true
                        }
                    }
                }
            }
        }
        let kept = active.reduce(0) { $0 + ($1 ? 1 : 0) }
        guard kept > 0 else { throw TopologyOptimizationError.emptyDomain }

        var densities = [Float](repeating: 0, count: count)
        var peakKept: Float = 0
        for i in 0..<count where active[i] {
            densities[i] = 1
            peakKept = max(peakKept, voxelStress[i])
        }
        let achieved = Double(kept) / Double(max(initialCount, 1))
        if remaining <= floorCount { stopReason = L("Minimum retained volume / protected-cell floor reached.") }
        let massSaved = 1.0 - achieved
        let freezeNote = frozenCount > 0
            ? String(format: L(" · froze %d BC voxels"), frozenCount)
            : L(" · no BC faces frozen")
        let geometryNote: String
        if settings.geometryStyle != .stressGuided {
            geometryNote = String(format: L(" · adaptive %@ openings with ≥%.1f mm struts%@"),
                                  settings.geometryStyle == .triangular ? L("triangular") : L("circular"),
                                  settings.latticeStrutMillimetres,
                                  mirrorX ? L(" · mirrored X layout") : "")
        } else {
            geometryNote = L(" · freeform stress-guided removal")
        }
        return TopologyOptimizationResult(
            densities: densities,
            originalStressPa: voxelStress,
            solid: designSpace,
            volumeFractionAchieved: achieved,
            allowableStressPa: allowable,
            peakStressKeptPa: Double(peakKept),
            safetyFactor: settings.safetyFactor,
            iterations: peelPass,
            notes: String(
                format: L("Unvalidated proposal — removed ~%.0f%% volume where original σ (including a %.1f mm protective neighborhood) < %.0f%% of reference (yield/SF)%@. New stresses require a new mesh and FEM solve."),
                massSaved * 100,
                min(max(0, protectiveRadius), 4 * designSpace.effectiveCellMillimetres),
                utilizationCut * 100,
                freezeNote + geometryNote
            ),
            stopReason: stopReason,
            protectedCellCount: frozenCount,
            preservedFaces: TopologyPreservedFaces(mesh: stlMesh, regions: frozenRegions)
        )
    }

    /// Keep a continuous triangular line network or material around circular
    /// apertures. Spacing follows the minimum strut width; higher-stress local
    /// areas use smaller apertures while frozen and high-stress cells stay solid.
    static func isRequiredLatticeStrut(
        index: Int,
        designSpace: VoxelSolid,
        settings: TopologyOptimizationSettings,
        stressFraction: Double = 0,
        loadCenters: [SIMD2<Double>] = []
    ) -> Bool {
        guard settings.geometryStyle == .triangular || settings.geometryStyle == .circular else { return false }
        let voxel = max(designSpace.effectiveCellMillimetres, 1e-9)
        let minWidth = max(settings.latticeStrutMillimetres, voxel * 2)
        let nearPeriod = max(minWidth * 5, voxel * 6)
        let utilization = min(1, max(0, stressFraction))
        let width = minWidth * (1 + utilization)
        let x = index % designSpace.nx
        let y = (index / designSpace.nx) % designSpace.ny
        let px = designSpace.minX + (Double(x) + 0.5) * designSpace.dx
        let py = designSpace.minY + (Double(y) + 0.5) * designSpace.dy
        let period: Double
        if loadCenters.isEmpty {
            period = nearPeriod
        } else {
            let distance = loadCenters.map { hypot(px - $0.x, py - $0.y) }.min() ?? 0
            let span = max(Double(designSpace.nx) * designSpace.dx,
                           Double(designSpace.ny) * designSpace.dy)
            let t = min(1, max(0, (distance - nearPeriod) / max(span * 0.45, nearPeriod)))
            let smooth = t * t * (3 - 2 * t)
            period = nearPeriod * (1 + 1.4 * smooth)
        }
        func distanceToLine(_ coordinate: Double) -> Double {
            let remainder = abs(coordinate.truncatingRemainder(dividingBy: period))
            return min(remainder, period - remainder)
        }
        switch settings.geometryStyle {
        case .stressGuided, .bionic:
            return false
        case .triangular:
            let d0 = distanceToLine(px)
            let d1 = distanceToLine(0.5 * px + sqrt(3) * 0.5 * py)
            let d2 = distanceToLine(-0.5 * px + sqrt(3) * 0.5 * py)
            return min(d0, d1, d2) <= width * 0.5
        case .circular:
            let row = (py / period).rounded()
            let stagger = Int(row).isMultiple(of: 2) ? 0.0 : period * 0.5
            let cx = ((px - stagger) / period).rounded() * period + stagger
            let cy = row * period
            let radius = max(voxel, (period - minWidth) * 0.5 * (1 - 0.35 * utilization))
            let dx = px - cx, dy = py - cy
            return dx * dx + dy * dy >= radius * radius
        }
    }

    /// Detect a nearly symmetric design with mirrored load locations. This is
    /// intentionally opt-in through loadRegions; asymmetric force layouts stay free.
    static func approximatelyMirroredInX(_ solid: VoxelSolid, loadRegions: [FEMFaceRegion]) -> Bool {
        guard loadRegions.count >= 2 else { return false }
        let nx = solid.nx, ny = solid.ny, nz = solid.nz
        let centerX = solid.minX + Double(nx) * solid.dx * 0.5
        let tolerance = max(2 * solid.effectiveCellMillimetres, 1)
        for region in loadRegions {
            let mirroredX = 2 * centerX - region.centroidX
            guard loadRegions.contains(where: {
                hypot($0.centroidX - mirroredX, $0.centroidY - region.centroidY) <= tolerance
            }) else { return false }
        }
        var mismatch = 0
        var occupied = 0
        for z in 0..<nz {
            for y in 0..<ny {
                for x in 0..<nx {
                    let i = solid.index(x, y, z)
                    let mirrored = solid.index(nx - 1 - x, y, z)
                    if solid.solid[i] { occupied += 1 }
                    if solid.solid[i] != solid.solid[mirrored] { mismatch += 1 }
                }
            }
        }
        return occupied > 0 && Double(mismatch) / Double(occupied) < 0.02
    }

    /// Shell of kept voxels colored by original FEM stress utilization, never predicted new stress.
    static func previewMesh(from result: TopologyOptimizationResult, threshold: Float = 0.5, smoothing: TopologySurfaceSmoothing = .off, original: Bool = false) throws -> ResultsMeshData {
        try previewSurface(from: result, threshold: threshold, smoothing: smoothing, original: original).mesh
    }

    /// Preview mesh plus the volume deviation of the smooth surface from the kept voxels.
    /// The part itself with faces small enough to carry the colours; nil when it is
    /// not the part this domain was made from.
    private static func exactOriginal(_ part: STLMesh, on solid: VoxelSolid) -> STLMesh? {
        var low = SIMD3<Int>(repeating: .max), high = SIMD3<Int>(repeating: -1)
        for z in 0..<solid.nz { for y in 0..<solid.ny { for x in 0..<solid.nx where solid.solid[solid.index(x, y, z)] {
            low = simd_min(low, SIMD3(x, y, z)); high = simd_max(high, SIMD3(x, y, z))
        } } }
        guard high.x >= 0 else { return nil }
        let cell = SIMD3(solid.dx, solid.dy, solid.dz), origin = SIMD3(solid.minX, solid.minY, solid.minZ), b = part.boundingBox
        let first = origin + cell * SIMD3<Double>(low), last = origin + cell * SIMD3<Double>(high &+ 1)
        guard (abs(first - SIMD3(b.minX, b.minY, b.minZ)) / cell).max() < 1.6, (abs(last - SIMD3(b.maxX, b.maxY, b.maxZ)) / cell).max() < 1.6,
              !FEMPartSurface.isStepped(part, cell: SIMD3<Float>(cell)) else { return nil }
        let fine = FEMResultDisplay.refined(FEMResultDisplay.welded(part), edge: Float(cell.max() / 1000))
        return STLMesh(boundingBox: b, vertices: fine.vertices.flatMap { [$0.x * 1000, $0.y * 1000, $0.z * 1000] }, indices: fine.indices)
    }

    static func previewSurface(from result: TopologyOptimizationResult, threshold: Float = 0.5, smoothing: TopologySurfaceSmoothing = .off, original: Bool = false, part: STLMesh? = nil) throws -> (mesh: ResultsMeshData, volumeDeviation: Double?) {
        var mask = result.solid
        for i in 0..<mask.solid.count {
            mask.solid[i] = result.solid.solid[i] && (original || result.densities[i] >= threshold)
        }
        let shell: STLMesh
        var deviation: Double?
        if smoothing == .off {
            shell = try GCodeToolpathReconstructor.voxelShellSTL(mask)
        } else if original, let part, let exact = exactOriginal(part, on: result.solid) {
            shell = exact
        } else {
            let surface = try TopologySmoothSurface.build(from: mask, original: result.solid, smoothing: smoothing, field: original ? nil : result.surfaceField,
                                                          preserved: result.preservedFaces)
            shell = surface.mesh
            deviation = surface.volumeDeviation
        }
        let solid = result.solid
        let stress = original ? result.originalStressPa : (result.proposalStressPa ?? result.originalStressPa)
        var scalars = [Float](repeating: 0, count: shell.vertices.count / 3)
        for vi in 0..<scalars.count {
            let px = Double(shell.vertices[vi * 3])
            let py = Double(shell.vertices[vi * 3 + 1])
            let pz = Double(shell.vertices[vi * 3 + 2])
            let ix = min(solid.nx - 1, max(0, Int(floor((px - solid.minX) / solid.dx))))
            let iy = min(solid.ny - 1, max(0, Int(floor((py - solid.minY) / solid.dy))))
            let iz = min(solid.nz - 1, max(0, Int(floor((pz - solid.minZ) / solid.dz))))
            var localMax: Float = 0
            for dz in -1...0 {
                for dy in -1...0 {
                    for dx in -1...0 {
                        let x = ix + dx, y = iy + dy, z = iz + dz
                        guard x >= 0, y >= 0, z >= 0 else { continue }
                        let j = solid.index(x, y, z)
                        if mask.solid[j] {
                            localMax = max(localMax, stress[j])
                        }
                    }
                }
            }
            scalars[vi] = localMax / Float(max(result.allowableStressPa, 1))
        }
        let mesh = ResultsMeshData(
            vertices: stride(from: 0, to: shell.vertices.count, by: 3).map {
                SIMD3(shell.vertices[$0], shell.vertices[$0 + 1], shell.vertices[$0 + 2])
            },
            displacements: nil,
            scalars: scalars,
            indices: shell.indices,
            scalarLabel: !original && result.proposalStressPa != nil ? L("Proposal σ / σallow") : L("Original σ / σallow"),
            scalarUnit: "—",
            minScalar: 0,
            maxScalar: 1,
            colormapStyle: .sequential
        )
        return (mesh, deviation)
    }

    static func removeConnectedBatch(_ indices: [Int], active: inout [Bool], original: [Bool],
                                     protected: [Bool], nx: Int, ny: Int, nz: Int, checks: inout Int) -> Int {
        guard !indices.isEmpty, checks < 32 else { return 0 }
        checks += 1
        let prior = active
        for i in indices { active[i] = false }
        if preservesProtectedConnectivity(original: original, candidate: active, protected: protected, nx: nx, ny: ny, nz: nz) {
            return indices.count
        }
        active = prior
        guard indices.count > 1 else { return 0 }
        let middle = indices.count / 2
        let first = removeConnectedBatch(Array(indices[..<middle]), active: &active, original: original, protected: protected, nx: nx, ny: ny, nz: nz, checks: &checks)
        return first + removeConnectedBatch(Array(indices[middle...]), active: &active, original: original, protected: protected, nx: nx, ny: ny, nz: nz, checks: &checks)
    }

    /// Repeated 6-neighbor max dilation approximates a Manhattan-distance protection zone.
    /// It can only prevent removal; it never lowers stress or predicts stress redistribution.
    static func conservativeStressNeighborhood(
        _ stress: [Float],
        designSpace: VoxelSolid,
        radiusMillimetres: Double
    ) -> [Float] {
        // Smallest cell edge: voxel cells are not always cubic (size/round(size/cell)
        // per axis). Counting steps with the largest edge left the zone shorter than
        // the requested radius along the finer axes.
        let pitch = max(min(designSpace.dx, designSpace.dy, designSpace.dz), 1e-9)
        let steps = min(4, max(0, Int(ceil(radiusMillimetres / pitch))))
        guard steps > 0 else { return stress }
        let nx = designSpace.nx, ny = designSpace.ny, nz = designSpace.nz
        var current = stress
        for _ in 0..<steps {
            var next = current
            for z in 0..<nz {
                for y in 0..<ny {
                    for x in 0..<nx {
                        let i = designSpace.index(x, y, z)
                        guard designSpace.solid[i] else { continue }
                        if x > 0 { next[i] = max(next[i], current[designSpace.index(x - 1, y, z)]) }
                        if x + 1 < nx { next[i] = max(next[i], current[designSpace.index(x + 1, y, z)]) }
                        if y > 0 { next[i] = max(next[i], current[designSpace.index(x, y - 1, z)]) }
                        if y + 1 < ny { next[i] = max(next[i], current[designSpace.index(x, y + 1, z)]) }
                        if z > 0 { next[i] = max(next[i], current[designSpace.index(x, y, z - 1)]) }
                        if z + 1 < nz { next[i] = max(next[i], current[designSpace.index(x, y, z + 1)]) }
                    }
                }
            }
            current = next
        }
        return current
    }

    // MARK: - Stress → voxel

    /// FEM nodes are in metres; voxel grid is in millimetres.
    static func mapVonMisesToVoxels(
        designSpace: VoxelSolid,
        samples: [(SIMD3<Double>, Double)]
    ) -> [Float] {
        let nx = designSpace.nx, ny = designSpace.ny, nz = designSpace.nz
        var out = [Float](repeating: 0, count: designSpace.solid.count)
        guard !samples.isEmpty else { return out }

        // Build a coarse hash grid in millimetres for nearest-neighbor lookup.
        let cell = max(designSpace.effectiveCellMillimetres, 1e-3)
        var buckets: [Int: [(SIMD3<Double>, Double)]] = [:]
        func key(_ pMm: SIMD3<Double>) -> Int {
            let ix = Int(floor(pMm.x / cell))
            let iy = Int(floor(pMm.y / cell))
            let iz = Int(floor(pMm.z / cell))
            return (iz &* 73856093) ^ (iy &* 19349663) ^ (ix &* 83492791)
        }
        for (posM, vm) in samples {
            let pMm = SIMD3(posM.x * 1000, posM.y * 1000, posM.z * 1000)
            buckets[key(pMm), default: []].append((pMm, vm))
        }

        for z in 0..<nz {
            for y in 0..<ny {
                for x in 0..<nx {
                    let i = designSpace.index(x, y, z)
                    guard designSpace.solid[i] else { continue }
                    let cx = designSpace.minX + (Double(x) + 0.5) * designSpace.dx
                    let cy = designSpace.minY + (Double(y) + 0.5) * designSpace.dy
                    let cz = designSpace.minZ + (Double(z) + 0.5) * designSpace.dz
                    let center = SIMD3(cx, cy, cz)

                    var bestVM = 0.0
                    var bestDist = Double.greatestFiniteMagnitude
                    let ix0 = Int(floor(cx / cell))
                    let iy0 = Int(floor(cy / cell))
                    let iz0 = Int(floor(cz / cell))
                    for dz in -1...1 {
                        for dy in -1...1 {
                            for dx in -1...1 {
                                let k = ((iz0 + dz) &* 73856093) ^ ((iy0 + dy) &* 19349663) ^ ((ix0 + dx) &* 83492791)
                                guard let list = buckets[k] else { continue }
                                for (p, vm) in list {
                                    let d = simd_length_squared(p - center)
                                    if d < bestDist {
                                        bestDist = d
                                        bestVM = vm
                                    }
                                }
                            }
                        }
                    }
                    if bestDist == .greatestFiniteMagnitude {
                        for (p, vm) in samples {
                            let pMm = SIMD3(p.x * 1000, p.y * 1000, p.z * 1000)
                            let d = simd_length_squared(pMm - center)
                            if d < bestDist {
                                bestDist = d
                                bestVM = vm
                            }
                        }
                    }
                    out[i] = Float(bestVM)
                }
            }
        }
        return out
    }

    // MARK: - Connectivity helpers

    private static func surfaceExposure(
        _ index: Int,
        active: [Bool],
        nx: Int,
        ny: Int,
        nz: Int
    ) -> Int {
        let x = index % nx
        let y = (index / nx) % ny
        let z = index / (nx * ny)
        var exp = 0
        let neighbors = [(x - 1, y, z), (x + 1, y, z), (x, y - 1, z), (x, y + 1, z), (x, y, z - 1), (x, y, z + 1)]
        for (xx, yy, zz) in neighbors {
            if xx < 0 || yy < 0 || zz < 0 || xx >= nx || yy >= ny || zz >= nz {
                exp += 1
                continue
            }
            let ni = (zz * ny + yy) * nx + xx
            if !active[ni] { exp += 1 }
        }
        return exp
    }

    /// Passive voxels for topology: load/support faces (+ optional min-Z / gravity top slab).
    static func buildPassiveMask(
        designSpace: VoxelSolid,
        regions: [FEMFaceRegion],
        stlMesh: STLMesh?,
        freezeMinZ: Bool,
        freezeGravityTop: Bool,
        dilateCells: Int
    ) -> [Bool] {
        var mask = [Bool](repeating: false, count: designSpace.solid.count)
        let nx = designSpace.nx, ny = designSpace.ny, nz = designSpace.nz

        if let stlMesh {
            for region in regions {
                let marked = markFaceRegion(
                    region,
                    mesh: stlMesh,
                    designSpace: designSpace,
                    into: &mask
                )
                if !marked {
                    markCentroidBall(region, designSpace: designSpace, into: &mask)
                }
            }
        } else {
            for region in regions {
                markCentroidBall(region, designSpace: designSpace, into: &mask)
            }
        }

        if freezeMinZ {
            for y in 0..<ny {
                for x in 0..<nx {
                    // Lowest solid cell in each (x,y) column — base plate / auto min-Z.
                    var z = 0
                    while z < nz {
                        let i = designSpace.index(x, y, z)
                        if designSpace.solid[i] {
                            mask[i] = true
                            break
                        }
                        z += 1
                    }
                }
            }
        }

        if freezeGravityTop {
            for y in 0..<ny {
                for x in 0..<nx {
                    var z = nz - 1
                    while z >= 0 {
                        let i = designSpace.index(x, y, z)
                        if designSpace.solid[i] {
                            mask[i] = true
                            break
                        }
                        z -= 1
                    }
                }
            }
        }

        // Only solid design-space cells can be passive.
        for i in 0..<mask.count where mask[i] && !designSpace.solid[i] {
            mask[i] = false
        }

        let dilate = max(0, min(dilateCells, 6))
        if dilate > 0 {
            mask = dilateMask(mask, solid: designSpace.solid, nx: nx, ny: ny, nz: nz, radius: dilate)
        }
        return mask
    }

    private static func markFaceRegion(
        _ region: FEMFaceRegion,
        mesh: STLMesh,
        designSpace: VoxelSolid,
        into mask: inout [Bool]
    ) -> Bool {
        let triCount = mesh.triangleCount
        let cell = max(designSpace.effectiveCellMillimetres, 1e-3)
        let pad = cell * 1.25
        var marked = false
        for t in region.triangleIndices where t >= 0 && t < triCount {
            let i0 = Int(mesh.indices[t * 3])
            let i1 = Int(mesh.indices[t * 3 + 1])
            let i2 = Int(mesh.indices[t * 3 + 2])
            let ax = Double(mesh.vertices[i0 * 3]), ay = Double(mesh.vertices[i0 * 3 + 1]), az = Double(mesh.vertices[i0 * 3 + 2])
            let bx = Double(mesh.vertices[i1 * 3]), by = Double(mesh.vertices[i1 * 3 + 1]), bz = Double(mesh.vertices[i1 * 3 + 2])
            let cx = Double(mesh.vertices[i2 * 3]), cy = Double(mesh.vertices[i2 * 3 + 1]), cz = Double(mesh.vertices[i2 * 3 + 2])
            let minX = min(ax, bx, cx) - pad
            let maxX = max(ax, bx, cx) + pad
            let minY = min(ay, by, cy) - pad
            let maxY = max(ay, by, cy) + pad
            let minZ = min(az, bz, cz) - pad
            let maxZ = max(az, bz, cz) + pad
            let x0 = max(0, Int(floor((minX - designSpace.minX) / designSpace.dx)))
            let x1 = min(designSpace.nx - 1, Int(floor((maxX - designSpace.minX) / designSpace.dx)))
            let y0 = max(0, Int(floor((minY - designSpace.minY) / designSpace.dy)))
            let y1 = min(designSpace.ny - 1, Int(floor((maxY - designSpace.minY) / designSpace.dy)))
            let z0 = max(0, Int(floor((minZ - designSpace.minZ) / designSpace.dz)))
            let z1 = min(designSpace.nz - 1, Int(floor((maxZ - designSpace.minZ) / designSpace.dz)))
            guard x0 <= x1, y0 <= y1, z0 <= z1 else { continue }
            let thresh2 = pad * pad
            for z in z0...z1 {
                for y in y0...y1 {
                    for x in x0...x1 {
                        let i = designSpace.index(x, y, z)
                        guard designSpace.solid[i] else { continue }
                        let px = designSpace.minX + (Double(x) + 0.5) * designSpace.dx
                        let py = designSpace.minY + (Double(y) + 0.5) * designSpace.dy
                        let pz = designSpace.minZ + (Double(z) + 0.5) * designSpace.dz
                        if pointTriangleDistance2(px, py, pz, ax, ay, az, bx, by, bz, cx, cy, cz) <= thresh2 {
                            mask[i] = true
                            marked = true
                        }
                    }
                }
            }
        }
        return marked
    }

    private static func markCentroidBall(
        _ region: FEMFaceRegion,
        designSpace: VoxelSolid,
        into mask: inout [Bool]
    ) {
        let radius = max(
            designSpace.effectiveCellMillimetres * 3,
            sqrt(max(region.area, 1) / .pi) * 1.25
        )
        let r2 = radius * radius
        let x0 = max(0, Int(floor((region.centroidX - radius - designSpace.minX) / designSpace.dx)))
        let x1 = min(designSpace.nx - 1, Int(floor((region.centroidX + radius - designSpace.minX) / designSpace.dx)))
        let y0 = max(0, Int(floor((region.centroidY - radius - designSpace.minY) / designSpace.dy)))
        let y1 = min(designSpace.ny - 1, Int(floor((region.centroidY + radius - designSpace.minY) / designSpace.dy)))
        let z0 = max(0, Int(floor((region.centroidZ - radius - designSpace.minZ) / designSpace.dz)))
        let z1 = min(designSpace.nz - 1, Int(floor((region.centroidZ + radius - designSpace.minZ) / designSpace.dz)))
        guard x0 <= x1, y0 <= y1, z0 <= z1 else { return }
        for z in z0...z1 {
            for y in y0...y1 {
                for x in x0...x1 {
                    let i = designSpace.index(x, y, z)
                    guard designSpace.solid[i] else { continue }
                    let px = designSpace.minX + (Double(x) + 0.5) * designSpace.dx - region.centroidX
                    let py = designSpace.minY + (Double(y) + 0.5) * designSpace.dy - region.centroidY
                    let pz = designSpace.minZ + (Double(z) + 0.5) * designSpace.dz - region.centroidZ
                    if px * px + py * py + pz * pz <= r2 {
                        mask[i] = true
                    }
                }
            }
        }
    }

    private static func pointTriangleDistance2(
        _ px: Double, _ py: Double, _ pz: Double,
        _ ax: Double, _ ay: Double, _ az: Double,
        _ bx: Double, _ by: Double, _ bz: Double,
        _ cx: Double, _ cy: Double, _ cz: Double
    ) -> Double {
        // Distance to triangle via barycentric clamp (Ericson): |p − closest|².
        let abx = bx - ax, aby = by - ay, abz = bz - az
        let acx = cx - ax, acy = cy - ay, acz = cz - az
        let apx = px - ax, apy = py - ay, apz = pz - az
        let d1 = abx * apx + aby * apy + abz * apz
        let d2 = acx * apx + acy * apy + acz * apz
        if d1 <= 0, d2 <= 0 { return apx * apx + apy * apy + apz * apz }
        let bpx = px - bx, bpy = py - by, bpz = pz - bz
        let d3 = abx * bpx + aby * bpy + abz * bpz
        let d4 = acx * bpx + acy * bpy + acz * bpz
        if d3 >= 0, d4 <= d3 {
            return bpx * bpx + bpy * bpy + bpz * bpz
        }
        let vc = d1 * d4 - d3 * d2
        if vc <= 0, d1 >= 0, d3 <= 0 {
            let v = d1 / (d1 - d3)
            let dx = apx - abx * v, dy = apy - aby * v, dz = apz - abz * v
            return dx * dx + dy * dy + dz * dz
        }
        let cpx = px - cx, cpy = py - cy, cpz = pz - cz
        let d5 = abx * cpx + aby * cpy + abz * cpz
        let d6 = acx * cpx + acy * cpy + acz * cpz
        if d6 >= 0, d5 <= d6 {
            return cpx * cpx + cpy * cpy + cpz * cpz
        }
        let vb = d5 * d2 - d1 * d6
        if vb <= 0, d2 >= 0, d6 <= 0 {
            let w = d2 / (d2 - d6)
            let dx = apx - acx * w, dy = apy - acy * w, dz = apz - acz * w
            return dx * dx + dy * dy + dz * dz
        }
        let va = d3 * d6 - d5 * d4
        if va <= 0, (d4 - d3) >= 0, (d5 - d6) >= 0 {
            let w = (d4 - d3) / ((d4 - d3) + (d5 - d6))
            let dx = bpx - (cx - bx) * w, dy = bpy - (cy - by) * w, dz = bpz - (cz - bz) * w
            return dx * dx + dy * dy + dz * dz
        }
        let denom = 1 / (va + vb + vc)
        let v = vb * denom
        let w = vc * denom
        let dx = apx - abx * v - acx * w
        let dy = apy - aby * v - acy * w
        let dz = apz - abz * v - acz * w
        return dx * dx + dy * dy + dz * dz
    }

    private static func dilateMask(
        _ mask: [Bool],
        solid: [Bool],
        nx: Int,
        ny: Int,
        nz: Int,
        radius: Int
    ) -> [Bool] {
        var out = mask
        for _ in 0..<radius {
            var next = out
            for z in 0..<nz {
                for y in 0..<ny {
                    for x in 0..<nx {
                        let i = (z * ny + y) * nx + x
                        guard solid[i], !out[i] else { continue }
                        let neigh = [
                            (x - 1, y, z), (x + 1, y, z),
                            (x, y - 1, z), (x, y + 1, z),
                            (x, y, z - 1), (x, y, z + 1)
                        ]
                        for (xx, yy, zz) in neigh {
                            guard xx >= 0, yy >= 0, zz >= 0, xx < nx, yy < ny, zz < nz else { continue }
                            if out[(zz * ny + yy) * nx + xx] {
                                next[i] = true
                                break
                            }
                        }
                    }
                }
            }
            out = next
        }
        return out
    }

    /// Every protected group connected in the input must remain connected in the proposal.
    /// Separate input bodies are allowed; merely retaining each boundary voxel is insufficient.
    static func preservesProtectedConnectivity(
        original: [Bool], candidate: [Bool], protected: [Bool], nx: Int, ny: Int, nz: Int
    ) -> Bool {
        guard original.count == candidate.count, original.count == protected.count,
              original.count == nx * ny * nz else { return false }
        func labels(_ solid: [Bool]) -> [Int] {
            var labels = Array(repeating: -1, count: solid.count)
            var component = 0
            for seed in solid.indices where solid[seed] && labels[seed] == -1 {
                var stack = [seed]
                labels[seed] = component
                while let i = stack.popLast() {
                    let x = i % nx, y = (i / nx) % ny, z = i / (nx * ny)
                    let neighbors = [(x-1,y,z), (x+1,y,z), (x,y-1,z), (x,y+1,z), (x,y,z-1), (x,y,z+1)]
                    for (xx, yy, zz) in neighbors where xx >= 0 && yy >= 0 && zz >= 0 && xx < nx && yy < ny && zz < nz {
                        let j = (zz * ny + yy) * nx + xx
                        if solid[j] && labels[j] == -1 {
                            labels[j] = component
                            stack.append(j)
                        }
                    }
                }
                component += 1
            }
            return labels
        }
        let before = labels(original), after = labels(candidate)
        var destinations: [Int: Int] = [:]
        for i in protected.indices where protected[i] && original[i] {
            guard candidate[i] else { return false }
            if let prior = destinations[before[i]], prior != after[i] { return false }
            destinations[before[i]] = after[i]
        }
        return true
    }

    /// Keep every connected component that touches a frozen BC voxel; otherwise largest.
    private static func prunePreservingFrozen(
        _ solid: [Bool],
        frozen: [Bool],
        nx: Int,
        ny: Int,
        nz: Int
    ) -> [Bool] {
        let n = solid.count
        let hasFrozen = frozen.contains(true)
        if !hasFrozen {
            return keepLargestComponent(solid, nx: nx, ny: ny, nz: nz)
        }

        var seen = [Bool](repeating: false, count: n)
        var out = [Bool](repeating: false, count: n)
        func index(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * ny + y) * nx + x }

        for seed in 0..<n where solid[seed] && !seen[seed] {
            var stack = [seed]
            var component: [Int] = []
            var touchesFrozen = false
            seen[seed] = true
            while let i = stack.popLast() {
                component.append(i)
                if frozen[i] { touchesFrozen = true }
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
            if touchesFrozen {
                for i in component { out[i] = true }
            }
        }

        // If peeling isolated all frozen cells out of active solid, reinstate frozen only.
        if !out.contains(true) {
            for i in 0..<n where frozen[i] { out[i] = true }
        }
        return out
    }

    private static func keepLargestComponent(
        _ solid: [Bool],
        nx: Int,
        ny: Int,
        nz: Int
    ) -> [Bool] {
        let n = solid.count
        var seen = [Bool](repeating: false, count: n)
        var best: [Int] = []
        func index(_ x: Int, _ y: Int, _ z: Int) -> Int { (z * ny + y) * nx + x }

        for seed in 0..<n where solid[seed] && !seen[seed] {
            var stack = [seed]
            var component: [Int] = []
            seen[seed] = true
            while let i = stack.popLast() {
                component.append(i)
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
            if component.count > best.count {
                best = component
            }
        }

        var out = [Bool](repeating: false, count: n)
        for i in best { out[i] = true }
        return out
    }
}
