//
//  FEMAnalysisSettings.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

enum FEMSolverBackend: String, CaseIterable, Identifiable, Codable, Sendable {
    case calculix = "CalculiX"
    case codeAster = "Code_Aster"

    var id: String { rawValue }
}

enum FEMElementOrder: String, CaseIterable, Identifiable, Codable, Sendable {
    case first = "1st order"
    case second = "2nd order"

    var id: String { rawValue }
    var title: String { self == .first ? L("1st order") : L("2nd order") }
}

enum FEMAnalysisKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case staticLinear
    case modal
    case buckling
    case dynamicTransient

    var id: String { rawValue }

    var title: String {
        switch self {
        case .staticLinear: return L("Static")
        case .modal: return L("Modal / vibration")
        case .buckling: return L("Buckling")
        case .dynamicTransient: return L("Dynamic (transient)")
        }
    }

    var isImplemented: Bool {
        self != .dynamicTransient
    }
}

/// How a moment reaches a solid face (continuum elements have no rotational DOFs).
enum FEMMomentApplication: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Area-weighted tangential nodal forces F_i ∝ A_i (â × r_i) about the axis:
    /// the traction grows linearly with the radius as in elastic torsion of a
    /// circular section; the face stays free to deform.
    case distributed
    /// `*RIGID BODY` with a reference node on the axis and a rotation node whose
    /// DOFs 1–3 carry the moment (`*CLOAD`). The face moves as a rigid disc,
    /// like a shrink-fitted hub; nearby stresses are stiffer than in reality.
    case rigidCoupling

    var id: String { rawValue }

    var title: String {
        switch self {
        case .distributed: return L("Distributed traction (face deforms)")
        case .rigidCoupling: return L("Rigid coupling (*RIGID BODY)")
        }
    }
}

struct FEMSurfaceMoment: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var region: FEMFaceRegion
    /// Moment axis in world coordinates (unit preferred).
    var axisX: Double
    var axisY: Double
    var axisZ: Double
    /// Torque magnitude [N·m].
    var magnitudeNewtonMetres: Double
    /// Axis from a coordinate system instead of the vector above; its origin
    /// fixes the axis line. Cylindrical systems only offer their z axis.
    var coordinateSystemID: UUID? = nil
    /// 0 = x′, 1 = y′, 2 = z′ of that system.
    var localAxisIndex: Int? = nil
    /// Nil keeps the legacy force couple about the node centroid.
    var application: FEMMomentApplication? = nil
    /// Point on the axis line [mm, model coordinates] for a vector axis, e.g.
    /// the axis of a face clicked in the view. Nil: the axis passes through the
    /// centroid of the moment's face nodes.
    var axisOriginX: Double? = nil
    var axisOriginY: Double? = nil
    var axisOriginZ: Double? = nil
    /// Radius of the clicked cylinder face [mm], for display only.
    var axisRadiusMillimetres: Double? = nil

    var axisOrigin: SIMD3<Double>? {
        get {
            guard let axisOriginX, let axisOriginY, let axisOriginZ else { return nil }
            return SIMD3(axisOriginX, axisOriginY, axisOriginZ)
        }
        set {
            axisOriginX = newValue?.x; axisOriginY = newValue?.y; axisOriginZ = newValue?.z
        }
    }

    /// Unit axis and, when known, a point on it [mm, model coordinates].
    func resolvedAxis(in systems: [FEMCoordinateSystem]) -> (axis: SIMD3<Double>, origin: SIMD3<Double>?)? {
        if let coordinateSystemID {
            guard let system = systems.first(where: { $0.id == coordinateSystemID }) else { return nil }
            let basis = system.basis
            let index = system.kind == .cylindrical ? 2 : min(max(localAxisIndex ?? 2, 0), 2)
            return ([basis.x, basis.y, basis.z][index], system.origin)
        }
        let axis = SIMD3(axisX, axisY, axisZ)
        guard simd_length(axis) > 1e-12 else { return nil }
        return (simd_normalize(axis), axisOrigin)
    }

    init(
        id: UUID = UUID(),
        name: String = L("Surface moment"),
        region: FEMFaceRegion,
        axisX: Double = 0,
        axisY: Double = 0,
        axisZ: Double = 1,
        magnitudeNewtonMetres: Double = 10
    ) {
        self.id = id
        self.name = name
        self.region = region
        self.axisX = axisX
        self.axisY = axisY
        self.axisZ = axisZ
        self.magnitudeNewtonMetres = magnitudeNewtonMetres
    }

    var axisSummary: String {
        String(format: L("M = %.3g N·m · axis (%.2f, %.2f, %.2f)"), magnitudeNewtonMetres, axisX, axisY, axisZ)
    }
}

/// A named, independently stored set of boundary conditions for one static run.
struct FEMLoadCase: Codable, Equatable, Identifiable, Sendable {
    var id: UUID
    var name: String
    var gravityMagnitude: Double
    var autoFixMinZ: Bool
    var surfaceLoads: [FEMSurfaceLoad]
    var surfaceMoments: [FEMSurfaceMoment]
    var surfaceSupports: [FEMSurfaceSupport]
    var rotation: FEMRotationLoad? = nil
    /// Optional so that projects from before 1.13.9 read the same and keep their signatures.
    var isExcluded: Bool? = nil
    var optimizationWeight: Double? = nil

    init(id: UUID = UUID(), name: String = L("Load case"), gravityMagnitude: Double = 9.81,
         autoFixMinZ: Bool = true, surfaceLoads: [FEMSurfaceLoad] = [],
         surfaceMoments: [FEMSurfaceMoment] = [], surfaceSupports: [FEMSurfaceSupport] = []) {
        self.id = id; self.name = name; self.gravityMagnitude = gravityMagnitude; self.autoFixMinZ = autoFixMinZ
        self.surfaceLoads = surfaceLoads; self.surfaceMoments = surfaceMoments; self.surfaceSupports = surfaceSupports
    }
}

struct FEMLoadCombinationTerm: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var loadCaseID: UUID
    var factor: Double
}

struct FEMLoadCombination: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var name: String
    var terms: [FEMLoadCombinationTerm]
}

struct FEMAnalysisSettings: Equatable, Codable, Sendable {
    var backend: FEMSolverBackend
    /// Selected entry from the project material library.
    var materialID: UUID?
    var elementSizeMillimetres: Double
    var elementOrder: FEMElementOrder
    /// CalculiX OpenMP worker count. Zero selects a conservative VM-aware default.
    var solverThreads: Int
    var analysisKind: FEMAnalysisKind
    /// Number of eigenmodes when `analysisKind == .modal`.
    var modalModeCount: Int
    /// Unsupported parts: leave the six rigid-body modes (≈ 0 Hz) out of the result.
    var modalExcludeRigidBodyModes: Bool = true
    /// Fatigue assessment of the static result.
    var fatigue: FEMFatigueSettings = .standard
    /// Large deformation, plasticity, direction-dependent stiffness, buckling.
    var nonlinear = FEMNonlinearSettings()
    /// Transient duration [s] when dynamic.
    var dynamicDurationSeconds: Double
    /// Simple gravity load magnitude [m/s²]; 0 disables.
    var gravityMagnitude: Double
    /// When true, nodes near global min-Z are fixed (useful default base clamp).
    var autoFixMinZ: Bool
    var surfaceLoads: [FEMSurfaceLoad]
    var surfaceMoments: [FEMSurfaceMoment]
    var surfaceSupports: [FEMSurfaceSupport]
    var loadCases: [FEMLoadCase]
    var activeLoadCaseID: UUID?
    var loadCombinations: [FEMLoadCombination]
    var parameterStudies: [FEMParameterStudy]
    /// Wall pressure of a CFD case applied as a load (one-way coupling).
    var cfdPressureLoad: FEMCFDPressureLoad? = nil
    /// Local coordinate systems referenced by loads and moments of every load case.
    var coordinateSystems: [FEMCoordinateSystem] = []
    var meshMethod: FEMMeshMethod = .voxel
    var tetMesh = FEMTetMeshSettings()
    var printDetail: FEMPrintDetail = .averaged
    var contact = FEMContactSettings()
    var bodies: [FEMBodySetting] = []
    var bolts: [FEMBolt] = []
    var bearings: [FEMBearing] = []
    /// Centrifugal load of a rotating part.
    var rotation: FEMRotationLoad? = nil
    var temperature = FEMTemperatureSettings()

    /// Bolts, bearings, contact and exact face loads need surface-true nodes.
    var usesConformingMesh: Bool { meshMethod == .tetrahedral }
    /// The voxel mesh resolves single print lines.
    var resolvesPrintLines: Bool { !usesConformingMesh && printDetail != .averaged }
    var hasSupport: Bool { autoFixMinZ || !surfaceSupports.isEmpty || !bearings.isEmpty }
    /// Anything that loads the part in a static analysis.
    var hasLoad: Bool {
        if abs(gravityMagnitude) > 1e-12 || !surfaceLoads.isEmpty || !surfaceMoments.isEmpty || cfdPressureLoad != nil { return true }
        if !bolts.isEmpty || (rotation?.revolutionsPerMinute ?? 0) != 0 { return true }
        if temperature.isEnabled, temperature.operatingCelsius != temperature.referenceCelsius { return true }
        return contact.isEnabled && contact.pairs.contains { $0.interferenceMillimetres > 0 }
    }

    static let standard = FEMAnalysisSettings(
        backend: .calculix,
        materialID: nil,
        elementSizeMillimetres: 2.0,
        elementOrder: .first,
        solverThreads: 0,
        analysisKind: .staticLinear,
        modalModeCount: 6,
        dynamicDurationSeconds: 1.0,
        gravityMagnitude: 9.81,
        autoFixMinZ: true,
        surfaceLoads: [],
        surfaceMoments: [],
        surfaceSupports: [],
        loadCases: [],
        activeLoadCaseID: nil,
        loadCombinations: [],
        parameterStudies: []
    )

    /// Overlay values from `kernfield-fem.json` for the active case.
    mutating func applyCaseManifest(_ manifest: CalculiXCaseManifest) {
        elementSizeMillimetres = manifest.elementSizeMillimetres
        elementOrder = manifest.elementOrder >= 2 ? .second : .first
        // A saved load case is newer than the manifest, which dates from the last mesh.
        let keepsLoads = loadCases.contains { $0.id == activeLoadCaseID }
        if !keepsLoads { gravityMagnitude = manifest.gravityMagnitude }
        backend = .calculix
        if let catalogID = manifest.materialCatalogID,
           let match = MaterialCatalog.material(catalogID: catalogID) {
            materialID = match.id
        } else if let materialID = manifest.materialID {
            self.materialID = materialID
        } else if let match = MaterialCatalog.all.first(where: { $0.name == manifest.materialName }) {
            materialID = match.id
        } else if let match = MaterialCatalog.all.first(where: {
            abs($0.youngsModulusPa - manifest.materialYoungsModulusPa) / max(manifest.materialYoungsModulusPa, 1) < 0.02
                && abs($0.densityKgM3 - manifest.materialDensityKgM3) < 50
        }) {
            materialID = match.id
        }
        guard !keepsLoads else { return }
        if let autoFixMinZ = manifest.autoFixMinZ {
            self.autoFixMinZ = autoFixMinZ
        }
        if let loads = manifest.surfaceLoads {
            surfaceLoads = loads
        }
        if let supports = manifest.surfaceSupports {
            surfaceSupports = supports
        }
    }

    enum CodingKeys: String, CodingKey {
        case backend, materialID, elementSizeMillimetres, elementOrder, solverThreads
        case analysisKind, modalModeCount, dynamicDurationSeconds
        case gravityMagnitude, autoFixMinZ, surfaceLoads, surfaceMoments, surfaceSupports, loadCases, activeLoadCaseID, loadCombinations, parameterStudies, cfdPressureLoad
        case modalExcludeRigidBodyModes, fatigue, coordinateSystems, nonlinear
        case meshMethod, tetMesh, printDetail, contact, bodies, bolts, bearings, rotation, temperature
        // legacy keys from before material picker / BC work
        case youngsModulusPa, poissonsRatio, densityKgM3
    }

    init(
        backend: FEMSolverBackend,
        materialID: UUID?,
        elementSizeMillimetres: Double,
        elementOrder: FEMElementOrder,
        solverThreads: Int = 0,
        analysisKind: FEMAnalysisKind = .staticLinear,
        modalModeCount: Int = 6,
        dynamicDurationSeconds: Double = 1,
        gravityMagnitude: Double,
        autoFixMinZ: Bool = true,
        surfaceLoads: [FEMSurfaceLoad] = [],
        surfaceMoments: [FEMSurfaceMoment] = [],
        surfaceSupports: [FEMSurfaceSupport] = [],
        loadCases: [FEMLoadCase] = [],
        activeLoadCaseID: UUID? = nil,
        loadCombinations: [FEMLoadCombination] = [],
        parameterStudies: [FEMParameterStudy] = []
    ) {
        self.backend = backend
        self.materialID = materialID
        self.elementSizeMillimetres = elementSizeMillimetres
        self.elementOrder = elementOrder
        self.solverThreads = max(0, solverThreads)
        self.analysisKind = analysisKind
        self.modalModeCount = modalModeCount
        self.dynamicDurationSeconds = dynamicDurationSeconds
        self.gravityMagnitude = gravityMagnitude
        self.autoFixMinZ = autoFixMinZ
        self.surfaceLoads = surfaceLoads
        self.surfaceMoments = surfaceMoments
        self.surfaceSupports = surfaceSupports
        self.loadCases = loadCases
        self.activeLoadCaseID = activeLoadCaseID
        self.loadCombinations = loadCombinations
        self.parameterStudies = parameterStudies
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        backend = try container.decodeIfPresent(FEMSolverBackend.self, forKey: .backend) ?? .calculix
        materialID = try container.decodeIfPresent(UUID.self, forKey: .materialID)
        elementSizeMillimetres = try container.decodeIfPresent(Double.self, forKey: .elementSizeMillimetres) ?? 2
        elementOrder = try container.decodeIfPresent(FEMElementOrder.self, forKey: .elementOrder) ?? .first
        solverThreads = max(0, try container.decodeIfPresent(Int.self, forKey: .solverThreads) ?? 0)
        analysisKind = try container.decodeIfPresent(FEMAnalysisKind.self, forKey: .analysisKind) ?? .staticLinear
        modalModeCount = try container.decodeIfPresent(Int.self, forKey: .modalModeCount) ?? 6
        dynamicDurationSeconds = try container.decodeIfPresent(Double.self, forKey: .dynamicDurationSeconds) ?? 1
        gravityMagnitude = try container.decodeIfPresent(Double.self, forKey: .gravityMagnitude) ?? 9.81
        autoFixMinZ = try container.decodeIfPresent(Bool.self, forKey: .autoFixMinZ) ?? true
        surfaceLoads = try container.decodeIfPresent([FEMSurfaceLoad].self, forKey: .surfaceLoads) ?? []
        surfaceMoments = try container.decodeIfPresent([FEMSurfaceMoment].self, forKey: .surfaceMoments) ?? []
        surfaceSupports = try container.decodeIfPresent([FEMSurfaceSupport].self, forKey: .surfaceSupports) ?? []
        loadCases = try container.decodeIfPresent([FEMLoadCase].self, forKey: .loadCases) ?? []
        activeLoadCaseID = try container.decodeIfPresent(UUID.self, forKey: .activeLoadCaseID)
        loadCombinations = try container.decodeIfPresent([FEMLoadCombination].self, forKey: .loadCombinations) ?? []
        parameterStudies = try container.decodeIfPresent([FEMParameterStudy].self, forKey: .parameterStudies) ?? []
        cfdPressureLoad = try container.decodeIfPresent(FEMCFDPressureLoad.self, forKey: .cfdPressureLoad)
        modalExcludeRigidBodyModes = try container.decodeIfPresent(Bool.self, forKey: .modalExcludeRigidBodyModes) ?? true
        fatigue = try container.decodeIfPresent(FEMFatigueSettings.self, forKey: .fatigue) ?? .standard
        coordinateSystems = try container.decodeIfPresent([FEMCoordinateSystem].self, forKey: .coordinateSystems) ?? []
        nonlinear = try container.decodeIfPresent(FEMNonlinearSettings.self, forKey: .nonlinear) ?? .init()
        meshMethod = try container.decodeIfPresent(FEMMeshMethod.self, forKey: .meshMethod) ?? .voxel
        tetMesh = try container.decodeIfPresent(FEMTetMeshSettings.self, forKey: .tetMesh) ?? .init()
        printDetail = try container.decodeIfPresent(FEMPrintDetail.self, forKey: .printDetail) ?? .averaged
        contact = try container.decodeIfPresent(FEMContactSettings.self, forKey: .contact) ?? .init()
        bodies = try container.decodeIfPresent([FEMBodySetting].self, forKey: .bodies) ?? []
        bolts = try container.decodeIfPresent([FEMBolt].self, forKey: .bolts) ?? []
        bearings = try container.decodeIfPresent([FEMBearing].self, forKey: .bearings) ?? []
        rotation = try container.decodeIfPresent(FEMRotationLoad.self, forKey: .rotation)
        temperature = try container.decodeIfPresent(FEMTemperatureSettings.self, forKey: .temperature) ?? .init()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(backend, forKey: .backend)
        try container.encodeIfPresent(materialID, forKey: .materialID)
        try container.encode(elementSizeMillimetres, forKey: .elementSizeMillimetres)
        try container.encode(elementOrder, forKey: .elementOrder)
        try container.encode(solverThreads, forKey: .solverThreads)
        try container.encode(analysisKind, forKey: .analysisKind)
        try container.encode(modalModeCount, forKey: .modalModeCount)
        try container.encode(dynamicDurationSeconds, forKey: .dynamicDurationSeconds)
        try container.encode(gravityMagnitude, forKey: .gravityMagnitude)
        try container.encode(autoFixMinZ, forKey: .autoFixMinZ)
        try container.encode(surfaceLoads, forKey: .surfaceLoads)
        try container.encode(surfaceMoments, forKey: .surfaceMoments)
        try container.encode(surfaceSupports, forKey: .surfaceSupports)
        try container.encode(loadCases, forKey: .loadCases)
        try container.encodeIfPresent(activeLoadCaseID, forKey: .activeLoadCaseID)
        try container.encode(loadCombinations, forKey: .loadCombinations)
        try container.encode(parameterStudies, forKey: .parameterStudies)
        try container.encodeIfPresent(cfdPressureLoad, forKey: .cfdPressureLoad)
        try container.encode(nonlinear, forKey: .nonlinear)
        try container.encode(modalExcludeRigidBodyModes, forKey: .modalExcludeRigidBodyModes)
        try container.encode(fatigue, forKey: .fatigue)
        try container.encode(coordinateSystems, forKey: .coordinateSystems)
        // Written only when used: solved-input signatures of projects from
        // before 1.13 stay valid.
        if meshMethod != .voxel { try container.encode(meshMethod, forKey: .meshMethod) }
        if tetMesh != .init() { try container.encode(tetMesh, forKey: .tetMesh) }
        if printDetail != .averaged { try container.encode(printDetail, forKey: .printDetail) }
        if contact != .init() { try container.encode(contact, forKey: .contact) }
        if !bodies.isEmpty { try container.encode(bodies, forKey: .bodies) }
        if !bolts.isEmpty { try container.encode(bolts, forKey: .bolts) }
        if !bearings.isEmpty { try container.encode(bearings, forKey: .bearings) }
        try container.encodeIfPresent(rotation, forKey: .rotation)
        if temperature != .init() { try container.encode(temperature, forKey: .temperature) }
    }

    func currentLoadCase(named name: String) -> FEMLoadCase {
        var snapshot = FEMLoadCase(name: name, gravityMagnitude: gravityMagnitude, autoFixMinZ: autoFixMinZ,
                                   surfaceLoads: surfaceLoads, surfaceMoments: surfaceMoments, surfaceSupports: surfaceSupports)
        snapshot.rotation = rotation
        return snapshot
    }

    mutating func apply(_ loadCase: FEMLoadCase) {
        gravityMagnitude = loadCase.gravityMagnitude; autoFixMinZ = loadCase.autoFixMinZ
        surfaceLoads = loadCase.surfaceLoads; surfaceMoments = loadCase.surfaceMoments; surfaceSupports = loadCase.surfaceSupports
        rotation = loadCase.rotation
        activeLoadCaseID = loadCase.id
    }

    func resolvedCombination(_ combination: FEMLoadCombination) -> FEMLoadCase? {
        let current = currentLoadCases
        let selected = combination.terms.compactMap { term in current.first(where: { $0.id == term.loadCaseID }).map { ($0, term.factor) } }
        guard selected.count == combination.terms.count, let first = selected.first,
              selected.allSatisfy({ $0.1.isFinite && $0.0.autoFixMinZ == first.0.autoFixMinZ && $0.0.surfaceSupports == first.0.surfaceSupports }) else { return nil }
        var result = FEMLoadCase(name: combination.name, gravityMagnitude: 0, autoFixMinZ: first.0.autoFixMinZ, surfaceSupports: first.0.surfaceSupports)
        for (loadCase, factor) in selected {
            result.gravityMagnitude += loadCase.gravityMagnitude * factor
            result.surfaceLoads += loadCase.surfaceLoads.map { var x = $0; x.magnitude *= factor; return x }
            result.surfaceMoments += loadCase.surfaceMoments.map { var x = $0; x.magnitudeNewtonMetres *= factor; return x }
            guard let rotation = loadCase.rotation, rotation.revolutionsPerMinute != 0, factor != 0 else { continue }
            // Centrifugal forces scale with n²; only one axis can be combined.
            var other = result.rotation ?? rotation
            let present = result.rotation?.revolutionsPerMinute ?? 0
            let squared = present * present + factor * rotation.revolutionsPerMinute * rotation.revolutionsPerMinute
            other.revolutionsPerMinute = rotation.revolutionsPerMinute
            guard other == rotation, squared >= 0 else { return nil }
            other.revolutionsPerMinute = squared.squareRoot()
            result.rotation = other
        }
        return result
    }
}
