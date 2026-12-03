//
//  GenerativeDesignSettings.swift
//  Kernfield - Open Engineering Workbench
//
//  Settings of process-driven generative design: a density-based topology
//  optimisation (SIMP) whose density field is projected through a
//  manufacturing filter, so the optimum is a part the chosen process can make.
//

import Foundation

enum GenerativeDesignWorkbenchStep: Int, CaseIterable, Identifiable, Hashable {
    case process = 0
    case problem = 1
    case run = 2
    case results = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .process: return L("Process")
        case .problem: return L("Design problem")
        case .run: return L("Run")
        case .results: return L("Results")
        }
    }
}

/// The manufacturing process the shape must follow.
enum ManufacturingProcess: String, CaseIterable, Identifiable, Codable, Sendable {
    case milling3Axis
    case milling5Axis
    case laserPowderBed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .milling3Axis: return L("3-axis CNC milling")
        case .milling5Axis: return L("5-axis CNC milling")
        case .laserPowderBed: return L("Metal 3D printing (SLM / LPBF)")
        }
    }

    var shortTitle: String {
        switch self {
        case .milling3Axis: return L("3-axis")
        case .milling5Axis: return L("5-axis")
        case .laserPowderBed: return L("SLM")
        }
    }

    var systemImage: String {
        switch self {
        case .milling3Axis: return "square.stack.3d.down.right"
        case .milling5Axis: return "rotate.3d"
        case .laserPowderBed: return "printer.filled.and.paper"
        }
    }

    var explanation: String {
        switch self {
        case .milling3Axis:
            return L("The tool only moves along one axis into the part. The optimiser therefore only places material that can be reached from that side: pockets with vertical walls and flat floors, no undercuts, inner corners rounded to the cutter radius. The result becomes a sketch-and-extrude feature tree in the CAD studio.")
        case .milling5Axis:
            return L("The tool can tilt, so every surface must be visible from at least one allowed tool direction. Inclined and curved surfaces are possible, closed internal voids are not. Concave regions keep at least the cutter radius. The result is a smooth freeform surface.")
        case .laserPowderBed:
            return L("The part is built layer by layer on a build plate. Every layer must rest on the layer below within the self-supporting overhang angle, walls must be thicker than the minimum the machine can melt, and no closed cavity may trap powder. The result is a smooth organic surface for STL or 3MF.")
        }
    }
}

/// One of the six grid axes, used as tool axis or build direction.
enum GridAxisDirection: String, CaseIterable, Identifiable, Codable, Sendable {
    case plusX, minusX, plusY, minusY, plusZ, minusZ

    var id: String { rawValue }

    var title: String {
        switch self {
        case .plusX: return "+X"
        case .minusX: return "−X"
        case .plusY: return "+Y"
        case .minusY: return "−Y"
        case .plusZ: return "+Z"
        case .minusZ: return "−Z"
        }
    }

    /// 0 = x, 1 = y, 2 = z.
    var axis: Int {
        switch self {
        case .plusX, .minusX: return 0
        case .plusY, .minusY: return 1
        case .plusZ, .minusZ: return 2
        }
    }

    var sign: Int {
        switch self {
        case .plusX, .plusY, .plusZ: return 1
        case .minusX, .minusY, .minusZ: return -1
        }
    }

    var vector: SIMD3<Int> {
        var v = SIMD3<Int>(0, 0, 0)
        v[axis] = sign
        return v
    }

    static func from(axis: Int, sign: Int) -> GridAxisDirection {
        switch (axis, sign >= 0) {
        case (0, true): return .plusX
        case (0, false): return .minusX
        case (1, true): return .plusY
        case (1, false): return .minusY
        case (_, true): return .plusZ
        default: return .minusZ
        }
    }
}

/// How a 3-axis part is machined along its tool axis.
enum MillingPocketStrategy: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Constant section along the tool axis: through pockets, a profile part.
    case throughPockets
    /// Pockets from the tool side down to a solid floor of minimum thickness.
    case pocketsWithFloor
    /// Pocket floors at several depths in fixed steps.
    case steppedPockets
    /// Pockets from both sides, part flipped once (parting at mid-height).
    case bothSides

    var id: String { rawValue }

    var title: String {
        switch self {
        case .throughPockets: return L("Through pockets (profile)")
        case .pocketsWithFloor: return L("Pockets with floor")
        case .steppedPockets: return L("Stepped pocket depths")
        case .bothSides: return L("Pockets from both sides")
        }
    }

    var explanation: String {
        switch self {
        case .throughPockets: return L("The section is the same at every depth, like a part cut from plate: one sketch, one extrusion.")
        case .pocketsWithFloor: return L("Pockets stop at a solid floor (web) of the given thickness; ribs keep the full height.")
        case .steppedPockets: return L("Pocket floors may lie at several depths, in steps of the given size.")
        case .bothSides: return L("Pockets are milled from the tool side and, after flipping the part, from the opposite side.")
        }
    }
}

/// How the 5-axis tool may approach the part.
enum MillingApproachSet: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Tool directions within a cone around the main axis.
    case cone
    /// Every direction above the fixture plane (normal to the main axis).
    case hemisphere

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cone: return L("Cone around the main axis")
        case .hemisphere: return L("Hemisphere above the fixture")
        }
    }
}

/// A box the result must stay out of (clearance for a bolt head, a mating part…).
struct GenerativeKeepOutBox: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var minMillimetres: SIMD3<Double>
    var maxMillimetres: SIMD3<Double>

    func contains(_ p: SIMD3<Double>) -> Bool {
        p.x >= minMillimetres.x && p.x <= maxMillimetres.x
            && p.y >= minMillimetres.y && p.y <= maxMillimetres.y
            && p.z >= minMillimetres.z && p.z <= maxMillimetres.z
    }
}

struct GenerativeDesignSettings: Equatable, Codable, Sendable {
    var process: ManufacturingProcess = .milling3Axis
    /// Target solid volume / design-space volume (0.05…0.9).
    var volumeFraction: Double = 0.35
    /// SIMP penalty p in E = Emin + ρᵖ (E0 − Emin).
    var penalty: Double = 3
    /// Density filter radius [mm]; 0 = 1.5 grid cells.
    var filterRadiusMillimetres: Double = 0
    var maxIterations: Int = 60
    /// Upper bound of finite elements; finer design spaces are coarsened.
    var maxElements: Int = 30_000
    /// Keep load/support faces solid (dilated by this many cells).
    var preserveDilateCells: Int = 1
    var keepOutBoxes: [GenerativeKeepOutBox] = []

    // MARK: 3-axis milling
    var toolAxis: GridAxisDirection = .plusZ
    var autoToolAxis = true
    var toolDiameterMillimetres: Double = 6
    var pocketStrategy: MillingPocketStrategy = .pocketsWithFloor
    var floorThicknessMillimetres: Double = 3
    var depthStepMillimetres: Double = 5

    // MARK: 5-axis milling
    var mainAxis: GridAxisDirection = .plusZ
    var approachSet: MillingApproachSet = .hemisphere
    var coneHalfAngleDegrees: Double = 60
    var ballToolDiameterMillimetres: Double = 6

    // MARK: SLM / LPBF
    var buildDirection: GridAxisDirection = .plusZ
    /// Self-supporting angle measured from the build plate.
    var overhangAngleDegrees: Double = 45
    var minWallMillimetres: Double = 1.0
    var escapeHoleDiameterMillimetres: Double = 2.0
    var latticeInfill = false
    var latticeCellMillimetres: Double = 8

    static let standard = GenerativeDesignSettings()

    init() {}

    /// The filter radius in mm actually used on a grid with cell size `cell`.
    func effectiveFilterRadius(cell: Double) -> Double {
        var radius = filterRadiusMillimetres > 0 ? filterRadiusMillimetres : 1.5 * cell
        switch process {
        case .milling3Axis:
            // Ribs between pockets are at least about one filter radius wide;
            // the cutter radius itself is enforced exactly in post-processing.
            radius = max(radius, 0.5 * toolDiameterMillimetres)
        case .milling5Axis:
            radius = max(radius, 0.5 * ballToolDiameterMillimetres)
        case .laserPowderBed:
            radius = max(radius, 0.5 * minWallMillimetres + 0.5 * cell)
        }
        return max(radius, 1.01 * cell)
    }

    enum CodingKeys: String, CodingKey {
        case process, volumeFraction, penalty, filterRadiusMillimetres, maxIterations, maxElements, preserveDilateCells, keepOutBoxes
        case toolAxis, autoToolAxis, toolDiameterMillimetres, pocketStrategy, floorThicknessMillimetres, depthStepMillimetres
        case mainAxis, approachSet, coneHalfAngleDegrees, ballToolDiameterMillimetres
        case buildDirection, overhangAngleDegrees, minWallMillimetres, escapeHoleDiameterMillimetres, latticeInfill, latticeCellMillimetres
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GenerativeDesignSettings()
        process = (try? c.decodeIfPresent(ManufacturingProcess.self, forKey: .process)) ?? d.process
        volumeFraction = try c.decodeIfPresent(Double.self, forKey: .volumeFraction) ?? d.volumeFraction
        penalty = try c.decodeIfPresent(Double.self, forKey: .penalty) ?? d.penalty
        filterRadiusMillimetres = try c.decodeIfPresent(Double.self, forKey: .filterRadiusMillimetres) ?? d.filterRadiusMillimetres
        maxIterations = try c.decodeIfPresent(Int.self, forKey: .maxIterations) ?? d.maxIterations
        maxElements = try c.decodeIfPresent(Int.self, forKey: .maxElements) ?? d.maxElements
        preserveDilateCells = try c.decodeIfPresent(Int.self, forKey: .preserveDilateCells) ?? d.preserveDilateCells
        keepOutBoxes = try c.decodeIfPresent([GenerativeKeepOutBox].self, forKey: .keepOutBoxes) ?? []
        toolAxis = (try? c.decodeIfPresent(GridAxisDirection.self, forKey: .toolAxis)) ?? d.toolAxis
        autoToolAxis = try c.decodeIfPresent(Bool.self, forKey: .autoToolAxis) ?? d.autoToolAxis
        toolDiameterMillimetres = try c.decodeIfPresent(Double.self, forKey: .toolDiameterMillimetres) ?? d.toolDiameterMillimetres
        pocketStrategy = (try? c.decodeIfPresent(MillingPocketStrategy.self, forKey: .pocketStrategy)) ?? d.pocketStrategy
        floorThicknessMillimetres = try c.decodeIfPresent(Double.self, forKey: .floorThicknessMillimetres) ?? d.floorThicknessMillimetres
        depthStepMillimetres = try c.decodeIfPresent(Double.self, forKey: .depthStepMillimetres) ?? d.depthStepMillimetres
        mainAxis = (try? c.decodeIfPresent(GridAxisDirection.self, forKey: .mainAxis)) ?? d.mainAxis
        approachSet = (try? c.decodeIfPresent(MillingApproachSet.self, forKey: .approachSet)) ?? d.approachSet
        coneHalfAngleDegrees = try c.decodeIfPresent(Double.self, forKey: .coneHalfAngleDegrees) ?? d.coneHalfAngleDegrees
        ballToolDiameterMillimetres = try c.decodeIfPresent(Double.self, forKey: .ballToolDiameterMillimetres) ?? d.ballToolDiameterMillimetres
        buildDirection = (try? c.decodeIfPresent(GridAxisDirection.self, forKey: .buildDirection)) ?? d.buildDirection
        overhangAngleDegrees = try c.decodeIfPresent(Double.self, forKey: .overhangAngleDegrees) ?? d.overhangAngleDegrees
        minWallMillimetres = try c.decodeIfPresent(Double.self, forKey: .minWallMillimetres) ?? d.minWallMillimetres
        escapeHoleDiameterMillimetres = try c.decodeIfPresent(Double.self, forKey: .escapeHoleDiameterMillimetres) ?? d.escapeHoleDiameterMillimetres
        latticeInfill = try c.decodeIfPresent(Bool.self, forKey: .latticeInfill) ?? d.latticeInfill
        latticeCellMillimetres = try c.decodeIfPresent(Double.self, forKey: .latticeCellMillimetres) ?? d.latticeCellMillimetres
    }
}
