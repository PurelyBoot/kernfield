//
//  TopologyOptimizationSettings.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum TopologyOptimizationWorkbenchStep: Int, CaseIterable, Identifiable, Hashable {
    case setup = 0
    case designSpace = 1
    case run = 2
    case results = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .setup: return L("Setup")
        case .designSpace: return L("Design space")
        case .run: return L("Run")
        case .results: return L("Results")
        }
    }
}

enum TopologyObjective: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Suggest material removal using the original stress field; requires a new FEM solve.
    case stressLimitedWeight
    /// Future: classical SIMP compliance minimization.
    case minimizeCompliance

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stressLimitedWeight: return L("Stress-guided geometry proposal")
        case .minimizeCompliance: return L("Min. compliance (soon)")
        }
    }

    static var selectableCases: [TopologyObjective] { [.stressLimitedWeight] }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        switch raw {
        case Self.stressLimitedWeight.rawValue:
            self = .stressLimitedWeight
        case Self.minimizeCompliance.rawValue:
            self = .minimizeCompliance
        case "maximizeStiffness":
            self = .stressLimitedWeight
        default:
            self = .stressLimitedWeight
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(rawValue)
    }
}

/// How material is distributed in a bionic run.
enum TopologyBionicStructure: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Stiffest shape for the volume; thin webs may close between ribs.
    case loadPaths
    /// Local density limit: walls dissolve into a network of struts.
    case bone

    var id: String { rawValue }
    var title: String {
        switch self {
        case .loadPaths: return L("Load paths (stiffest)")
        case .bone: return L("Bone structure (strut network)")
        }
    }
}

/// Mirror plane through the middle of the design space.
enum TopologySymmetry: String, CaseIterable, Identifiable, Codable, Sendable {
    case none, x, y, z

    var id: String { rawValue }
    /// Normal of the plane.
    var axis: Int? { self == .none ? nil : self == .x ? 0 : self == .y ? 1 : 2 }
    var title: String {
        switch self {
        case .none: return L("Off")
        case .x: return L("Left and right equal (X)")
        case .y: return L("Front and back equal (Y)")
        case .z: return L("Top and bottom equal (Z)")
        }
    }
}

/// A geometric manufacturing constraint applied while material is removed.
/// It is deliberately separate from the stress criterion: it does not claim to
/// predict the stiffness of a newly created lattice.
enum TopologyGeometryStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Load-path optimisation with a solve in every iteration, no pattern.
    case bionic
    case stressGuided
    case triangular
    case circular

    var id: String { rawValue }
    var title: String {
        switch self {
        case .bionic: return L("Bionic · load-path optimised")
        case .stressGuided: return L("Freeform · stress-guided")
        case .triangular: return L("Triangular lattice · stress-guided")
        case .circular: return L("Circular openings · stress-guided")
        }
    }

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = raw == "lattice" ? .triangular : Self(rawValue: raw) ?? .stressGuided
    }
}

struct TopologyOptimizationSettings: Equatable, Codable, Sendable {
    var objective: TopologyObjective
    /// Design allowable = yield / safetyFactor. Higher SF → more conservative (more material kept).
    var safetyFactor: Double
    /// Surface voxels with σ / σ_allow below this may be peeled as underused (0…1).
    var underutilizedThreshold: Double
    /// Conservative neighborhood radius: nearby high original stress protects a voxel from peeling.
    var filterRadiusMillimetres: Double
    /// Legacy setting retained for project compatibility; no SIMP solver runs in this module.
    var simpPenalty: Double
    var maxIterations: Int
    /// Preserves a periodic strut network in low-stress design-space material.
    var geometryStyle: TopologyGeometryStyle
    /// Legacy pitch kept for project compatibility; new patterns derive spacing from strut width.
    var latticeCellMillimetres: Double
    var latticeStrutMillimetres: Double
    /// Extra faces the user wants kept (in addition to FEM load/support regions).
    var preserveRegions: [FEMFaceRegion]
    var bionicStructure: TopologyBionicStructure = .loadPaths
    /// Bionic: first volume target (share of the designable volume).
    var bionicVolumeFraction: Double = 0.3
    /// Bionic: thinnest member [mm]; 0 = as thin as the grid resolves.
    var bionicMemberMillimetres: Double = 0
    /// Bionic: upper bound of finite elements.
    var bionicMaxElements: Int = 40_000
    /// Bionic: add volume until yield / safety factor holds.
    var bionicEnforceStress = true
    /// Bionic: force a mirror-symmetric part.
    var bionicSymmetry: TopologySymmetry = .none
    /// Bionic: what the run looks for, and the limits the part must keep.
    var goal: TopologyGoal = .volume
    var limits = TopologyDesignLimits()

    static let standard = TopologyOptimizationSettings(
        objective: .stressLimitedWeight,
        safetyFactor: 1.5,
        underutilizedThreshold: 0.25,
        filterRadiusMillimetres: 0,
        simpPenalty: 3.0,
        maxIterations: 80,
        geometryStyle: .bionic,
        latticeCellMillimetres: 12,
        latticeStrutMillimetres: 3,
        preserveRegions: []
    )

    /// σ_allow = yield / SF.
    func allowableStressPa(yieldStrengthPa: Double) -> Double {
        let sf = max(safetyFactor, 0.1)
        return yieldStrengthPa / sf
    }

    enum CodingKeys: String, CodingKey {
        case objective, safetyFactor, underutilizedThreshold
        case filterRadiusMillimetres, simpPenalty, maxIterations
        case geometryStyle, latticeCellMillimetres, latticeStrutMillimetres
        case preserveRegions
        case bionicStructure, bionicVolumeFraction, bionicMemberMillimetres, bionicMaxElements, bionicEnforceStress, bionicSymmetry
        case goal, limits
        case volumeFraction // legacy — ignored on decode
    }

    init(
        objective: TopologyObjective = .stressLimitedWeight,
        safetyFactor: Double,
        underutilizedThreshold: Double = 0.25,
        filterRadiusMillimetres: Double,
        simpPenalty: Double,
        maxIterations: Int,
        geometryStyle: TopologyGeometryStyle = .triangular,
        latticeCellMillimetres: Double = 12,
        latticeStrutMillimetres: Double = 3,
        preserveRegions: [FEMFaceRegion] = []
    ) {
        self.objective = objective
        self.safetyFactor = safetyFactor
        self.underutilizedThreshold = underutilizedThreshold
        self.filterRadiusMillimetres = filterRadiusMillimetres
        self.simpPenalty = simpPenalty
        self.maxIterations = maxIterations
        self.geometryStyle = geometryStyle
        self.latticeCellMillimetres = latticeCellMillimetres
        self.latticeStrutMillimetres = latticeStrutMillimetres
        self.preserveRegions = preserveRegions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        objective = try c.decodeIfPresent(TopologyObjective.self, forKey: .objective) ?? .stressLimitedWeight
        safetyFactor = try c.decodeIfPresent(Double.self, forKey: .safetyFactor) ?? 1.5
        underutilizedThreshold = try c.decodeIfPresent(Double.self, forKey: .underutilizedThreshold) ?? 0.25
        filterRadiusMillimetres = try c.decodeIfPresent(Double.self, forKey: .filterRadiusMillimetres) ?? 0
        simpPenalty = try c.decodeIfPresent(Double.self, forKey: .simpPenalty) ?? 3.0
        maxIterations = try c.decodeIfPresent(Int.self, forKey: .maxIterations) ?? 80
        geometryStyle = try c.decodeIfPresent(TopologyGeometryStyle.self, forKey: .geometryStyle) ?? .triangular
        latticeCellMillimetres = try c.decodeIfPresent(Double.self, forKey: .latticeCellMillimetres) ?? 12
        latticeStrutMillimetres = try c.decodeIfPresent(Double.self, forKey: .latticeStrutMillimetres) ?? 3
        preserveRegions = try c.decodeIfPresent([FEMFaceRegion].self, forKey: .preserveRegions) ?? []
        bionicStructure = (try? c.decodeIfPresent(TopologyBionicStructure.self, forKey: .bionicStructure)) ?? .bone
        bionicVolumeFraction = try c.decodeIfPresent(Double.self, forKey: .bionicVolumeFraction) ?? 0.3
        bionicMemberMillimetres = try c.decodeIfPresent(Double.self, forKey: .bionicMemberMillimetres) ?? 0
        bionicMaxElements = try c.decodeIfPresent(Int.self, forKey: .bionicMaxElements) ?? 40_000
        bionicEnforceStress = try c.decodeIfPresent(Bool.self, forKey: .bionicEnforceStress) ?? true
        bionicSymmetry = (try? c.decodeIfPresent(TopologySymmetry.self, forKey: .bionicSymmetry)) ?? .none
        goal = (try? c.decodeIfPresent(TopologyGoal.self, forKey: .goal)) ?? .volume
        limits = (try? c.decodeIfPresent(TopologyDesignLimits.self, forKey: .limits)) ?? TopologyDesignLimits()
        _ = try c.decodeIfPresent(Double.self, forKey: .volumeFraction)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(objective, forKey: .objective)
        try c.encode(safetyFactor, forKey: .safetyFactor)
        try c.encode(underutilizedThreshold, forKey: .underutilizedThreshold)
        try c.encode(filterRadiusMillimetres, forKey: .filterRadiusMillimetres)
        try c.encode(simpPenalty, forKey: .simpPenalty)
        try c.encode(maxIterations, forKey: .maxIterations)
        try c.encode(geometryStyle, forKey: .geometryStyle)
        try c.encode(latticeCellMillimetres, forKey: .latticeCellMillimetres)
        try c.encode(latticeStrutMillimetres, forKey: .latticeStrutMillimetres)
        try c.encode(preserveRegions, forKey: .preserveRegions)
        try c.encode(bionicStructure, forKey: .bionicStructure)
        try c.encode(bionicVolumeFraction, forKey: .bionicVolumeFraction)
        try c.encode(bionicMemberMillimetres, forKey: .bionicMemberMillimetres)
        try c.encode(bionicMaxElements, forKey: .bionicMaxElements)
        try c.encode(bionicEnforceStress, forKey: .bionicEnforceStress)
        if bionicSymmetry != .none { try c.encode(bionicSymmetry, forKey: .bionicSymmetry) }
        if goal != .volume { try c.encode(goal, forKey: .goal) }
        if limits != TopologyDesignLimits() { try c.encode(limits, forKey: .limits) }
    }
}
