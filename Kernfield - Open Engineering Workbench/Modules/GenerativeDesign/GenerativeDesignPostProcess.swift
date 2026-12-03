//
//  GenerativeDesignPostProcess.swift
//  Kernfield - Open Engineering Workbench
//
//  Turns the optimised density field into a binary part that satisfies the
//  process rules exactly on the grid, and checks each rule afterwards.
//

import Foundation
import simd

/// One manufacturing rule, its outcome and why it exists.
struct ManufacturingRuleCheck: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var detail: String
    var why: String
    var passed: Bool
}

/// Binary morphology on a regular grid with an anisotropic ball/disk.
enum VoxelMorphology {
    /// Offsets of a ball of `radius` (mm) on cells of size `cell`; unused axes have dims 1.
    static func ball(radius: Double, cell: SIMD3<Double>, dims: SIMD3<Int>) -> [SIMD3<Int>] {
        let reach = SIMD3<Int>((0..<3).map { dims[$0] > 1 ? Int(floor(radius / cell[$0] + 1e-9)) : 0 })
        var result: [SIMD3<Int>] = []
        for z in -reach.z...reach.z {
            for y in -reach.y...reach.y {
                for x in -reach.x...reach.x {
                    let d = SIMD3(Double(x), Double(y), Double(z)) * cell
                    if simd_length(d) <= radius + 1e-9 { result.append(SIMD3(x, y, z)) }
                }
            }
        }
        return result
    }

    /// Erosion; cells outside the grid count as `outside`.
    static func erode(_ set: [Bool], dims: SIMD3<Int>, offsets: [SIMD3<Int>], outside: Bool) -> [Bool] {
        var out = set
        for z in 0..<dims.z {
            for y in 0..<dims.y {
                for x in 0..<dims.x {
                    let i = (z * dims.y + y) * dims.x + x
                    guard set[i] else { continue }
                    for o in offsets {
                        let p = SIMD3(x, y, z) &+ o
                        let inside = p.x >= 0 && p.y >= 0 && p.z >= 0 && p.x < dims.x && p.y < dims.y && p.z < dims.z
                        let member = inside ? set[(p.z * dims.y + p.y) * dims.x + p.x] : outside
                        if !member { out[i] = false; break }
                    }
                }
            }
        }
        return out
    }

    static func dilate(_ set: [Bool], dims: SIMD3<Int>, offsets: [SIMD3<Int>]) -> [Bool] {
        var out = set
        for z in 0..<dims.z {
            for y in 0..<dims.y {
                for x in 0..<dims.x where set[(z * dims.y + y) * dims.x + x] {
                    for o in offsets {
                        let p = SIMD3(x, y, z) &+ o
                        guard p.x >= 0, p.y >= 0, p.z >= 0, p.x < dims.x, p.y < dims.y, p.z < dims.z else { continue }
                        out[(p.z * dims.y + p.y) * dims.x + p.x] = true
                    }
                }
            }
        }
        return out
    }

    /// Opening (erode, then dilate): the union of all balls that fit in the set.
    static func open(_ set: [Bool], dims: SIMD3<Int>, offsets: [SIMD3<Int>], outside: Bool) -> [Bool] {
        dilate(erode(set, dims: dims, offsets: offsets, outside: outside), dims: dims, offsets: offsets)
    }

    /// 6-connected components; returns a label per cell (−1 outside the set) and the component count.
    static func components(_ set: [Bool], dims: SIMD3<Int>) -> (labels: [Int], count: Int) {
        var labels = [Int](repeating: -1, count: set.count)
        var count = 0
        for seed in set.indices where set[seed] && labels[seed] < 0 {
            labels[seed] = count
            var stack = [seed]
            while let i = stack.popLast() {
                let x = i % dims.x, y = (i / dims.x) % dims.y, z = i / (dims.x * dims.y)
                for (dx, dy, dz) in [(-1, 0, 0), (1, 0, 0), (0, -1, 0), (0, 1, 0), (0, 0, -1), (0, 0, 1)] {
                    let nx = x + dx, ny = y + dy, nz = z + dz
                    guard nx >= 0, ny >= 0, nz >= 0, nx < dims.x, ny < dims.y, nz < dims.z else { continue }
                    let j = (nz * dims.y + ny) * dims.x + nx
                    if set[j] && labels[j] < 0 { labels[j] = count; stack.append(j) }
                }
            }
            count += 1
        }
        return (labels, count)
    }

    /// Keeps only solid components that contain an anchor element.
    static func keepAnchored(_ solid: [Bool], anchors: [Bool], dims: SIMD3<Int>) -> (solid: [Bool], anchoredComponents: Int) {
        let (labels, count) = components(solid, dims: dims)
        var anchored = [Bool](repeating: false, count: count)
        for i in solid.indices where solid[i] && anchors[i] { anchored[labels[i]] = true }
        guard anchored.contains(true) else { return (solid, count) }
        return (solid.indices.map { solid[$0] && anchored[labels[$0]] }, anchored.filter { $0 }.count)
    }

    /// Void components (6-connected) that do not reach the grid boundary.
    static func enclosedVoids(_ solid: [Bool], dims: SIMD3<Int>) -> [[Int]] {
        let void = solid.map { !$0 }
        let (labels, count) = components(void, dims: dims)
        var open = [Bool](repeating: false, count: count)
        for z in 0..<dims.z {
            for y in 0..<dims.y {
                for x in 0..<dims.x {
                    guard x == 0 || y == 0 || z == 0 || x == dims.x - 1 || y == dims.y - 1 || z == dims.z - 1 else { continue }
                    let i = (z * dims.y + y) * dims.x + x
                    if labels[i] >= 0 { open[labels[i]] = true }
                }
            }
        }
        var groups = [[Int]](repeating: [], count: count)
        for i in void.indices where labels[i] >= 0 && !open[labels[i]] { groups[labels[i]].append(i) }
        return groups.filter { !$0.isEmpty }
    }
}

/// The binary part plus the rule checks of its process.
struct GenerativePostProcessResult: Sendable {
    var solid: [Bool]
    var checks: [ManufacturingRuleCheck]
    var notes: [String]
    /// 3-axis: floors of the pockets (mm along the tool axis from the far side).
    var pocketFloorsMillimetres: [Double] = []
}

enum GenerativeDesignPostProcess {
    // MARK: 3-axis

    static func milling3Axis(domain: GenerativeDesignDomain, bands: MillingBandLayout, bandDensities: [[Double]],
                             settings: GenerativeDesignSettings, toolAxis: GridAxisDirection) -> GenerativePostProcessResult {
        let layout = bands.layout
        let dims = domain.dims
        let cd = layout.columnDims
        let columns = layout.columnCount
        let radius = settings.toolDiameterMillimetres / 2
        let spacing2 = SIMD3(domain.cellMillimetres[layout.uAxis], domain.cellMillimetres[layout.vAxis], 1)
        let dims2 = SIMD3(cd.x, cd.y, 1)
        let disk = VoxelMorphology.ball(radius: radius, cell: spacing2, dims: dims2)

        // Columns that carry design material in a band, and forced (preserved) ones.
        var hasDesign = Array(repeating: [Bool](repeating: false, count: columns), count: bands.bands.count)
        var forced = hasDesign
        for v in 0..<cd.y {
            for u in 0..<cd.x {
                let c = layout.column(u: u, v: v)
                for layer in 0..<layout.layerCount {
                    let e = layout.element(layer: layer, u: u, v: v)
                    guard let b = bands.band(ofLayer: layer) else { continue }
                    if domain.designable[e] { hasDesign[b][c] = true }
                    if domain.passiveSolid[e] { for j in bands.chainPrefix(b) { forced[j][c] = true } }
                }
            }
        }
        var binary = bands.bands.indices.map { b in (0..<columns).map { c in hasDesign[b][c] && bandDensities[b][c] >= 0.5 || forced[b][c] } }
        // The cutter sweeps each pocket level: the void is the union of disks of radius R.
        for b in bands.bands.indices {
            let opened = VoxelMorphology.open(binary[b].map { !$0 }, dims: dims2, offsets: disk, outside: true)
            for c in 0..<columns { binary[b][c] = (!opened[c] && hasDesign[b][c]) || forced[b][c] }
        }
        // Material in a band needs the band below it in the chain.
        for b in bands.bands.indices.sorted(by: { bands.bands[$0].position < bands.bands[$1].position }) {
            let prefix = bands.chainPrefix(b).filter { $0 != b }
            guard let below = prefix.max(by: { bands.bands[$0].position < bands.bands[$1].position }) else { continue }
            for c in 0..<columns where !forced[b][c] { binary[b][c] = binary[b][c] && (binary[below][c] || !hasDesign[below][c]) }
        }
        var solid = [Bool](repeating: false, count: dims.x * dims.y * dims.z)
        for v in 0..<cd.y {
            for u in 0..<cd.x {
                let c = layout.column(u: u, v: v)
                for layer in 0..<layout.layerCount {
                    let e = layout.element(layer: layer, u: u, v: v)
                    if domain.passiveSolid[e] { solid[e] = true; continue }
                    guard domain.designable[e] else { continue }
                    solid[e] = bands.band(ofLayer: layer).map { binary[$0][c] } ?? true
                }
            }
        }
        let kept = VoxelMorphology.keepAnchored(solid, anchors: domain.anchors, dims: dims)
        solid = kept.solid

        var checks: [ManufacturingRuleCheck] = []
        var directions = [toolAxis.vector]
        if settings.pocketStrategy == .bothSides { directions.append(GridAxisDirection.from(axis: toolAxis.axis, sign: -toolAxis.sign).vector) }
        let access = AccessibilityFilter(dims: dims, directions: directions)
        let hidden = access.inaccessibleVoids(solid, consider: domain.designable)
        checks.append(ManufacturingRuleCheck(
            id: "undercut", title: L("No undercuts along the tool axis"),
            detail: hidden.isEmpty ? String(format: L("Every pocket opens towards %@."), directions.map { GridAxisDirection.from(axis: toolAxis.axis, sign: $0[toolAxis.axis]).title }.joined(separator: " / "))
                                   : String(format: L("%d void voxels are hidden behind material."), hidden.count),
            why: L("A 3-axis cutter only plunges along its axis; anything behind material would need a second set-up or an undercut tool."),
            passed: hidden.isEmpty))
        let corners = innerCornerViolations(solid, domain: domain, layout: layout, radius: radius)
        checks.append(ManufacturingRuleCheck(
            id: "toolRadius", title: L("Inner corners ≥ cutter radius"),
            detail: corners == 0 ? String(format: L("Inner corners rounded to the %.1f mm cutter (R %.1f mm)."), settings.toolDiameterMillimetres, radius)
                                 : String(format: L("%d void voxels in corners the %.1f mm cutter cannot reach (preserved faces)."), corners, settings.toolDiameterMillimetres),
            why: L("An end mill leaves its own radius in every inside corner; narrower slots cannot be cut at all."),
            passed: corners == 0))
        let h = domain.cellMillimetres[toolAxis.axis]
        var floors: [Double] = []
        if let solidLayers = bands.solidLayers { floors.append(Double(solidLayers.upperBound) * h) }
        for band in bands.bands where band.chain == 0 && band.position > 0 { floors.append(Double(band.start) * h) }
        floors = Array(Set(floors)).sorted()
        let floorText = floors.isEmpty ? L("through pockets only") : floors.map { String(format: "%.1f mm", $0) }.joined(separator: ", ")
        checks.append(ManufacturingRuleCheck(
            id: "floors", title: L("Flat pocket floors"),
            detail: String(format: L("%@: floors at %@ above the far side."), settings.pocketStrategy.title, floorText),
            why: L("Flat floors at few depths keep the CAM programme to simple 2.5-D pocketing cycles."),
            passed: true))
        var notes: [String] = []
        if kept.anchoredComponents > 1 { notes.append(L("Loads and supports are not connected by one solid. Raise the volume fraction.")) }
        return GenerativePostProcessResult(solid: solid, checks: checks, notes: notes, pocketFloorsMillimetres: floors)
    }

    /// Void voxels per layer slice that a disk of the cutter radius cannot reach.
    static func innerCornerViolations(_ solid: [Bool], domain: GenerativeDesignDomain, layout: AxisLayout, radius: Double) -> Int {
        let cd = layout.columnDims
        let dims2 = SIMD3(cd.x, cd.y, 1)
        let disk = VoxelMorphology.ball(radius: radius, cell: SIMD3(domain.cellMillimetres[layout.uAxis], domain.cellMillimetres[layout.vAxis], 1), dims: dims2)
        var count = 0
        for layer in 0..<layout.layerCount {
            var void = [Bool](repeating: false, count: layout.columnCount)
            var design = void
            for v in 0..<cd.y {
                for u in 0..<cd.x {
                    let e = layout.element(layer: layer, u: u, v: v)
                    void[layout.column(u: u, v: v)] = !solid[e]
                    design[layout.column(u: u, v: v)] = domain.designable[e]
                }
            }
            let opened = VoxelMorphology.open(void, dims: dims2, offsets: disk, outside: true)
            for c in 0..<layout.columnCount where void[c] && !opened[c] && design[c] { count += 1 }
        }
        return count
    }

    // MARK: 5-axis

    static func milling5Axis(domain: GenerativeDesignDomain, densities: [Double], settings: GenerativeDesignSettings,
                             access: AccessibilityFilter) -> GenerativePostProcessResult {
        let dims = domain.dims
        let ball = VoxelMorphology.ball(radius: settings.ballToolDiameterMillimetres / 2, cell: domain.cellMillimetres, dims: dims)
        var solid = densities.indices.map { domain.passiveSolid[$0] || (domain.designable[$0] && densities[$0] >= 0.5) }
        var anchored = 1
        for _ in 0..<6 {
            let before = solid
            // The ball end reaches only where a ball of its radius fits into the void.
            let opened = VoxelMorphology.open(solid.map { !$0 }, dims: dims, offsets: ball, outside: true)
            for i in solid.indices where domain.designable[i] && !opened[i] { solid[i] = true }
            // Fill what no allowed direction can see.
            let projected = access.apply(solid.map { $0 ? 1 : 0 })
            for i in solid.indices where domain.designable[i] && projected[i] > 0.5 { solid[i] = true }
            let kept = VoxelMorphology.keepAnchored(solid, anchors: domain.anchors, dims: dims)
            solid = kept.solid
            anchored = kept.anchoredComponents
            if solid == before { break }
        }
        var checks: [ManufacturingRuleCheck] = []
        let hidden = access.inaccessibleVoids(solid, consider: domain.designable)
        checks.append(ManufacturingRuleCheck(
            id: "access", title: L("Every surface reachable by the tool"),
            detail: hidden.isEmpty ? String(format: L("All pockets are visible from at least one of %d tool directions."), access.directions.count)
                                   : String(format: L("%d void voxels are not visible from any allowed tool direction."), hidden.count),
            why: L("The spindle tilts, but the tool still needs a straight line of sight to the surface it cuts."),
            passed: hidden.isEmpty))
        let enclosed = VoxelMorphology.enclosedVoids(solid, dims: dims).reduce(0) { $0 + $1.count }
        checks.append(ManufacturingRuleCheck(
            id: "voids", title: L("No closed internal voids"),
            detail: enclosed == 0 ? L("No enclosed cavities.") : String(format: L("%d voxels of enclosed cavities."), enclosed),
            why: L("A cavity without an opening cannot be machined at all."),
            passed: enclosed == 0))
        let openedVoid = VoxelMorphology.open(solid.map { !$0 }, dims: dims, offsets: ball, outside: true)
        let tight = solid.indices.filter { !solid[$0] && domain.designable[$0] && !openedVoid[$0] }.count
        checks.append(ManufacturingRuleCheck(
            id: "toolRadius", title: L("Concave regions ≥ ball radius"),
            detail: tight == 0 ? String(format: L("Every concave region fits the %.1f mm ball end mill."), settings.ballToolDiameterMillimetres)
                               : String(format: L("%d void voxels are tighter than the ball end mill."), tight),
            why: L("The ball radius is the smallest fillet the tool can leave in a concave region."),
            passed: tight == 0))
        var notes: [String] = []
        if anchored > 1 { notes.append(L("Loads and supports are not connected by one solid. Raise the volume fraction.")) }
        notes.append(L("Accessibility is tested along the grid directions within the allowed set; the tool shank and holder are not modelled."))
        return GenerativePostProcessResult(solid: solid, checks: checks, notes: notes)
    }

    // MARK: SLM

    static func laserPowderBed(domain: GenerativeDesignDomain, densities: [Double], settings: GenerativeDesignSettings,
                               overhang: OverhangFilter) -> GenerativePostProcessResult {
        let dims = domain.dims
        var solid = densities.indices.map { domain.passiveSolid[$0] || (domain.designable[$0] && densities[$0] >= 0.5) }
        var notes: [String] = []
        if settings.latticeInfill {
            solid = addLatticeInfill(solid, domain: domain, settings: settings)
            notes.append(String(format: L("Thick regions filled with a gyroid lattice (%.0f mm cells); its powder drains through escape holes."), settings.latticeCellMillimetres))
        }
        var anchored = 1
        var holes = 0, filledCavities = 0
        for _ in 0..<6 {
            let before = solid
            solid = overhang.printableSweep(solid)
            let kept = VoxelMorphology.keepAnchored(solid, anchors: domain.anchors, dims: dims)
            solid = kept.solid
            anchored = kept.anchoredComponents
            let cavities = VoxelMorphology.enclosedVoids(solid, dims: dims)
            for cavity in cavities {
                let small = Double(cavity.count) * domain.cellMillimetres.x * domain.cellMillimetres.y * domain.cellMillimetres.z
                    < pow(max(settings.escapeHoleDiameterMillimetres, domain.cellMillimetres.max()), 3)
                if small || !drillEscapeHole(&solid, cavity: cavity, domain: domain, settings: settings) {
                    for i in cavity where domain.designable[i] || domain.passiveSolid[i] { solid[i] = true }
                    filledCavities += 1
                } else {
                    holes += 1
                }
            }
            if solid == before { break }
        }
        var checks: [ManufacturingRuleCheck] = []
        let unsupported = overhang.unsupportedElements(solid)
        let passiveOverhang = passiveOverhangs(solid, overhang: overhang)
        checks.append(ManufacturingRuleCheck(
            id: "overhang", title: L("Self-supporting overhangs"),
            detail: unsupported.isEmpty
                ? String(format: L("Every layer rests on the one below within %.0f° of the build plate (build direction %@)."), settings.overhangAngleDegrees, settings.buildDirection.title)
                  + (passiveOverhang > 0 ? " " + String(format: L("%d preserved voxels overhang and need support structures."), passiveOverhang) : "")
                : String(format: L("%d voxels overhang beyond %.0f°."), unsupported.count, settings.overhangAngleDegrees),
            why: L("Molten metal over powder sags and warps; overhangs flatter than the self-supporting angle need support structures that must be removed afterwards."),
            passed: unsupported.isEmpty))
        let enclosed = VoxelMorphology.enclosedVoids(solid, dims: dims).reduce(0) { $0 + $1.count }
        checks.append(ManufacturingRuleCheck(
            id: "powder", title: L("No trapped powder"),
            detail: enclosed == 0
                ? (holes > 0 ? String(format: L("%d escape holes of %.1f mm added; %d small cavities filled."), holes, settings.escapeHoleDiameterMillimetres, filledCavities)
                             : (filledCavities > 0 ? String(format: L("%d small cavities filled."), filledCavities) : L("No enclosed cavities.")))
                : String(format: L("%d voxels of enclosed cavities remain."), enclosed),
            why: L("Unmelted powder in a closed cavity cannot be removed and adds mass."),
            passed: enclosed == 0))
        let thin = thinFeatureCount(solid, domain: domain, minWall: settings.minWallMillimetres)
        checks.append(ManufacturingRuleCheck(
            id: "wall", title: L("Minimum wall thickness"),
            detail: thin == 0 ? String(format: L("No wall or strut thinner than %.1f mm (grid resolution %.1f mm)."), settings.minWallMillimetres, domain.cellMillimetres.max())
                              : String(format: L("%d voxels belong to walls thinner than %.1f mm."), thin, settings.minWallMillimetres),
            why: L("The melt pool has a minimum width; thinner walls print porous or not at all."),
            passed: thin == 0))
        if anchored > 1 { notes.append(L("Loads and supports are not connected by one solid. Raise the volume fraction.")) }
        if overhang.stencil.count == 1 {
            notes.append(L("On this grid the overhang angle allows no sideways step per layer, so walls stay vertical. Use a finer grid or a flatter angle."))
        }
        return GenerativePostProcessResult(solid: solid, checks: checks, notes: notes)
    }

    static func passiveOverhangs(_ solid: [Bool], overhang: OverhangFilter) -> Int {
        overhang.unsupportedElements(solid, includingFixed: true).filter { overhang.fixedSolid[$0] }.count
    }

    /// Voxels removed by an opening with a ball of half the minimum wall.
    static func thinFeatureCount(_ solid: [Bool], domain: GenerativeDesignDomain, minWall: Double) -> Int {
        let radius = minWall / 2
        guard radius >= domain.cellMillimetres.min() else { return 0 }
        let ball = VoxelMorphology.ball(radius: radius, cell: domain.cellMillimetres, dims: domain.dims)
        let opened = VoxelMorphology.open(solid, dims: domain.dims, offsets: ball, outside: false)
        return solid.indices.filter { solid[$0] && !opened[$0] && domain.designable[$0] }.count
    }

    /// Drills a straight hole from the cavity to the outside, along the axis with the shortest path.
    static func drillEscapeHole(_ solid: inout [Bool], cavity: [Int], domain: GenerativeDesignDomain, settings: GenerativeDesignSettings) -> Bool {
        let dims = domain.dims
        let radius = max(settings.escapeHoleDiameterMillimetres / 2, 0.5 * domain.cellMillimetres.min())
        let build = settings.buildDirection.axis
        var best: (start: SIMD3<Int>, direction: SIMD3<Int>, length: Int)?
        let members = Set(cavity)
        let axes = [build] + [0, 1, 2].filter { $0 != build }
        for start in cavity {
            let p = SIMD3(start % dims.x, (start / dims.x) % dims.y, start / (dims.x * dims.y))
            for axis in axes {
                for sign in [-1, 1] {
                    var d = SIMD3<Int>(0, 0, 0)
                    d[axis] = sign
                    var q = p &+ d
                    var length = 1
                    var blocked = false
                    var reachedOutside = false
                    while q.x >= 0, q.y >= 0, q.z >= 0, q.x < dims.x, q.y < dims.y, q.z < dims.z {
                        let i = (q.z * dims.y + q.y) * dims.x + q.x
                        if domain.passiveSolid[i] { blocked = true; break }
                        if !solid[i] && !members.contains(i) { reachedOutside = true; break }
                        q = q &+ d
                        length += 1
                    }
                    if !blocked && !reachedOutside { reachedOutside = true }
                    if !blocked, reachedOutside, best == nil || length < best!.length { best = (p, d, length) }
                }
            }
            if best?.length == 1 { break }
        }
        guard let hole = best else { return false }
        let cell = domain.cellMillimetres
        let axis = hole.direction.x != 0 ? 0 : (hole.direction.y != 0 ? 1 : 2)
        let others = [0, 1, 2].filter { $0 != axis }
        let reach = others.map { Int(floor(radius / cell[$0] + 1e-9)) }
        var q = hole.start
        for _ in 0...hole.length {
            for a in -reach[0]...reach[0] {
                for b in -reach[1]...reach[1] {
                    let d = hypot(Double(a) * cell[others[0]], Double(b) * cell[others[1]])
                    guard d <= radius + 1e-9 else { continue }
                    var r = q
                    r[others[0]] += a
                    r[others[1]] += b
                    guard r.x >= 0, r.y >= 0, r.z >= 0, r.x < dims.x, r.y < dims.y, r.z < dims.z else { continue }
                    let i = (r.z * dims.y + r.y) * dims.x + r.x
                    if domain.designable[i] { solid[i] = false }
                }
            }
            q = q &+ hole.direction
        }
        return true
    }

    /// Replaces material deeper than a skin of two walls with a gyroid sheet.
    static func addLatticeInfill(_ solid: [Bool], domain: GenerativeDesignDomain, settings: GenerativeDesignSettings) -> [Bool] {
        let skin = max(settings.minWallMillimetres * 2, 2 * domain.cellMillimetres.max())
        let ball = VoxelMorphology.ball(radius: skin, cell: domain.cellMillimetres, dims: domain.dims)
        let core = VoxelMorphology.erode(solid, dims: domain.dims, offsets: ball, outside: false)
        let k = 2 * Double.pi / max(settings.latticeCellMillimetres, 2 * domain.cellMillimetres.max())
        // Sheet thickness ≈ wall: |g| < t with g ∈ [−1.5, 1.5], gradient ≈ k.
        let t = min(1.2, max(0.3, settings.minWallMillimetres * k * 0.75))
        var out = solid
        for i in solid.indices where core[i] && domain.designable[i] {
            let p = domain.elementCentreMillimetres(i) * k
            let g = sin(p.x) * cos(p.y) + sin(p.y) * cos(p.z) + sin(p.z) * cos(p.x)
            if abs(g) > t { out[i] = false }
        }
        return out
    }
}
