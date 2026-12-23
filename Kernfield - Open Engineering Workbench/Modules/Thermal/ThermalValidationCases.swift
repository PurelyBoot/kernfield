//
//  ThermalValidationCases.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// End-to-end reference cases of the 3D thermal field (voxel mesh → CalculiX
/// *HEAT TRANSFER → NDTEMP). The same problems run as unit tests with an
/// independent conduction solver instead of CalculiX.
enum ThermalValidationCases {
    @MainActor static var all: [ValidationCase] {
        ThermalReferenceProblem.all.map { problem in
            ValidationCase(
                id: problem.id, moduleID: "thermal.lumped",
                title: problem.title, reference: problem.reference,
                expected: problem.expected, tolerance: problem.tolerance, unit: problem.unit,
                needsCompute: true
            ) { model in
                try await problem.run(model: model)
            }
        }
    }
}

/// Box x ∈ [0, L], centred in y and z (millimetres) with conditions on its faces.
struct ThermalReferenceProblem: Sendable {
    struct FaceCondition: Sendable {
        /// Face where coordinate `axis` (0 = x) equals `value` [mm].
        var axis: Int
        var value: Double
        var kind: ThermalSurfaceConditionKind
        var heatFlux = 0.0
        var film = 0.0
        var ambient = 20.0
        var temperature = 20.0
    }

    enum Measure: Sendable, Equatable {
        /// Mean temperature of the nodes in the cross-section at x [mm].
        case temperatureAt(x: Double)
        /// Mean temperature of all nodes (lumped body).
        case meanTemperature
        /// Mean von Mises stress over the cross-section at x [mm], in MPa.
        case stressAt(x: Double)
    }

    let id: String
    let title: String
    let reference: String
    var length = 100.0, width = 20.0, height = 20.0
    var elementSize = 2.0
    var mode: ThermalAnalysisMode = .steadyField
    var material: EngineeringMaterial = Self.aluminium
    var conditions: [FaceCondition]
    var volumetricHeat = 0.0
    var initialTemperature = 20.0
    var duration = 0.0, timeStep = 0.0
    var thermalStress = false
    let measure: Measure
    let expected: Double
    let tolerance: Double
    var unit = "°C"

    static let aluminium = EngineeringMaterial(
        name: "Validation aluminium (k = 167 W/(m·K))", category: .metals, family: "Aluminium",
        densityKgM3: 2700, youngsModulusPa: 69e9, poissonsRatio: 0.33,
        thermalConductivityWPerMK: 167, specificHeatJPerKgK: 896, thermalExpansionPerK: 23.6e-6
    )
    static let steel = EngineeringMaterial(
        name: "Validation steel (k = 50 W/(m·K))", category: .metals, family: "Steel",
        densityKgM3: 7850, youngsModulusPa: 210e9, poissonsRatio: 0.3,
        thermalConductivityWPerMK: 50, specificHeatJPerKgK: 470, thermalExpansionPerK: 12e-6
    )

    static var all: [ThermalReferenceProblem] {
        let k = aluminium.thermalConductivityWPerMK!
        // Wall: flux q in at x = 0, convection at x = L, adiabatic sides.
        let q = 1e4, hWall = 50.0
        let wall = 20 + q * (1 / hWall + 0.1 / k)
        // Fin with convective tip (Incropera eq. 3.75).
        let hFin = 25.0, side = 0.01, finLength = 0.1
        let m = (hFin * 4 * side / (k * side * side)).squareRoot()
        let ratio = 1 / (cosh(m * finLength) + hFin / (m * k) * sinh(m * finLength))
        let fin = 20 + 80 * ratio
        // Volumetric source between two fixed ends: T_max = T₀ + q̇L²/8k.
        let source = 1e6, kSteel = steel.thermalConductivityWPerMK!
        let peak = 20 + source * 0.1 * 0.1 / (8 * kSteel)
        // Lumped cooling of a 20 mm cube, Bi ≈ 0.001: T(τ) = T∞ + (T₀ − T∞)/e.
        let cube = 0.02
        let tau = aluminium.densityKgM3 * aluminium.specificHeatJPerKgK! * cube / (6 * 50)
        let fins: [FaceCondition] = [
            FaceCondition(axis: 0, value: 100, kind: .convection, film: hFin),
            FaceCondition(axis: 1, value: 5, kind: .convection, film: hFin),
            FaceCondition(axis: 1, value: -5, kind: .convection, film: hFin),
            FaceCondition(axis: 2, value: 5, kind: .convection, film: hFin),
            FaceCondition(axis: 2, value: -5, kind: .convection, film: hFin),
        ]
        let cubeFaces = (0..<3).flatMap { axis in
            (axis == 0 ? [0.0, 20] : [-10.0, 10]).map { FaceCondition(axis: axis, value: $0, kind: .convection, film: 50) }
        }
        let e = steel.youngsModulusPa, alpha = steel.thermalExpansionPerK!
        return [
            ThermalReferenceProblem(
                id: "thermal.wall", title: L("Wall 100 mm, 10 kW/m² in, h = 50 W/(m²·K) out: hot-side temperature"),
                reference: L("1D conduction: T = T∞ + q·(1/h + L/k)"),
                conditions: [FaceCondition(axis: 0, value: 0, kind: .heatFlux, heatFlux: q),
                             FaceCondition(axis: 0, value: 100, kind: .convection, film: hWall)],
                measure: .temperatureAt(x: 0), expected: wall, tolerance: 0.005
            ),
            ThermalReferenceProblem(
                id: "thermal.fin", title: L("Pin fin 100 × 10 × 10 mm, base 100 °C, h = 25 W/(m²·K): tip temperature"),
                reference: L("Fin with convective tip: θ_L/θ_b = 1/(cosh mL + (h/mk)·sinh mL)"),
                width: 10, height: 10, elementSize: 1,
                conditions: [FaceCondition(axis: 0, value: 0, kind: .fixedTemperature, temperature: 100)] + fins,
                measure: .temperatureAt(x: 100), expected: fin, tolerance: 0.02
            ),
            ThermalReferenceProblem(
                id: "thermal.source", title: L("Bar 100 mm with 1 MW/m³ heat source, both ends 20 °C: peak temperature"),
                reference: L("T_max = T₀ + q̇L²/(8k)"), material: steel,
                conditions: [FaceCondition(axis: 0, value: 0, kind: .fixedTemperature, temperature: 20),
                             FaceCondition(axis: 0, value: 100, kind: .fixedTemperature, temperature: 20)],
                volumetricHeat: source, measure: .temperatureAt(x: 50), expected: peak, tolerance: 0.01
            ),
            ThermalReferenceProblem(
                id: "thermal.lumped", title: L("Aluminium cube 20 mm cooling from 100 °C, h = 50 W/(m²·K): temperature after τ"),
                reference: L("Lumped capacitance (Bi ≈ 0.001): T = T∞ + (T₀ − T∞)·e^(−t/τ), τ = ρcV/(hA)"),
                length: 20, mode: .transientField, conditions: cubeFaces, initialTemperature: 100,
                duration: tau, timeStep: tau / 100, measure: .meanTemperature,
                expected: 20 + 80 / M_E, tolerance: 0.02
            ),
            ThermalReferenceProblem(
                id: "thermal.stress", title: L("Steel bar 400 × 20 × 20 mm clamped at both ends, heated by 50 K: axial stress"),
                reference: L("Restrained expansion: σ = E·α·ΔT"), length: 400, material: steel,
                conditions: [FaceCondition(axis: 0, value: 0, kind: .fixedTemperature, temperature: 70),
                             FaceCondition(axis: 0, value: 400, kind: .fixedTemperature, temperature: 70),
                             FaceCondition(axis: 0, value: 0, kind: .clamped),
                             FaceCondition(axis: 0, value: 400, kind: .clamped)],
                thermalStress: true, measure: .stressAt(x: 200), expected: e * alpha * 50 / 1e6, tolerance: 0.03, unit: "MPa"
            ),
        ]
    }

    enum SetupError: LocalizedError {
        case facePick
        var errorDescription: String? { L("The reference body has no face at the requested position.") }
    }

    func prepare(in folder: URL) throws -> (stl: URL, settings: ThermalAnalysisSettings) {
        let stl = folder.appendingPathComponent("\(id).stl")
        try STLIntegrity.writeASCII(FEMReferenceProblem.box(length: length, width: width, height: height), name: id, to: stl)
        let mesh = try STLAnalyzer().parseSTL(at: stl.path)
        var settings = ThermalAnalysisSettings.standard
        settings.mode = mode
        settings.durationSeconds = duration
        settings.timeStepSeconds = timeStep
        settings.field.elementSizeMillimetres = elementSize
        settings.field.initialTemperatureCelsius = initialTemperature
        settings.field.volumetricHeatWattsPerCubicMetre = volumetricHeat
        settings.field.computeThermalStress = thermalStress
        settings.field.outputFrames = 10
        let body = settings.bodies[0].id
        settings.surfaceConditions = try conditions.map { condition in
            guard let region = FEMReferenceProblem.face(in: mesh, axis: condition.axis, value: condition.value) else { throw SetupError.facePick }
            return ThermalSurfaceCondition(
                name: condition.kind.title, bodyID: body, region: region, kind: condition.kind,
                heatFluxWattsPerSquareMetre: condition.heatFlux, filmCoefficientWattsPerSquareMetreKelvin: condition.film,
                ambientTemperatureCelsius: condition.ambient, fixedTemperatureCelsius: condition.temperature
            )
        }
        return (stl, settings)
    }

    enum EvaluationError: LocalizedError {
        case noNodes
        var errorDescription: String? { L("The result has no nodes at the measuring position.") }
    }

    func evaluate(_ result: ThermalFieldResult) throws -> Double {
        let band = elementSize / 4000
        switch measure {
        case .temperatureAt(let x):
            guard let value = result.meanTemperature(where: { abs($0.x - x / 1000) < band }) else { throw EvaluationError.noNodes }
            return value
        case .meanTemperature:
            guard let value = result.meanTemperature(where: { _ in true }) else { throw EvaluationError.noNodes }
            return value
        case .stressAt(let x):
            let stresses = result.stress?.nodes.filter { abs($0.position.x - x / 1000) < band }.compactMap(\.vonMises) ?? []
            guard !stresses.isEmpty else { throw EvaluationError.noNodes }
            return stresses.reduce(0, +) / Double(stresses.count) / 1e6
        }
    }

    @MainActor
    func run(model: WorkbenchModel) async throws -> Double {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldValidation-\(id)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (stl, settings) = try prepare(in: folder)
        let run = model.validationRun
        try run?.begin(.environment, newCalculation: true)
        if !model.computeBackend.status.isReady { try await model.computeBackend.start() }
        try run?.begin(.setup)
        let (result, _) = try await ThermalFieldRunner.run(
            model: model, caseName: "Validation_\(id.replacingOccurrences(of: ".", with: "_"))", stlPath: stl.path,
            settings: settings, material: material, keepCase: ValidationCatalog.keepsCaseFolders,
            onCase: { run?.opened(casePath: $0, solver: CalculiXSolverPipeline.solverBinary); try run?.begin(.solve) }
        ) { message, fraction in run?.report(message, fraction: fraction, stage: .solve) }
        try run?.begin(.evaluate)
        run?.note(L("Element size"), String(format: "%.3g mm", elementSize))
        return try evaluate(result)
    }
}
