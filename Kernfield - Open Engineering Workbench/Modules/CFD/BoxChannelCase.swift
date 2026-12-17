//
//  BoxChannelCase.swift
//  Kernfield - Open Engineering Workbench
//
//  User-defined rectangular (box) channel: dimensions in mm, cells per axis and
//  one boundary condition per face (inlet, outlet, fixed/moving wall, slip,
//  empty). Exported as a blockMesh + icoFoam/simpleFoam case. The standard wind tunnel and
//  the 2D Couette-Poiseuille channel are unaffected.
//

import Foundation

// MARK: - Faces

/// The six faces of the box. Axis-aligned; X/Y/Z run from 0 to the box size.
enum CFDBoxFace: String, CaseIterable, Identifiable, Codable, Sendable, Comparable {
    case xMin, xMax, yMin, yMax, zMin, zMax

    var id: String { rawValue }

    /// 0 = X, 1 = Y, 2 = Z.
    var axis: Int {
        switch self {
        case .xMin, .xMax: return 0
        case .yMin, .yMax: return 1
        case .zMin, .zMax: return 2
        }
    }

    var isMaxSide: Bool { self == .xMax || self == .yMax || self == .zMax }

    /// Outward unit normal.
    var outwardNormal: CFDVector3 {
        var n = CFDVector3.zero
        n[axis] = isMaxSide ? 1 : -1
        return n
    }

    var opposite: CFDBoxFace {
        switch self {
        case .xMin: return .xMax
        case .xMax: return .xMin
        case .yMin: return .yMax
        case .yMax: return .yMin
        case .zMin: return .zMax
        case .zMax: return .zMin
        }
    }

    /// OpenFOAM patch name written to blockMeshDict and the field files.
    var patchName: String { rawValue }

    /// blockMesh face with the standard hex vertex numbering (outward normal by right-hand rule).
    var blockMeshFace: String {
        switch self {
        case .xMin: return "(0 4 7 3)"
        case .xMax: return "(1 2 6 5)"
        case .yMin: return "(0 1 5 4)"
        case .yMax: return "(3 7 6 2)"
        case .zMin: return "(0 3 2 1)"
        case .zMax: return "(4 5 6 7)"
        }
    }

    /// Axis names are language-neutral.
    var title: String {
        switch self {
        case .xMin: return "X min"
        case .xMax: return "X max"
        case .yMin: return "Y min"
        case .yMax: return "Y max"
        case .zMin: return "Z min"
        case .zMax: return "Z max"
        }
    }

    static func < (lhs: CFDBoxFace, rhs: CFDBoxFace) -> Bool {
        allCases.firstIndex(of: lhs)! < allCases.firstIndex(of: rhs)!
    }
}

struct CFDVector3: Equatable, Codable, Sendable {
    var x: Double = 0
    var y: Double = 0
    var z: Double = 0

    static let zero = CFDVector3()

    subscript(axis: Int) -> Double {
        get { axis == 0 ? x : (axis == 1 ? y : z) }
        set {
            switch axis {
            case 0: x = newValue
            case 1: y = newValue
            default: z = newValue
            }
        }
    }

    var isFinite: Bool { x.isFinite && y.isFinite && z.isFinite }
    var length: Double { (x * x + y * y + z * z).squareRoot() }
    func dot(_ o: CFDVector3) -> Double { x * o.x + y * o.y + z * o.z }
    func scaled(_ f: Double) -> CFDVector3 { CFDVector3(x: x * f, y: y * f, z: z * f) }
}

// MARK: - Boundary conditions

enum CFDBoxBoundaryKind: String, CaseIterable, Identifiable, Codable, Sendable {
    case inlet, outlet, fixedWall, movingWall, slip, symmetry, empty

    var id: String { rawValue }

    var title: String {
        switch self {
        case .inlet: return L("Inlet")
        case .outlet: return L("Outlet")
        case .fixedWall: return L("Fixed wall")
        case .movingWall: return L("Moving wall")
        case .slip: return L("Slip wall")
        case .symmetry: return L("Symmetry plane")
        case .empty: return L("Empty (2D)")
        }
    }

    var isOpening: Bool { self == .inlet || self == .outlet }
    var isWall: Bool { self == .fixedWall || self == .movingWall }
    /// Velocity conditions the face may use; walls, slip and empty set U themselves.
    var allowedVelocityConditions: [CFDBoxVelocityCondition] {
        isOpening ? CFDBoxVelocityCondition.allCases : []
    }
    /// Pressure conditions the face may use.
    var allowedPressureConditions: [CFDBoxPressureCondition] {
        switch self {
        case .inlet, .outlet: return CFDBoxPressureCondition.allCases
        case .fixedWall, .movingWall: return [.zeroGradient, .fixedGradient]
        case .slip, .symmetry, .empty: return []
        }
    }
}

enum CFDBoxVelocityCondition: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Prescribed velocity vector (Dirichlet).
    case fixedValue
    /// ∂U/∂n = 0.
    case zeroGradient
    /// Prescribed ∂U/∂n [1/s].
    case fixedGradient
    /// Velocity from the flux through a face with prescribed pressure; allows backflow.
    case pressureInletOutlet

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fixedValue: return L("Fixed velocity")
        case .zeroGradient: return L("Zero gradient")
        case .fixedGradient: return L("Fixed velocity gradient")
        case .pressureInletOutlet: return L("From pressure (in/out)")
        }
    }
}

enum CFDBoxPressureCondition: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Prescribed gauge pressure [Pa] (Dirichlet).
    case fixedValue
    /// ∂p/∂n = 0.
    case zeroGradient
    /// Prescribed ∂p/∂n [Pa/m].
    case fixedGradient

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fixedValue: return L("Fixed pressure")
        case .zeroGradient: return L("Zero gradient")
        case .fixedGradient: return L("Fixed pressure gradient")
        }
    }
}

/// Boundary condition of one box face. Unused values are kept so switching the
/// kind back and forth in the editor does not lose input.
struct CFDBoxFaceBoundary: Equatable, Codable, Sendable {
    var kind: CFDBoxBoundaryKind = .fixedWall
    var velocityCondition: CFDBoxVelocityCondition = .zeroGradient
    var pressureCondition: CFDBoxPressureCondition = .zeroGradient
    /// Inlet/outlet velocity (fixedValue) or wall velocity (movingWall) [m/s].
    var velocity = CFDVector3()
    /// ∂U/∂n along the outward normal [1/s].
    var velocityGradient = CFDVector3()
    /// Gauge pressure [Pa].
    var pressurePascal: Double = 0
    /// ∂p/∂n along the outward normal [Pa/m].
    var pressureGradientPascalPerMetre: Double = 0

    init(kind: CFDBoxBoundaryKind = .fixedWall) {
        self.kind = kind
        normalizeConditions()
    }

    static func velocityInlet(_ velocity: CFDVector3) -> CFDBoxFaceBoundary {
        var b = CFDBoxFaceBoundary(kind: .inlet)
        b.velocityCondition = .fixedValue
        b.pressureCondition = .zeroGradient
        b.velocity = velocity
        return b
    }

    static func pressureOpening(_ kind: CFDBoxBoundaryKind, pascal: Double) -> CFDBoxFaceBoundary {
        var b = CFDBoxFaceBoundary(kind: kind)
        b.velocityCondition = kind == .outlet ? .zeroGradient : .pressureInletOutlet
        b.pressureCondition = .fixedValue
        b.pressurePascal = pascal
        return b
    }

    static func movingWall(_ velocity: CFDVector3) -> CFDBoxFaceBoundary {
        var b = CFDBoxFaceBoundary(kind: .movingWall)
        b.velocity = velocity
        return b
    }

    /// Changes the kind and picks sensible conditions for it.
    mutating func setKind(_ newKind: CFDBoxBoundaryKind) {
        guard newKind != kind else { return }
        kind = newKind
        switch newKind {
        case .inlet:
            velocityCondition = .fixedValue
            pressureCondition = .zeroGradient
        case .outlet:
            velocityCondition = .zeroGradient
            pressureCondition = .fixedValue
        default:
            break
        }
        normalizeConditions()
    }

    /// Clamps conditions to those the kind allows (also after decoding).
    mutating func normalizeConditions() {
        let velocities = kind.allowedVelocityConditions
        if !velocities.isEmpty, !velocities.contains(velocityCondition) { velocityCondition = velocities[0] }
        let pressures = kind.allowedPressureConditions
        if !pressures.isEmpty, !pressures.contains(pressureCondition) { pressureCondition = .zeroGradient }
    }

    /// Effective velocity condition (walls/slip/empty have none of their own).
    var effectiveVelocityCondition: CFDBoxVelocityCondition? {
        kind.isOpening ? velocityCondition : nil
    }

    /// Effective pressure condition; slip and empty are always zero-gradient/empty.
    var effectivePressureCondition: CFDBoxPressureCondition? {
        kind.allowedPressureConditions.isEmpty ? nil : pressureCondition
    }

    var hasFixedPressure: Bool { effectivePressureCondition == .fixedValue }
    var hasFixedVelocity: Bool { effectiveVelocityCondition == .fixedValue }

    private enum CodingKeys: String, CodingKey {
        case kind, velocityCondition, pressureCondition, velocity, velocityGradient
        case pressurePascal, pressureGradientPascalPerMetre
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decodeIfPresent(CFDBoxBoundaryKind.self, forKey: .kind)) ?? .fixedWall
        velocityCondition = (try? c.decodeIfPresent(CFDBoxVelocityCondition.self, forKey: .velocityCondition)) ?? .zeroGradient
        pressureCondition = (try? c.decodeIfPresent(CFDBoxPressureCondition.self, forKey: .pressureCondition)) ?? .zeroGradient
        velocity = (try? c.decodeIfPresent(CFDVector3.self, forKey: .velocity)) ?? CFDVector3()
        velocityGradient = (try? c.decodeIfPresent(CFDVector3.self, forKey: .velocityGradient)) ?? CFDVector3()
        pressurePascal = (try? c.decodeIfPresent(Double.self, forKey: .pressurePascal)) ?? 0
        pressureGradientPascalPerMetre = (try? c.decodeIfPresent(Double.self, forKey: .pressureGradientPascalPerMetre)) ?? 0
        normalizeConditions()
    }
}

// MARK: - Settings

enum CFDBoxChannelPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    /// 3D duct: velocity inlet at X min, pressure outlet at X max, fixed walls.
    case duct
    /// 2D pressure-driven channel between two plates (Z faces empty).
    case pressureDrivenChannel
    /// Closed 2D cavity driven by a moving top wall.
    case lidDrivenCavity
    case couettePoiseuille

    var id: String { rawValue }

    var title: String {
        switch self {
        case .duct: return L("Rectangular duct")
        case .pressureDrivenChannel: return L("Pressure-driven 2D channel")
        case .lidDrivenCavity: return L("Lid-driven cavity")
        case .couettePoiseuille: return "Couette-Poiseuille · Übung 5"
        }
    }
}

enum CFDBoxConvectionScheme: String, CaseIterable, Identifiable, Codable, Sendable {
    case boundedUpwind, boundedLinearUpwind, linearUpwind, boundedQUICK
    var id: String { rawValue }
    var title: String {
        switch self {
        case .boundedUpwind: return "bounded Gauss upwind · 1. Ordnung"
        case .boundedLinearUpwind: return "bounded Gauss linearUpwind · 2. Ordnung"
        case .linearUpwind: return "Gauss linearUpwind · 2. Ordnung"
        case .boundedQUICK: return "bounded Gauss QUICK · 2. Ordnung"
        }
    }
    var foamValue: String {
        switch self {
        case .boundedUpwind: return "bounded Gauss upwind"
        case .boundedLinearUpwind: return "bounded Gauss linearUpwind grad(U)"
        case .linearUpwind: return "Gauss linearUpwind grad(U)"
        case .boundedQUICK: return "bounded Gauss QUICK"
        }
    }
}

/// Freely defined box channel. X/Y/Z are the box axes; all sizes in mm.
struct CFDBoxChannelSettings: Equatable, Codable, Sendable {
    static let maximumCellsPerAxis = 2_000
    static let maximumTotalCells = 2_000_000
    static let maximumDimensionMillimetres = 100_000.0

    var sizeMillimetres = CFDVector3(x: 100, y: 20, z: 20)
    var cellsX: Int = 50
    var cellsY: Int = 10
    var cellsZ: Int = 10
    var boundaries: [CFDBoxFace: CFDBoxFaceBoundary] = Self.ductBoundaries
    var density: Double = 1.204
    var dynamicViscosity: Double = 18.13e-6
    var endTime: Double = 0.5
    /// Target Courant number used to derive Δt.
    var maximumCourant: Double = 0.5
    /// Number of written time directories.
    var writeCount: Int = 10
    var solver: CFDSolverType = .icoFoam
    var convectionScheme: CFDBoxConvectionScheme = .boundedUpwind
    var simpleConsistent = true
    var pressureResidual: Double = 1e-3
    var velocityResidual: Double = 1e-3
    var pressureRelaxation: Double = 0.3
    var velocityRelaxation: Double = 0.7
    var iterations: Int = 2000

    init() {}

    init(preset: CFDBoxChannelPreset) {
        apply(preset)
    }

    private static var ductBoundaries: [CFDBoxFace: CFDBoxFaceBoundary] {
        var result = Dictionary(uniqueKeysWithValues: CFDBoxFace.allCases.map { ($0, CFDBoxFaceBoundary(kind: .fixedWall)) })
        result[.xMin] = .velocityInlet(CFDVector3(x: 1))
        result[.xMax] = .pressureOpening(.outlet, pascal: 0)
        return result
    }

    mutating func apply(_ preset: CFDBoxChannelPreset) {
        switch preset {
        case .duct:
            sizeMillimetres = CFDVector3(x: 100, y: 20, z: 20)
            (cellsX, cellsY, cellsZ) = (50, 10, 10)
            boundaries = Self.ductBoundaries
            endTime = 0.5
        case .pressureDrivenChannel:
            sizeMillimetres = CFDVector3(x: 20, y: 1, z: 10)
            (cellsX, cellsY, cellsZ) = (100, 10, 1)
            boundaries = [
                .xMin: .pressureOpening(.inlet, pascal: 80),
                .xMax: .pressureOpening(.outlet, pascal: 0),
                .yMin: CFDBoxFaceBoundary(kind: .fixedWall),
                .yMax: CFDBoxFaceBoundary(kind: .fixedWall),
                .zMin: CFDBoxFaceBoundary(kind: .empty),
                .zMax: CFDBoxFaceBoundary(kind: .empty)
            ]
            endTime = 0.2
        case .lidDrivenCavity:
            sizeMillimetres = CFDVector3(x: 100, y: 100, z: 10)
            (cellsX, cellsY, cellsZ) = (40, 40, 1)
            boundaries = [
                .xMin: CFDBoxFaceBoundary(kind: .fixedWall),
                .xMax: CFDBoxFaceBoundary(kind: .fixedWall),
                .yMin: CFDBoxFaceBoundary(kind: .fixedWall),
                .yMax: .movingWall(CFDVector3(x: 0.01)),
                .zMin: CFDBoxFaceBoundary(kind: .empty),
                .zMax: CFDBoxFaceBoundary(kind: .empty)
            ]
            endTime = 20
        case .couettePoiseuille:
            sizeMillimetres = CFDVector3(x: 20, y: 1, z: 10)
            (cellsX, cellsY, cellsZ) = (200, 20, 1)
            boundaries = [
                .xMin: .pressureOpening(.inlet, pascal: 80),
                .xMax: .pressureOpening(.outlet, pascal: 0),
                .yMin: CFDBoxFaceBoundary(kind: .fixedWall),
                .yMax: .movingWall(CFDVector3(x: 30)),
                .zMin: CFDBoxFaceBoundary(kind: .empty),
                .zMax: CFDBoxFaceBoundary(kind: .empty)
            ]
            density = 100_080 / (287.058 * (20 + 273.15))
            dynamicViscosity = 18.27e-6
            solver = .simpleFoam
            iterations = 2000
        }
    }

    func boundary(_ face: CFDBoxFace) -> CFDBoxFaceBoundary {
        boundaries[face] ?? CFDBoxFaceBoundary(kind: .fixedWall)
    }

    /// Applies one edited boundary to several selected faces at once (the face
    /// editor opens for a multi-selection and writes back through this).
    mutating func setBoundary(_ boundary: CFDBoxFaceBoundary, for faces: some Sequence<CFDBoxFace>) {
        var normalized = boundary
        normalized.normalizeConditions()
        for face in faces { boundaries[face] = normalized }
    }

    /// The common boundary of a selection, or nil if the faces differ.
    func commonBoundary(for faces: Set<CFDBoxFace>) -> CFDBoxFaceBoundary? {
        let values = faces.sorted().map(boundary)
        guard let first = values.first, values.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    func cells(axis: Int) -> Int { axis == 0 ? cellsX : (axis == 1 ? cellsY : cellsZ) }
    var totalCells: Int { cellsX * cellsY * cellsZ }

    var kinematicViscosity: Double { dynamicViscosity / density }

    /// Axes whose two faces are `empty` (the 2D/1D directions).
    var emptyAxes: [Int] {
        (0..<3).filter { boundary(CFDBoxFace.allCases[$0 * 2]).kind == .empty && boundary(CFDBoxFace.allCases[$0 * 2 + 1]).kind == .empty }
    }

    func faceArea(_ face: CFDBoxFace) -> Double {
        let others = (0..<3).filter { $0 != face.axis }
        return others.reduce(1.0) { $0 * sizeMillimetres[$1] * 0.001 }
    }

    func cellSize(axis: Int) -> Double { sizeMillimetres[axis] * 0.001 / Double(max(cells(axis: axis), 1)) }

    /// Speed scale for Δt and Re: prescribed velocities, or an estimate of the
    /// pressure-driven speed (Bernoulli, capped by the laminar duct limit).
    var characteristicSpeed: Double {
        var speed = 0.0
        for face in CFDBoxFace.allCases {
            let b = boundary(face)
            if b.hasFixedVelocity || b.kind == .movingWall { speed = max(speed, b.velocity.length) }
        }
        let pressures = CFDBoxFace.allCases.map(boundary).filter(\.hasFixedPressure).map(\.pressurePascal)
        if let high = pressures.max(), let low = pressures.min(), high > low {
            let dp = high - low
            let flowAxes = (0..<3).filter { !emptyAxes.contains($0) }
            let span = flowAxes.map { sizeMillimetres[$0] * 0.001 }
            let length = span.max() ?? 0.001
            let gap = span.min() ?? 0.001
            let bernoulli = (2 * dp / density).squareRoot()
            let laminar = dp * gap * gap / (8 * dynamicViscosity * length)
            speed = max(speed, min(bernoulli, laminar))
        }
        return max(speed, 0.01)
    }

    var timeStep: Double {
        let flowAxes = (0..<3).filter { !emptyAxes.contains($0) }
        let smallest = flowAxes.map(cellSize).min() ?? cellSize(axis: 0)
        return min(maximumCourant * smallest / characteristicSpeed, endTime / 10)
    }

    /// Re based on the smallest non-empty box dimension.
    var reynoldsNumber: Double {
        let flowAxes = (0..<3).filter { !emptyAxes.contains($0) }
        let gap = (flowAxes.map { sizeMillimetres[$0] }.min() ?? sizeMillimetres.x) * 0.001
        return characteristicSpeed * gap / max(kinematicViscosity, 1e-12)
    }

    /// No face prescribes pressure: OpenFOAM needs a reference cell.
    var needsPressureReference: Bool { !CFDBoxFace.allCases.contains { boundary($0).hasFixedPressure } }

    var supportsAnalyticalCouetteProfile: Bool {
        solver == .simpleFoam && emptyAxes == [2]
            && boundary(.xMin).kind == .inlet && boundary(.xMin).hasFixedPressure
            && boundary(.xMax).kind == .outlet && boundary(.xMax).hasFixedPressure
            && boundary(.yMin).kind == .fixedWall && boundary(.yMax).kind == .movingWall
    }

    // MARK: Validation

    /// All blocking problems; empty means the case can be exported.
    var validationErrors: [String] {
        var errors: [String] = []
        let size = [sizeMillimetres.x, sizeMillimetres.y, sizeMillimetres.z]
        if !size.allSatisfy({ $0.isFinite && $0 > 0 && $0 <= Self.maximumDimensionMillimetres }) {
            errors.append(L("Box dimensions must be finite, positive and at most 100 m."))
        }
        let cellCounts = [cellsX, cellsY, cellsZ]
        if !cellCounts.allSatisfy({ (1...Self.maximumCellsPerAxis).contains($0) }) {
            errors.append(L("Each axis needs 1 to 2000 cells."))
        } else if totalCells > Self.maximumTotalCells {
            errors.append(L("At most 2 000 000 cells in total."))
        }
        if !(density.isFinite && density > 0 && dynamicViscosity.isNormal && dynamicViscosity > 0
             && kinematicViscosity.isNormal) {
            errors.append(L("Density and viscosity must be finite positive numbers."))
        }
        if solver == .icoFoam {
            if !(endTime.isFinite && endTime > 0) { errors.append(L("End time must be greater than zero.")) }
            if !(maximumCourant.isFinite && maximumCourant > 0 && maximumCourant <= 5) {
                errors.append(L("Courant number must be between 0 and 5."))
            }
        }
        if !(1...1000).contains(writeCount) { errors.append(L("Write between 1 and 1000 time directories.")) }
        if solver == .pimpleFoam { errors.append(L("The box channel supports icoFoam and simpleFoam.")) }
        if solver == .simpleFoam {
            if !(1...1_000_000).contains(iterations) { errors.append(L("Iterations must be between 1 and 1 000 000.")) }
            if ![pressureResidual, velocityResidual].allSatisfy({ $0.isFinite && $0 > 0 && $0 < 1 }) {
                errors.append(L("Residual targets must be between 0 and 1."))
            }
            if ![pressureRelaxation, velocityRelaxation].allSatisfy({ $0.isFinite && $0 > 0 && $0 <= 1 }) {
                errors.append(L("Relaxation factors must be between 0 and 1."))
            }
        }

        for face in CFDBoxFace.allCases {
            errors.append(contentsOf: faceErrors(face))
        }

        // Empty faces: in pairs, with exactly one cell across, and at least one 3D-capable direction pair left.
        for axis in 0..<3 {
            let pair = (boundary(CFDBoxFace.allCases[axis * 2]).kind, boundary(CFDBoxFace.allCases[axis * 2 + 1]).kind)
            let name = ["X", "Y", "Z"][axis]
            if (pair.0 == .empty) != (pair.1 == .empty) {
                errors.append(String(format: L("Empty (2D) must be set on both %@ faces."), name))
            } else if pair.0 == .empty, cells(axis: axis) != 1 {
                errors.append(String(format: L("The empty %@ direction needs exactly one cell."), name))
            }
        }
        if emptyAxes.count > 2 { errors.append(L("At most two directions can be empty.")) }

        let openings = CFDBoxFace.allCases.filter { boundary($0).kind.isOpening }
        let inlets = openings.filter { boundary($0).kind == .inlet }
        let outlets = openings.filter { boundary($0).kind == .outlet }
        if !inlets.isEmpty, outlets.isEmpty {
            errors.append(L("An inlet needs at least one outlet."))
        }
        if needsPressureReference {
            // All openings prescribe velocity: incompressible continuity requires zero net flux.
            let fluxes = openings.map { face -> Double in
                boundary(face).velocity.dot(face.outwardNormal) * faceArea(face)
            }
            let net = fluxes.reduce(0, +)
            let scale = fluxes.map(abs).reduce(0, +)
            if scale > 0, abs(net) > 1e-6 * scale {
                errors.append(L("Prescribed velocities do not conserve mass: set a fixed pressure on an outlet."))
            }
        }
        if errors.isEmpty, solver == .icoFoam, !(timeStep.isFinite && timeStep > 0) {
            errors.append(L("The derived time step is not a finite positive number."))
        }
        return errors
    }

    /// Blocking problems of one face (shown next to that wall in the editor).
    func validationErrors(for face: CFDBoxFace) -> [String] { faceErrors(face) }

    /// Dimension problems for one axis (mm).
    func sizeValidationError(axis: Int) -> String? {
        let value = sizeMillimetres[axis]
        guard value.isFinite, value > 0, value <= Self.maximumDimensionMillimetres else {
            return L("Box dimensions must be finite, positive and at most 100 m.")
        }
        return nil
    }

    /// Cell-count problems for one axis.
    func cellsValidationError(axis: Int) -> String? {
        let count = cells(axis: axis)
        guard (1...Self.maximumCellsPerAxis).contains(count) else {
            return L("Each axis needs 1 to 2000 cells.")
        }
        if totalCells > Self.maximumTotalCells {
            return L("At most 2 000 000 cells in total.")
        }
        if emptyAxes.contains(axis), count != 1 {
            let name = ["X", "Y", "Z"][axis]
            return String(format: L("The empty %@ direction needs exactly one cell."), name)
        }
        return nil
    }

    private func faceErrors(_ face: CFDBoxFace) -> [String] {
        let b = boundary(face)
        let name = face.title
        var errors: [String] = []
        let values = [b.pressurePascal, b.pressureGradientPascalPerMetre]
        guard b.velocity.isFinite, b.velocityGradient.isFinite, values.allSatisfy(\.isFinite) else {
            return [String(format: L("%@: all values must be finite numbers."), name)]
        }
        let normalSpeed = b.velocity.dot(face.outwardNormal)
        switch b.kind {
        case .inlet, .outlet:
            let fixedU = b.velocityCondition == .fixedValue
            let fixedP = b.pressureCondition == .fixedValue
            if fixedU && fixedP {
                errors.append(String(format: L("%@: velocity and pressure cannot both be fixed (over-constrained)."), name))
            } else if !fixedU && !fixedP {
                errors.append(String(format: L("%@: fix either the velocity or the pressure."), name))
            }
            if b.velocityCondition == .pressureInletOutlet, !fixedP {
                errors.append(String(format: L("%@: velocity from pressure needs a fixed pressure."), name))
            }
            if fixedU {
                if b.kind == .inlet, !(normalSpeed < 0) {
                    errors.append(String(format: L("%@: inlet velocity must point into the box."), name))
                }
                if b.kind == .outlet, !(normalSpeed > 0) {
                    errors.append(String(format: L("%@: outlet velocity must point out of the box."), name))
                }
            }
        case .movingWall:
            let speed = b.velocity.length
            if abs(normalSpeed) > 1e-9 * max(speed, 1) {
                errors.append(String(format: L("%@: wall velocity must be tangential to the wall."), name))
            }
        case .fixedWall, .slip, .symmetry, .empty:
            break
        }
        return errors
    }

    var validationMessage: String? { validationErrors.first }

    /// Non-blocking hints.
    var warnings: [String] {
        var result: [String] = []
        let all = CFDBoxFace.allCases.map(boundary)
        let drivesFlow = all.contains { b in
            (b.hasFixedVelocity && b.velocity.length > 0) || (b.kind == .movingWall && b.velocity.length > 0)
        }
        let pressures = all.filter(\.hasFixedPressure).map(\.pressurePascal)
        let pressureDriven = (pressures.max() ?? 0) > (pressures.min() ?? 0)
        let gradientDriven = all.contains { $0.effectivePressureCondition == .fixedGradient && $0.pressureGradientPascalPerMetre != 0 }
            || all.contains { $0.effectiveVelocityCondition == .fixedGradient && $0.velocityGradient.length > 0 }
        if !drivesFlow, !pressureDriven, !gradientDriven {
            result.append(L("No inlet velocity, pressure difference or moving wall: the fluid stays at rest."))
        }
        for face in CFDBoxFace.allCases where boundary(face).kind == .movingWall && boundary(face).velocity.length == 0 {
            result.append(String(format: L("%@: moving wall with zero speed acts like a fixed wall."), face.title))
        }
        let inletPressures = CFDBoxFace.allCases.filter { boundary($0).kind == .inlet && boundary($0).hasFixedPressure }.map { boundary($0).pressurePascal }
        let outletPressures = CFDBoxFace.allCases.filter { boundary($0).kind == .outlet && boundary($0).hasFixedPressure }.map { boundary($0).pressurePascal }
        if let inlet = inletPressures.min(), let outlet = outletPressures.max(), inlet <= outlet {
            result.append(L("Inlet pressure is not above outlet pressure: flow may run backwards."))
        }
        for axis in 0..<3 where !emptyAxes.contains(axis) && cells(axis: axis) < 4 {
            result.append(String(format: L("Fewer than 4 cells along %@ resolve the flow only coarsely."), ["X", "Y", "Z"][axis]))
        }
        if reynoldsNumber > 2000 {
            result.append(String(format: L("Re ≈ %.0f: the selected laminar model may not describe the real flow."), reynoldsNumber))
        }
        if needsPressureReference {
            result.append(L("No face fixes the pressure; a reference cell sets p = 0."))
        }
        return result
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey {
        case sizeMillimetres, cellsX, cellsY, cellsZ, boundaries, density, dynamicViscosity
        case endTime, maximumCourant, writeCount, solver, convectionScheme, simpleConsistent
        case pressureResidual, velocityResidual, pressureRelaxation, velocityRelaxation, iterations
    }

    init(from decoder: Decoder) throws {
        let d = CFDBoxChannelSettings()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sizeMillimetres = (try? c.decodeIfPresent(CFDVector3.self, forKey: .sizeMillimetres)) ?? d.sizeMillimetres
        cellsX = (try? c.decodeIfPresent(Int.self, forKey: .cellsX)) ?? d.cellsX
        cellsY = (try? c.decodeIfPresent(Int.self, forKey: .cellsY)) ?? d.cellsY
        cellsZ = (try? c.decodeIfPresent(Int.self, forKey: .cellsZ)) ?? d.cellsZ
        // Keyed by face name so unknown or missing faces fall back to a fixed wall.
        let raw = (try? c.decodeIfPresent([String: CFDBoxFaceBoundary].self, forKey: .boundaries)) ?? [:]
        var decoded: [CFDBoxFace: CFDBoxFaceBoundary] = [:]
        for face in CFDBoxFace.allCases { decoded[face] = raw[face.rawValue] ?? (raw.isEmpty ? d.boundary(face) : CFDBoxFaceBoundary()) }
        boundaries = decoded
        density = (try? c.decodeIfPresent(Double.self, forKey: .density)) ?? d.density
        dynamicViscosity = (try? c.decodeIfPresent(Double.self, forKey: .dynamicViscosity)) ?? d.dynamicViscosity
        endTime = (try? c.decodeIfPresent(Double.self, forKey: .endTime)) ?? d.endTime
        maximumCourant = (try? c.decodeIfPresent(Double.self, forKey: .maximumCourant)) ?? d.maximumCourant
        writeCount = (try? c.decodeIfPresent(Int.self, forKey: .writeCount)) ?? d.writeCount
        solver = (try? c.decodeIfPresent(CFDSolverType.self, forKey: .solver)) ?? d.solver
        convectionScheme = (try? c.decodeIfPresent(CFDBoxConvectionScheme.self, forKey: .convectionScheme)) ?? d.convectionScheme
        simpleConsistent = (try? c.decodeIfPresent(Bool.self, forKey: .simpleConsistent)) ?? d.simpleConsistent
        pressureResidual = (try? c.decodeIfPresent(Double.self, forKey: .pressureResidual)) ?? d.pressureResidual
        velocityResidual = (try? c.decodeIfPresent(Double.self, forKey: .velocityResidual)) ?? d.velocityResidual
        pressureRelaxation = (try? c.decodeIfPresent(Double.self, forKey: .pressureRelaxation)) ?? d.pressureRelaxation
        velocityRelaxation = (try? c.decodeIfPresent(Double.self, forKey: .velocityRelaxation)) ?? d.velocityRelaxation
        iterations = (try? c.decodeIfPresent(Int.self, forKey: .iterations)) ?? d.iterations
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sizeMillimetres, forKey: .sizeMillimetres)
        try c.encode(cellsX, forKey: .cellsX)
        try c.encode(cellsY, forKey: .cellsY)
        try c.encode(cellsZ, forKey: .cellsZ)
        try c.encode(Dictionary(uniqueKeysWithValues: boundaries.map { ($0.key.rawValue, $0.value) }), forKey: .boundaries)
        try c.encode(density, forKey: .density)
        try c.encode(dynamicViscosity, forKey: .dynamicViscosity)
        try c.encode(endTime, forKey: .endTime)
        try c.encode(maximumCourant, forKey: .maximumCourant)
        try c.encode(writeCount, forKey: .writeCount)
        try c.encode(solver, forKey: .solver)
        try c.encode(convectionScheme, forKey: .convectionScheme)
        try c.encode(simpleConsistent, forKey: .simpleConsistent)
        try c.encode(pressureResidual, forKey: .pressureResidual)
        try c.encode(velocityResidual, forKey: .velocityResidual)
        try c.encode(pressureRelaxation, forKey: .pressureRelaxation)
        try c.encode(velocityRelaxation, forKey: .velocityRelaxation)
        try c.encode(iterations, forKey: .iterations)
    }
}

// MARK: - OpenFOAM export

enum CFDBoxChannelCase {
    static let settingsFileName = "kernfield-box-channel.json"

    /// Apply only numerical solver controls to an existing meshed case.
    /// Geometry, fields and time directories are left intact for continuation.
    static func updateSolverSettings(at caseURL: URL, settings: CFDBoxChannelSettings) throws {
        guard let old = storedSettings(at: caseURL),
              old.sizeMillimetres == settings.sizeMillimetres,
              old.cellsX == settings.cellsX, old.cellsY == settings.cellsY, old.cellsZ == settings.cellsZ,
              old.boundaries == settings.boundaries,
              old.density == settings.density, old.dynamicViscosity == settings.dynamicViscosity,
              old.solver == settings.solver, settings.validationMessage == nil else {
            throw ComputeBackendError.notReady(L("Only solver controls can be updated on an existing mesh. Create a new case after geometry, fluid or boundary changes."))
        }
        let temporaryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-box-solver-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryRoot) }
        let generated = try create(in: temporaryRoot, name: "updated", settings: settings)
        for path in ["system/fvSchemes", "system/fvSolution"] {
            let contents = try Data(contentsOf: generated.appendingPathComponent(path))
            try contents.write(to: caseURL.appendingPathComponent(path), options: .atomic)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(settings).write(to: caseURL.appendingPathComponent(settingsFileName), options: .atomic)
    }

    static func storedSettings(at caseURL: URL) -> CFDBoxChannelSettings? {
        guard let data = try? Data(contentsOf: caseURL.appendingPathComponent(settingsFileName)) else { return nil }
        return try? JSONDecoder().decode(CFDBoxChannelSettings.self, from: data)
    }

    private static func number(_ value: Double) -> String {
        String(format: "%.12g", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    private static func vector(_ v: CFDVector3) -> String {
        "(\(number(v.x)) \(number(v.y)) \(number(v.z)))"
    }

    private static func header(_ object: String, _ fileClass: String = "dictionary") -> String {
        "FoamFile { version 2.0; format ascii; class \(fileClass); object \(object); }\n"
    }

    static func blockMeshDict(_ s: CFDBoxChannelSettings) -> String {
        let x = number(s.sizeMillimetres.x), y = number(s.sizeMillimetres.y), z = number(s.sizeMillimetres.z)
        let patches = CFDBoxFace.allCases.map { face -> String in
            let type: String
            switch s.boundary(face).kind {
            case .fixedWall, .movingWall: type = "wall"
            case .empty: type = "empty"
            case .symmetry: type = "symmetryPlane"
            case .inlet, .outlet, .slip: type = "patch"
            }
            return "    \(face.patchName) { type \(type); faces (\(face.blockMeshFace)); }"
        }.joined(separator: "\n")
        return """
        \(header("blockMeshDict"))convertToMeters 0.001;
        vertices
        (
            (0 0 0) (\(x) 0 0) (\(x) \(y) 0) (0 \(y) 0)
            (0 0 \(z)) (\(x) 0 \(z)) (\(x) \(y) \(z)) (0 \(y) \(z))
        );
        blocks (hex (0 1 2 3 4 5 6 7) (\(s.cellsX) \(s.cellsY) \(s.cellsZ)) simpleGrading (1 1 1));
        edges ();
        boundary
        (
        \(patches)
        );
        mergePatchPairs ();

        """
    }

    static func velocityEntry(_ b: CFDBoxFaceBoundary) -> String {
        switch b.kind {
        case .fixedWall: return "type noSlip;"
        case .movingWall: return "type fixedValue; value uniform \(vector(b.velocity));"
        case .slip: return "type slip;"
        case .symmetry: return "type symmetryPlane;"
        case .empty: return "type empty;"
        case .inlet, .outlet:
            switch b.velocityCondition {
            case .fixedValue: return "type fixedValue; value uniform \(vector(b.velocity));"
            case .zeroGradient: return "type zeroGradient;"
            case .fixedGradient: return "type fixedGradient; gradient uniform \(vector(b.velocityGradient));"
            case .pressureInletOutlet: return "type pressureInletOutletVelocity; value uniform (0 0 0);"
            }
        }
    }

    /// icoFoam solves kinematic pressure p/ρ [m²/s²]; gauge Pa and Pa/m are divided by ρ.
    static func pressureEntry(_ b: CFDBoxFaceBoundary, density: Double) -> String {
        switch b.kind {
        case .empty: return "type empty;"
        case .symmetry: return "type symmetryPlane;"
        case .slip: return "type zeroGradient;"
        default:
            switch b.pressureCondition {
            case .fixedValue: return "type fixedValue; value uniform \(number(b.pressurePascal / density));"
            case .zeroGradient: return "type zeroGradient;"
            case .fixedGradient:
                return "type fixedGradient; gradient uniform \(number(b.pressureGradientPascalPerMetre / density));"
            }
        }
    }

    static func fieldFile(_ s: CFDBoxChannelSettings, velocity: Bool) -> String {
        let entries = CFDBoxFace.allCases.map { face -> String in
            let b = s.boundary(face)
            let entry = velocity ? velocityEntry(b) : pressureEntry(b, density: s.density)
            return "    \(face.patchName) { \(entry) }"
        }.joined(separator: "\n")
        let head = velocity
            ? "\(header("U", "volVectorField"))dimensions [0 1 -1 0 0 0 0];\ninternalField uniform (0 0 0);"
            : "\(header("p", "volScalarField"))dimensions [0 2 -2 0 0 0 0];\ninternalField uniform 0;"
        return "\(head)\nboundaryField\n{\n\(entries)\n}\n"
    }

    static func create(in parent: URL, name: String, settings s: CFDBoxChannelSettings) throws -> URL {
        if let message = s.validationMessage {
            throw NSError(domain: "CFDBoxChannelCase", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
        }
        let folder = try CaseDirectoryAllocator.create(in: parent, name: name)
        let fm = FileManager.default
        for subfolder in ["0", "constant", "system"] {
            try fm.createDirectory(at: folder.appendingPathComponent(subfolder), withIntermediateDirectories: true)
        }
        func write(_ path: String, _ contents: String) throws {
            try contents.write(to: folder.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        let n = number
        try write(".kernfield-blockmesh-only", "User-defined box channel\n")
        try write("system/blockMeshDict", blockMeshDict(s))
        try write("0/U", fieldFile(s, velocity: true))
        try write("0/p", fieldFile(s, velocity: false))
        try write("constant/physicalProperties", """
        \(header("physicalProperties"))viscosityModel constant;
        nu [0 2 -1 0 0 0 0] \(n(s.kinematicViscosity));

        """)
        try write("constant/transportProperties", """
        \(header("transportProperties"))transportModel Newtonian;
        nu [0 2 -1 0 0 0 0] \(n(s.kinematicViscosity));

        """)
        let steady = s.solver == .simpleFoam
        try write("constant/momentumTransport", "\(header("momentumTransport"))simulationType laminar;\n")
        try write("constant/turbulenceProperties", "\(header("turbulenceProperties"))simulationType laminar;\n")
        try write("system/controlDict", """
        \(header("controlDict"))application \(s.solver.rawValue);
        startFrom startTime;
        startTime 0;
        stopAt endTime;
        endTime \(steady ? String(s.iterations) : n(s.endTime));
        deltaT \(steady ? "1" : n(s.timeStep));
        writeControl \(steady ? "timeStep" : "runTime");
        writeInterval \(steady ? String(max(1, s.iterations / s.writeCount)) : n(s.endTime / Double(s.writeCount)));
        purgeWrite 0;
        writeFormat ascii;
        writePrecision 8;
        runTimeModifiable yes;

        """)
        try write("system/fvSchemes", """
        \(header("fvSchemes"))ddtSchemes { default \(steady ? "steadyState" : "Euler"); }
        gradSchemes { default Gauss linear; }
        divSchemes
        {
            default none;
            div(phi,U) \(steady ? s.convectionScheme.foamValue : "Gauss linear");
            \(steady ? "div((nuEff*dev2(T(grad(U))))) Gauss linear;" : "")
        }
        laplacianSchemes { default Gauss linear \(steady ? "orthogonal" : "corrected"); }
        interpolationSchemes { default linear; }
        snGradSchemes { default \(steady ? "orthogonal" : "corrected"); }

        """)
        let reference = s.needsPressureReference ? " pRefCell 0; pRefValue 0;" : ""
        try write("system/fvSolution", """
        \(header("fvSolution"))solvers
        {
            p { solver PCG; preconditioner DIC; tolerance 1e-7; relTol 0.01; }
            pFinal { $p; relTol 0; }
            U { solver smoothSolver; smoother symGaussSeidel; tolerance 1e-8; relTol 0.01; }
            UFinal { $U; relTol 0; }
        }
        \(steady ? "SIMPLE { nNonOrthogonalCorrectors 0; consistent \(s.simpleConsistent ? "yes" : "no"); residualControl { p \(n(s.pressureResidual)); U \(n(s.velocityResidual)); }\(reference) }" : "PISO { nCorrectors 2; nNonOrthogonalCorrectors 0;\(reference) }")
        \(steady ? "relaxationFactors { fields { p \(n(s.pressureRelaxation)); } equations { U \(n(s.velocityRelaxation)); } }" : "")

        """)
        try write("Allrun", "#!/bin/sh\nset -eu\ncd \"$(dirname \"$0\")\"\nblockMesh > log.blockMesh 2>&1\ncheckMesh > log.checkMesh 2>&1\n\(s.solver.rawValue) > log.\(s.solver.rawValue) 2>&1\n")
        let faceLines = CFDBoxFace.allCases.map { "  \($0.patchName): \(s.boundary($0).kind.rawValue)" }.joined(separator: "\n")
        try write("README.txt", """
        User-defined box channel (Kernfield). Size \(n(s.sizeMillimetres.x)) x \(n(s.sizeMillimetres.y)) x \(n(s.sizeMillimetres.z)) mm,
        cells \(s.cellsX) x \(s.cellsY) x \(s.cellsZ). Run in an OpenFOAM environment: sh Allrun
        Pressure is kinematic p/rho (rho = \(n(s.density)) kg/m3); gradients are along the outward face normal.
        nu = \(n(s.kinematicViscosity)) m2/s; solver = \(s.solver.rawValue).
        \(steady ? "Steady iterations = \(s.iterations); div(phi,U) = \(s.convectionScheme.foamValue)." : "deltaT = \(n(s.timeStep)) s (Courant \(n(s.maximumCourant))).")
        Faces:
        \(faceLines)

        """)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(s).write(to: folder.appendingPathComponent(settingsFileName), options: .atomic)
        try write("\(folder.lastPathComponent).foam", "")
        return folder
    }
}
