//
//  CFDAnalysisSettings.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum CFDFlowDirection: String, CaseIterable, Identifiable, Codable, Sendable {
    case plusX = "+X"
    case minusX = "-X"
    case plusY = "+Y"
    case minusY = "-Y"
    case plusZ = "+Z"
    case minusZ = "-Z"

    var id: String { rawValue }

    func velocityVector(magnitude: Double) -> (Double, Double, Double) {
        switch self {
        case .plusX: return (magnitude, 0, 0)
        case .minusX: return (-magnitude, 0, 0)
        case .plusY: return (0, magnitude, 0)
        case .minusY: return (0, -magnitude, 0)
        case .plusZ: return (0, 0, magnitude)
        case .minusZ: return (0, 0, -magnitude)
        }
    }

    var unitVector: (Double, Double, Double) {
        velocityVector(magnitude: 1)
    }

    var reversed: CFDFlowDirection {
        switch self {
        case .plusX: return .minusX
        case .minusX: return .plusX
        case .plusY: return .minusY
        case .minusY: return .plusY
        case .plusZ: return .minusZ
        case .minusZ: return .plusZ
        }
    }
}

/// Records whether the Reynolds/force reference length was chosen deliberately
/// or estimated from the currently imported geometry.
enum CFDCharacteristicLengthSource: String, Codable, Sendable {
    case automaticStreamwise
    case manual
}

enum CFDSolverType: String, CaseIterable, Identifiable, Codable, Sendable {
    case simpleFoam
    case pimpleFoam
    case icoFoam

    var id: String { rawValue }
    var isImplemented: Bool { true }
    var isTransient: Bool { self != .simpleFoam }

    func supports(_ model: CFDTurbulenceModel) -> Bool {
        self != .icoFoam || model == .laminar
    }
}

/// RANS models whose start fields, schemes and solver entries CaseBuilder writes.
enum CFDTurbulenceModel: String, CaseIterable, Identifiable, Sendable {
    case laminar = "Laminar"
    case kOmegaSST
    case kEpsilon
    case spalartAllmaras = "SpalartAllmaras"

    var id: String { rawValue }
    var title: String { self == .laminar ? L("Laminar") : rawValue }
    /// Start fields written into `0/` in addition to U and p.
    var fieldNames: [String] {
        switch self {
        case .laminar: return []
        case .kOmegaSST: return ["k", "omega", "nut"]
        case .kEpsilon: return ["k", "epsilon", "nut"]
        case .spalartAllmaras: return ["nuTilda", "nut"]
        }
    }
}

/// Top-level CFD case family. Chosen first; decides which geometry/domain,
/// setup inputs and pipeline the CFD workflow shows.
enum CFDCaseKind: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Wind-tunnel domain around an imported geometry (snappyHexMesh).
    case externalFlow
    /// Freely defined rectangular box channel (dimensions, cells, per-face BCs).
    case boxChannel
    /// Geometry-free 2D Couette-Poiseuille channel (blockMesh + icoFoam).
    case channel
    /// Duct / pipe flow through geometry openings. Inlet and outlet patches
    /// are not written by CaseBuilder yet, so the case cannot be selected.
    case internalFlow

    var id: String { rawValue }
    var isAvailable: Bool { self != .internalFlow }
    var usesGeometry: Bool { self == .externalFlow || self == .internalFlow }
    /// Basic mode highlights wind tunnel vs. free box channel.
    var isSimplePrimaryChoice: Bool { self == .externalFlow || self == .boxChannel }

    var title: String {
        switch self {
        case .externalFlow: return L("External flow")
        case .boxChannel: return L("Box channel")
        case .channel: return L("Couette-Poiseuille channel")
        case .internalFlow: return L("Internal flow")
        }
    }

    /// Short title for the large basic-mode tiles.
    var simpleTitle: String {
        switch self {
        case .externalFlow: return L("Wind tunnel")
        case .boxChannel: return L("Custom box channel")
        case .channel, .internalFlow: return title
        }
    }

    var summary: String {
        switch self {
        case .externalFlow:
            return L("Imported geometry in a wind-tunnel domain. snappyHexMesh, simpleFoam/pimpleFoam/icoFoam, forces and flow fields.")
        case .boxChannel:
            return L("No geometry. Define a rectangular channel in mm, cell counts and boundary conditions on each face; blockMesh + icoFoam.")
        case .channel:
            return L("No geometry. 2D channel between two walls with one empty cell in Z; blockMesh + icoFoam and comparison with the analytical u(y) profile.")
        case .internalFlow:
            return L("In preparation: inlet and outlet openings on the geometry are not written to the OpenFOAM case yet.")
        }
    }

    var simpleSummary: String {
        switch self {
        case .externalFlow:
            return L("Place a model in a wind tunnel and look at forces and flow.")
        case .boxChannel:
            return L("Build your own box: size in mm, cells and walls you tap to set inlet, outlet or moving walls.")
        case .channel, .internalFlow:
            return summary
        }
    }

    var systemImage: String {
        switch self {
        case .externalFlow: return "wind"
        case .boxChannel: return "cube"
        case .channel: return "rectangle.split.1x2"
        case .internalFlow: return "point.topleft.down.to.point.bottomright.curvepath"
        }
    }
}

enum CFDDomainSizingMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case factors
    case manualBounds
    var id: String { rawValue }
    var title: String { self == .factors ? L("Geometry factors") : L("Exact limits") }
}

struct CFDDomainSizing: Equatable, Codable, Sendable {
    var mode: CFDDomainSizingMode = .factors
    var upstreamFactor: Double = 3
    var downstreamFactor: Double = 8
    /// Horizontal crossflow (width) clearance on each side.
    var sideFactor: Double = 3
    /// Vertical clearance above and below in free stream. Kept apart from the
    /// width so flat bodies (wings) can get headroom without a huge span.
    var verticalFactor: Double = 3
    var groundTopFactor: Double = 4
    var manualBounds: ComputationalDomain?

    static let standard = CFDDomainSizing()

    init() {}

    private enum CodingKeys: String, CodingKey {
        case mode, upstreamFactor, downstreamFactor, sideFactor, verticalFactor, groundTopFactor, manualBounds
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(CFDDomainSizingMode.self, forKey: .mode) ?? .factors
        upstreamFactor = try c.decodeIfPresent(Double.self, forKey: .upstreamFactor) ?? 3
        downstreamFactor = try c.decodeIfPresent(Double.self, forKey: .downstreamFactor) ?? 8
        sideFactor = try c.decodeIfPresent(Double.self, forKey: .sideFactor) ?? 3
        // Projects saved before the split used the side factor for the height too.
        verticalFactor = try c.decodeIfPresent(Double.self, forKey: .verticalFactor) ?? sideFactor
        groundTopFactor = try c.decodeIfPresent(Double.self, forKey: .groundTopFactor) ?? 4
        manualBounds = try c.decodeIfPresent(ComputationalDomain.self, forKey: .manualBounds)
    }

    func validationMessage(for geometry: STLBoundingBox) -> String? {
        if mode == .factors {
            let factors = [upstreamFactor, downstreamFactor, sideFactor, verticalFactor, groundTopFactor]
            return factors.allSatisfy({ $0.isFinite && $0 > 0 })
                ? nil : L("Domain factors must be finite and greater than zero.")
        }
        guard let d = manualBounds else { return L("Set all six domain limits in millimetres.") }
        let values = [d.minX, d.maxX, d.minY, d.maxY, d.minZ, d.maxZ]
        guard values.allSatisfy(\.isFinite), d.minX < d.maxX, d.minY < d.maxY, d.minZ < d.maxZ else {
            return L("Each domain minimum must be smaller than its maximum.")
        }
        guard d.minX <= geometry.minX, d.maxX >= geometry.maxX,
              d.minY <= geometry.minY, d.maxY >= geometry.maxY,
              d.minZ <= geometry.minZ, d.maxZ >= geometry.maxZ else {
            return L("The domain must contain the complete geometry.")
        }
        return nil
    }
}

enum CFDGroundMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case freeFlow = "Free stream"
    case fixedGround = "Fixed ground"
    case movingGround = "Moving ground"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .freeFlow: return L("Free stream")
        case .fixedGround: return L("Fixed ground")
        case .movingGround: return L("Moving ground")
        }
    }
}

enum CFDSideBoundaryKind: String, CaseIterable, Codable, Sendable {
    case slip, open, fixedWall, movingWall, symmetry

    var title: String {
        switch self {
        case .symmetry: return L("Symmetry plane")
        case .slip: return L("Slip / symmetry-style")
        case .open: return L("Open / ambient")
        case .fixedWall: return L("Fixed wall")
        case .movingWall: return L("Moving wall")
        }
    }
}

struct CFDSideBoundary: Equatable, Codable, Sendable {
    var kind: CFDSideBoundaryKind = .slip
    var velocityX: Double = 0
    var velocityY: Double = 0
    var velocityZ: Double = 0
}

/// How a transient solve begins. `settled` fills the domain with the target
/// speed (fastest route to averaged forces); `fromRest` starts with still air
/// and ramps the inlet up, so the flow, wake and starting vortex visibly build up.
enum CFDFlowStartMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case settled
    case fromRest

    var id: String { rawValue }

    var title: String {
        switch self {
        case .settled: return L("Start at target speed")
        case .fromRest: return L("Start from rest")
        }
    }
}

/// Which area Cd and Cl are normalised by. Cars are usually quoted per frontal
/// area, wings per planform area (span × chord, seen along the lift direction).
enum CFDReferenceAreaMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case frontal
    case planform
    case custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .frontal: return L("Frontal area")
        case .planform: return L("Planform area")
        case .custom: return L("Custom")
        }
    }
}

struct CFDAnalysisSettings: Equatable, Codable, Sendable {
    /// Projects saved before case kinds existed load as external flow.
    var caseKind: CFDCaseKind = .externalFlow
    /// Geometry-free channel benchmark, persisted with the project.
    var channel = CouetteChannelSettings()
    /// Freely defined box channel (dimensions, cells and per-face boundaries).
    var boxChannel = CFDBoxChannelSettings()
    var solver: CFDSolverType
    var inletVelocity: Double
    var cellSizeMillimetres: Double
    var flowDirection: CFDFlowDirection
    var turbulenceModel: String
    var fluid: CFDFluidKind
    /// Used when `fluid` is air/water; ignored for lookup when `fluid == .custom`.
    var temperatureCelsius: Double
    var fluidDensity: Double
    var dynamicViscosity: Double
    var characteristicLengthMetres: Double
    var characteristicLengthSource: CFDCharacteristicLengthSource
    var groundMode: CFDGroundMode
    /// Expert overrides for the four domain faces perpendicular to the flow.
    var sideBoundaries: [String: CFDSideBoundary] = [:]
    var domainSizing: CFDDomainSizing
    var groundVelocity: Double
    var endTimeOrIterations: Double
    var writeInterval: Double
    /// External aero vs internal pipe / duct flow.
    var flowConfiguration: CFDFlowConfiguration
    var openings: [CFDOpeningPatch]
    var bodyParts: [CFDBodyPart]
    var referenceAreaMode: CFDReferenceAreaMode = .frontal
    /// Used when `referenceAreaMode == .custom`.
    var customReferenceAreaSquareMetres: Double = 0.1
    /// Transient only.
    var flowStartMode: CFDFlowStartMode = .settled
    /// Transient only: vortex frames written during the solve for the time video (0 = off).
    var animationFrameCount: Int = 60
    /// Block topology of the blockMesh background (external flow only).
    var meshTopology: CFDMeshTopology = .cartesian
    /// Weighted combination of compatible force-coefficient evaluations.
    /// Display only: raw results and the case are never changed by it.
    var evaluationBlend = CFDEvaluationBlendSettings()
    /// Half model: cut the wind tunnel at the body's mid-plane and solve the
    /// +span half with a symmetry plane (see `CFDSymmetryPlane`).
    var usesSymmetryPlane = false
    /// Rotating body or body parts (rotor shaft, wheels) in the still tunnel.
    var rotatingParts: [CFDRotatingPart] = []

    /// The symmetry plane only exists for the wind-tunnel case.
    var appliesSymmetryPlane: Bool { usesSymmetryPlane && caseKind == .externalFlow }

    /// Domain faces solved as OpenFOAM `symmetryPlane`: the half-model
    /// mid-plane plus every side face set to `.symmetry`. Inlet, outlet and a
    /// ground wall never are, whatever is stored for them.
    var symmetryPatchNames: [String] {
        guard caseKind == .externalFlow else { return [] }
        let frame = CFDFlowFrame(flowDirection: flowDirection)
        var excluded: Set<String> = [frame.inletPatch, frame.outletPatch]
        if groundMode != .freeFlow { excluded.insert("zmin") }
        let half = appliesSymmetryPlane ? CFDSymmetryPlane.patchName(flowDirection: flowDirection) : nil
        return ["xmin", "xmax", "ymin", "ymax", "zmin", "zmax"].filter { name in
            !excluded.contains(name) && (name == half || sideBoundaries[name]?.kind == .symmetry)
        }
    }

    var reynoldsNumber: Double {
        guard dynamicViscosity > 0 else { return 0 }
        return fluidDensity * inletVelocity * characteristicLengthMetres / dynamicViscosity
    }

    var velocityDescription: String {
        let v = flowDirection.velocityVector(magnitude: inletVelocity)
        return String(format: "U = (%.3f, %.3f, %.3f) m/s", v.0, v.1, v.2)
    }

    var fluidPropertySummary: String {
        String(
            format: "ρ = %.4f kg/m³ · μ = %.3e Pa·s",
            fluidDensity,
            dynamicViscosity
        )
    }

    /// Keep ρ/μ in sync with fluid + temperature (no-op for Custom).
    mutating func refreshDerivedFluidProperties() {
        guard let values = FluidProperties.evaluate(fluid: fluid, temperatureCelsius: temperatureCelsius) else {
            return
        }
        fluidDensity = values.density
        dynamicViscosity = values.dynamicViscosity
    }

    mutating func selectFluid(_ newFluid: CFDFluidKind) {
        fluid = newFluid
        if newFluid.allowsTemperatureLookup {
            temperatureCelsius = newFluid.defaultTemperatureCelsius
            refreshDerivedFluidProperties()
        }
    }

    mutating func setTemperatureCelsius(_ newTemperature: Double) {
        temperatureCelsius = newTemperature
        refreshDerivedFluidProperties()
    }

    static let standard: CFDAnalysisSettings = {
        var settings = CFDAnalysisSettings(
            solver: .simpleFoam,
            inletVelocity: 30,
            cellSizeMillimetres: 50,
            flowDirection: .plusX,
            turbulenceModel: "kOmegaSST",
            fluid: .air,
            temperatureCelsius: 15,
            fluidDensity: 1.225,
            dynamicViscosity: 1.81e-5,
            characteristicLengthMetres: 0.06,
            groundMode: .freeFlow,
            domainSizing: .standard,
            groundVelocity: 30,
            endTimeOrIterations: 500,
            writeInterval: 50,
            flowConfiguration: .external,
            openings: [],
            bodyParts: []
        )
        settings.refreshDerivedFluidProperties()
        return settings
    }()

    enum CodingKeys: String, CodingKey {
        case caseKind, channel, boxChannel
        case solver, inletVelocity, cellSizeMillimetres, flowDirection, turbulenceModel
        case fluid, temperatureCelsius, fluidDensity, dynamicViscosity
        case characteristicLengthMetres, characteristicLengthSource, groundMode, sideBoundaries, domainSizing, groundVelocity
        case endTimeOrIterations, writeInterval
        case flowConfiguration, openings, bodyParts
        case referenceAreaMode, customReferenceAreaSquareMetres
        case flowStartMode, animationFrameCount
        case meshTopology, evaluationBlend
        case usesSymmetryPlane, rotatingParts
    }

    init(
        solver: CFDSolverType,
        inletVelocity: Double,
        cellSizeMillimetres: Double,
        flowDirection: CFDFlowDirection,
        turbulenceModel: String,
        fluid: CFDFluidKind,
        temperatureCelsius: Double,
        fluidDensity: Double,
        dynamicViscosity: Double,
        characteristicLengthMetres: Double,
        characteristicLengthSource: CFDCharacteristicLengthSource = .manual,
        groundMode: CFDGroundMode,
        domainSizing: CFDDomainSizing = .standard,
        groundVelocity: Double,
        endTimeOrIterations: Double,
        writeInterval: Double,
        flowConfiguration: CFDFlowConfiguration = .external,
        openings: [CFDOpeningPatch] = [],
        bodyParts: [CFDBodyPart] = []
    ) {
        self.solver = solver
        self.inletVelocity = inletVelocity
        self.cellSizeMillimetres = cellSizeMillimetres
        self.flowDirection = flowDirection
        self.turbulenceModel = turbulenceModel
        self.fluid = fluid
        self.temperatureCelsius = temperatureCelsius
        self.fluidDensity = fluidDensity
        self.dynamicViscosity = dynamicViscosity
        self.characteristicLengthMetres = characteristicLengthMetres
        self.characteristicLengthSource = characteristicLengthSource
        self.groundMode = groundMode
        self.domainSizing = domainSizing
        self.groundVelocity = groundVelocity
        self.endTimeOrIterations = endTimeOrIterations
        self.writeInterval = writeInterval
        self.flowConfiguration = flowConfiguration
        self.openings = openings
        self.bodyParts = bodyParts
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedKind = (try? c.decodeIfPresent(CFDCaseKind.self, forKey: .caseKind)) ?? .externalFlow
        // Internal flow was never written to a case; keep its openings but open as external.
        caseKind = decodedKind.isAvailable ? decodedKind : .externalFlow
        channel = (try? c.decodeIfPresent(CouetteChannelSettings.self, forKey: .channel)) ?? CouetteChannelSettings()
        boxChannel = (try? c.decodeIfPresent(CFDBoxChannelSettings.self, forKey: .boxChannel)) ?? CFDBoxChannelSettings()
        solver = try c.decodeIfPresent(CFDSolverType.self, forKey: .solver) ?? .simpleFoam
        inletVelocity = try c.decodeIfPresent(Double.self, forKey: .inletVelocity) ?? 30
        cellSizeMillimetres = try c.decodeIfPresent(Double.self, forKey: .cellSizeMillimetres) ?? 50
        flowDirection = try c.decodeIfPresent(CFDFlowDirection.self, forKey: .flowDirection) ?? .plusX
        turbulenceModel = try c.decodeIfPresent(String.self, forKey: .turbulenceModel) ?? "kOmegaSST"
        fluid = try c.decodeIfPresent(CFDFluidKind.self, forKey: .fluid) ?? .air
        temperatureCelsius = try c.decodeIfPresent(Double.self, forKey: .temperatureCelsius) ?? 15
        fluidDensity = try c.decodeIfPresent(Double.self, forKey: .fluidDensity) ?? 1.225
        dynamicViscosity = try c.decodeIfPresent(Double.self, forKey: .dynamicViscosity) ?? 1.81e-5
        characteristicLengthMetres = try c.decodeIfPresent(Double.self, forKey: .characteristicLengthMetres) ?? 0.06
        // Existing project files contain a user-entered value and must retain it.
        characteristicLengthSource = try c.decodeIfPresent(CFDCharacteristicLengthSource.self, forKey: .characteristicLengthSource) ?? .manual
        groundMode = try c.decodeIfPresent(CFDGroundMode.self, forKey: .groundMode) ?? .freeFlow
        sideBoundaries = try c.decodeIfPresent([String: CFDSideBoundary].self, forKey: .sideBoundaries) ?? [:]
        domainSizing = try c.decodeIfPresent(CFDDomainSizing.self, forKey: .domainSizing) ?? .standard
        groundVelocity = try c.decodeIfPresent(Double.self, forKey: .groundVelocity) ?? 30
        endTimeOrIterations = try c.decodeIfPresent(Double.self, forKey: .endTimeOrIterations) ?? 500
        writeInterval = try c.decodeIfPresent(Double.self, forKey: .writeInterval) ?? 50
        flowConfiguration = try c.decodeIfPresent(CFDFlowConfiguration.self, forKey: .flowConfiguration) ?? .external
        openings = try c.decodeIfPresent([CFDOpeningPatch].self, forKey: .openings) ?? []
        let decodedBodyParts = try c.decodeIfPresent([CFDBodyPart].self, forKey: .bodyParts) ?? []
        // Earlier builds inserted these two demonstration entries into every new
        // project although a case contains only one `vehicle` surface patch.
        bodyParts = Self.isLegacyDemoBodyParts(decodedBodyParts) ? [] : decodedBodyParts
        referenceAreaMode = try c.decodeIfPresent(CFDReferenceAreaMode.self, forKey: .referenceAreaMode) ?? .frontal
        customReferenceAreaSquareMetres = try c.decodeIfPresent(Double.self, forKey: .customReferenceAreaSquareMetres) ?? 0.1
        flowStartMode = try c.decodeIfPresent(CFDFlowStartMode.self, forKey: .flowStartMode) ?? .settled
        animationFrameCount = try c.decodeIfPresent(Int.self, forKey: .animationFrameCount) ?? 60
        meshTopology = (try? c.decodeIfPresent(CFDMeshTopology.self, forKey: .meshTopology)) ?? .cartesian
        evaluationBlend = (try? c.decodeIfPresent(CFDEvaluationBlendSettings.self, forKey: .evaluationBlend)) ?? CFDEvaluationBlendSettings()
        usesSymmetryPlane = try c.decodeIfPresent(Bool.self, forKey: .usesSymmetryPlane) ?? false
        rotatingParts = (try? c.decodeIfPresent([CFDRotatingPart].self, forKey: .rotatingParts)) ?? []
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(caseKind, forKey: .caseKind)
        try c.encode(channel, forKey: .channel)
        try c.encode(boxChannel, forKey: .boxChannel)
        try c.encode(solver, forKey: .solver)
        try c.encode(inletVelocity, forKey: .inletVelocity)
        try c.encode(cellSizeMillimetres, forKey: .cellSizeMillimetres)
        try c.encode(flowDirection, forKey: .flowDirection)
        try c.encode(turbulenceModel, forKey: .turbulenceModel)
        try c.encode(fluid, forKey: .fluid)
        try c.encode(temperatureCelsius, forKey: .temperatureCelsius)
        try c.encode(fluidDensity, forKey: .fluidDensity)
        try c.encode(dynamicViscosity, forKey: .dynamicViscosity)
        try c.encode(characteristicLengthMetres, forKey: .characteristicLengthMetres)
        try c.encode(characteristicLengthSource, forKey: .characteristicLengthSource)
        try c.encode(groundMode, forKey: .groundMode)
        try c.encode(sideBoundaries, forKey: .sideBoundaries)
        try c.encode(domainSizing, forKey: .domainSizing)
        try c.encode(groundVelocity, forKey: .groundVelocity)
        try c.encode(endTimeOrIterations, forKey: .endTimeOrIterations)
        try c.encode(writeInterval, forKey: .writeInterval)
        try c.encode(flowConfiguration, forKey: .flowConfiguration)
        try c.encode(openings, forKey: .openings)
        try c.encode(bodyParts, forKey: .bodyParts)
        try c.encode(referenceAreaMode, forKey: .referenceAreaMode)
        try c.encode(customReferenceAreaSquareMetres, forKey: .customReferenceAreaSquareMetres)
        try c.encode(flowStartMode, forKey: .flowStartMode)
        try c.encode(animationFrameCount, forKey: .animationFrameCount)
        try c.encode(meshTopology, forKey: .meshTopology)
        try c.encode(evaluationBlend, forKey: .evaluationBlend)
        try c.encode(usesSymmetryPlane, forKey: .usesSymmetryPlane)
        try c.encode(rotatingParts, forKey: .rotatingParts)
    }

    /// Top-level setting names that differ (for messages, not for logic).
    static func changedFields(from old: CFDAnalysisSettings, to new: CFDAnalysisSettings) -> [String] {
        func dictionary(_ settings: CFDAnalysisSettings) -> [String: Any] {
            guard let data = try? JSONEncoder().encode(settings),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
            return object
        }
        let lhs = dictionary(old), rhs = dictionary(new)
        return Set(lhs.keys).union(rhs.keys).sorted().filter { key in
            !((lhs[key] as? NSObject)?.isEqual(rhs[key]) ?? (rhs[key] == nil))
        }
    }

    /// The flow start is baked into `0/U` when a case is created; read it from
    /// there, so cases saved before the setting was stored compare correctly.
    static func flowStartMode(ofCaseAt casePath: String) -> CFDFlowStartMode? {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent("0/U")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return text.contains("uniformFixedValue") ? .fromRest : .settled
    }

    /// Overlay values written into `kernfield-case.json` when the case was created.
    mutating func applyCaseMetadata(_ meta: CaseMetadata) {
        inletVelocity = meta.inletVelocity
        groundVelocity = meta.groundVelocity > 0 ? meta.groundVelocity : meta.inletVelocity
        cellSizeMillimetres = meta.cellSize
        characteristicLengthMetres = meta.characteristicLength
        characteristicLengthSource = .manual
        fluidDensity = meta.fluidDensity
        dynamicViscosity = meta.dynamicViscosity
        turbulenceModel = meta.turbulenceModel
        endTimeOrIterations = meta.simulationEndTime
        writeInterval = meta.writeInterval
        if let solver = CFDSolverType(rawValue: meta.solver) {
            self.solver = solver
        }
        if let flow = CFDFlowDirection(rawValue: meta.flowDirection) {
            flowDirection = flow
        }
        // Case metadata stores German GroundMode raw values from SimulationSettings.
        switch meta.groundMode {
        case GroundMode.freeFlow.rawValue, CFDGroundMode.freeFlow.rawValue:
            groundMode = .freeFlow
        case GroundMode.fixedGround.rawValue, CFDGroundMode.fixedGround.rawValue:
            groundMode = .fixedGround
        case GroundMode.movingGround.rawValue, CFDGroundMode.movingGround.rawValue:
            groundMode = .movingGround
        default:
            break
        }
        if let rawFluid = meta.fluidKind, let storedFluid = CFDFluidKind(rawValue: rawFluid) {
            fluid = storedFluid
            if let storedTemperature = meta.temperatureCelsius {
                temperatureCelsius = storedTemperature
            }
        } else if let inferred = FluidProperties.inferPreset(
            density: fluidDensity,
            dynamicViscosity: dynamicViscosity,
            preferredTemperatureCelsius: temperatureCelsius
        ) {
            // Older cases did not store the preset. Recover it where their
            // physical values unambiguously match the built-in tables.
            fluid = inferred.fluid
            temperatureCelsius = inferred.temperatureCelsius
        } else {
            fluid = .custom
        }
    }

    private static func isLegacyDemoBodyParts(_ parts: [CFDBodyPart]) -> Bool {
        guard parts.count == 2 else { return false }
        let names = Set(parts.map(\.name))
        return names == ["Main body", "Wheel FL"]
    }
}

struct ComputationalDomain: Equatable, Codable, Sendable {
    var minX: Double
    var maxX: Double
    var minY: Double
    var maxY: Double
    var minZ: Double
    var maxZ: Double

    var length: Double { maxX - minX }
    var width: Double { maxY - minY }
    var height: Double { maxZ - minZ }

    var center: (Double, Double, Double) {
        ((minX + maxX) / 2, (minY + maxY) / 2, (minZ + maxZ) / 2)
    }
}

enum DomainCalculator {
    static func calculate(
        for boundingBox: STLBoundingBox,
        flowDirection: CFDFlowDirection,
        groundMode: CFDGroundMode,
        sizing: CFDDomainSizing = .standard
    ) -> ComputationalDomain {
        let length = max(boundingBox.length, 1)
        let width = max(boundingBox.width, 1)
        let height = max(boundingBox.height, 1)

        let upstream = max(0, sizing.upstreamFactor)
        let downstream = max(0, sizing.downstreamFactor)
        let side = max(0, sizing.sideFactor)
        var minX = boundingBox.minX - side * length
        var maxX = boundingBox.maxX + side * length
        var minY = boundingBox.minY - side * width
        var maxY = boundingBox.maxY + side * width
        let vertical = max(0, sizing.verticalFactor)
        var minZ = boundingBox.minZ - vertical * height
        var maxZ = boundingBox.maxZ + vertical * height

        switch flowDirection {
        case .plusX:
            minX = boundingBox.minX - upstream * length
            maxX = boundingBox.maxX + downstream * length
        case .minusX:
            minX = boundingBox.minX - downstream * length
            maxX = boundingBox.maxX + upstream * length
        case .plusY:
            minY = boundingBox.minY - upstream * width
            maxY = boundingBox.maxY + downstream * width
        case .minusY:
            minY = boundingBox.minY - downstream * width
            maxY = boundingBox.maxY + upstream * width
        case .plusZ:
            minZ = boundingBox.minZ - upstream * height
            maxZ = boundingBox.maxZ + downstream * height
        case .minusZ:
            minZ = boundingBox.minZ - downstream * height
            maxZ = boundingBox.maxZ + upstream * height
        }

        if groundMode != .freeFlow {
            minZ = boundingBox.minZ
            maxZ = boundingBox.maxZ + max(0, sizing.groundTopFactor) * height
        }

        return ComputationalDomain(
            minX: minX, maxX: maxX,
            minY: minY, maxY: maxY,
            minZ: minZ, maxZ: maxZ
        )
    }
}

enum ReferenceAreaCalculator {
    /// Frontal area estimate in m² (STL coordinates assumed millimetres).
    static func estimatedArea(for boundingBox: STLBoundingBox, flowDirection: CFDFlowDirection) -> Double {
        let lengthM = boundingBox.length / 1000
        let widthM = boundingBox.width / 1000
        let heightM = boundingBox.height / 1000

        switch flowDirection {
        case .plusX, .minusX: return max(widthM * heightM, 1e-6)
        case .plusY, .minusY: return max(lengthM * heightM, 1e-6)
        case .plusZ, .minusZ: return max(lengthM * widthM, 1e-6)
        }
    }

    /// Area seen along the lift direction (m²). Lift is +Z for horizontal flow
    /// and +Y for flow along Z, matching the forceCoeffs `liftDir`.
    static func planformArea(for boundingBox: STLBoundingBox, flowDirection: CFDFlowDirection) -> Double {
        let lengthM = boundingBox.length / 1000
        let widthM = boundingBox.width / 1000
        let heightM = boundingBox.height / 1000

        switch flowDirection {
        case .plusX, .minusX, .plusY, .minusY: return max(lengthM * widthM, 1e-6)
        case .plusZ, .minusZ: return max(lengthM * heightM, 1e-6)
        }
    }

    static func area(
        mode: CFDReferenceAreaMode,
        customSquareMetres: Double,
        boundingBox: STLBoundingBox,
        flowDirection: CFDFlowDirection
    ) -> Double {
        switch mode {
        case .frontal: return estimatedArea(for: boundingBox, flowDirection: flowDirection)
        case .planform: return planformArea(for: boundingBox, flowDirection: flowDirection)
        case .custom: return max(customSquareMetres, 1e-6)
        }
    }
}

enum CharacteristicLengthCalculator {
    /// Returns the bounding-box extent along the freestream direction in metres.
    /// This is a useful import default for an aligned wing (its chord), vehicle,
    /// or duct. It is intentionally only a default: rotated geometry and special
    /// aerodynamic reference conventions require a manual value.
    static func streamwiseLength(for boundingBox: STLBoundingBox, flowDirection: CFDFlowDirection) -> Double {
        let millimetres: Double
        switch flowDirection {
        case .plusX, .minusX:
            millimetres = boundingBox.length
        case .plusY, .minusY:
            millimetres = boundingBox.width
        case .plusZ, .minusZ:
            millimetres = boundingBox.height
        }
        return max(millimetres / 1000, 1e-4)
    }
}
