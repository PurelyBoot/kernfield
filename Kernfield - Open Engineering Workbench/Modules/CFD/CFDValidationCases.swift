//
//  CFDValidationCases.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// End-to-end CFD reference cases: generated bodies run through the normal
/// pipeline (case → snappyHexMesh → simpleFoam → forceCoeffs) in their own
/// case folders; the open project is not touched.
enum CFDValidationCases {
    @MainActor static var all: [ValidationCase] {
        [
            ValidationCase(
                id: "cfd.cube", moduleID: "cfd.openfoam",
                title: L("Cube face-on, 100 mm, 20 m/s"),
                reference: L("Hoerner, Fluid-Dynamic Drag: Cd ≈ 1.05 for a cube face-on (sharp edges, Re ≈ 1.4·10⁵)"),
                expected: 1.05, tolerance: 0.15, unit: "Cd", needsCompute: true
            ) { model in
                try await runDragCase(model: model, name: "cube", triangles: cube(edge: 100), referenceArea: 0.01)
            },
            // Laminar on purpose: at Re = 1.4·10⁵ k-ω SST has a turbulent boundary
            // layer from the nose on and misses the laminar separation (Cd 0.24
            // instead of 0.47), see docs/VALIDATION.md.
            ValidationCase(
                id: "cfd.sphere.laminar", moduleID: "cfd.openfoam",
                title: L("Sphere, laminar flow at Re = 100: drag"),
                reference: L("Schiller–Naumann: Cd = 24/Re·(1 + 0.15·Re^0.687)"),
                expected: 24.0 / 100 * (1 + 0.15 * pow(100, 0.687)), tolerance: 0.10, unit: "Cd", needsCompute: true
            ) { model in
                var settings = settings(referenceArea: .pi / 4 * 0.01)
                settings.turbulenceModel = CFDTurbulenceModel.laminar.rawValue
                settings.dynamicViscosity = settings.fluidDensity * settings.inletVelocity * 0.1 / 100
                return try await runCase(model: model, name: "sphere", triangles: sphere(diameter: 100), settings: settings) { adapter, casePath, box in
                    try adapter.loadForceCoefficients(casePath: casePath, settings: settings, boundingBox: box).cd
                }
            },
            ValidationCase(
                id: "cfd.heat.sphere", moduleID: "cfd.openfoam",
                title: L("Heated sphere in laminar flow at Re = 100: heat transfer"),
                reference: L("Whitaker: Nu = 2 + (0.4·Re^½ + 0.06·Re^⅔)·Pr^0.4 with Pr = 0.71"),
                expected: 2 + (0.4 * 10 + 0.06 * pow(100, 2.0 / 3)) * pow(0.71, 0.4), tolerance: 0.10, unit: "Nu", needsCompute: true
            ) { model in try await sphereNusselt(model: model) },
            ValidationCase(
                id: "cfd.pipe.laminar", moduleID: "cfd.openfoam",
                title: L("Laminar pipe Ø 20 × 400 mm, Re = 100: pressure loss"),
                reference: L("Hagen–Poiseuille 64/Re·L/D plus inlet loss 1.20 + 38/Re (Chen 1973)"),
                expected: 0.5 * 1.2 * 0.2 * 0.2 * (0.64 * 20 + 1.58), tolerance: 0.05, unit: "Pa", needsCompute: true
            ) { model in
                var settings = ductSettings(cell: 8)
                settings.turbulenceModel = CFDTurbulenceModel.laminar.rawValue
                settings.fluidDensity = 1.2
                settings.dynamicViscosity = 1.2 * 0.2 * 0.02 / 100
                return try await runDuct(model: model, name: "pipe_laminar", triangles: FEMReferenceProblem.roundBar(length: 400, diameter: 20, segments: 64),
                                         length: 400, velocity: 0.2, settings: settings).staticPressureLoss
            },
            ValidationCase(
                id: "cfd.pipe.turbulent", moduleID: "cfd.openfoam",
                title: L("Turbulent pipe Ø 50 × 2000 mm, Re = 10⁵: pressure loss"),
                reference: L("Smooth pipe, Prandtl–Kármán λ = 0.0180, plus 0.07 for the developing profile"),
                expected: 0.5 * 1.2 * 30 * 30 * (0.0180 * 40 + 0.07), tolerance: 0.15, unit: "Pa", needsCompute: true
            ) { model in
                var settings = ductSettings(cell: 20)
                settings.fluidDensity = 1.2
                settings.dynamicViscosity = 1.2 * 30 * 0.05 / 1e5
                return try await runDuct(model: model, name: "pipe_turbulent", triangles: FEMReferenceProblem.roundBar(length: 2000, diameter: 50, segments: 64),
                                         length: 2000, velocity: 30, settings: settings).staticPressureLoss
            },
            ValidationCase(
                id: "cfd.radiator", moduleID: "cfd.openfoam",
                title: L("Radiator core 200 × 200 mm in free flow, 10 m/s: velocity through the core"),
                reference: L("Actuator disc with loss coefficient K = 1: v = U/(1 + K/4)"),
                expected: 8, tolerance: 0.05, unit: "m/s", needsCompute: true
            ) { model in try await coreVelocity(model: model) },
            ValidationCase(
                id: "cfd.mrf", moduleID: "cfd.openfoam",
                title: L("Smooth disc Ø 100 mm at 6000 rpm: torque with rotating air zone against moving wall"),
                reference: L("Both descriptions are exact for a body of revolution, so the ratio is 1"),
                expected: 1, tolerance: 0.05, unit: "—", needsCompute: true,
                runLabels: [L("Moving wall"), L("Rotating air zone")]
            ) { model in
                let moving = try await discTorque(model: model, rotatingZone: false)
                return try await discTorque(model: model, rotatingZone: true) / moving
            },
            ValidationCase(
                id: "cfd.wing.liftslope", moduleID: "cfd.openfoam",
                title: L("Wing NACA 2412, aspect ratio 3, 0° to 4°: lift slope"),
                reference: L("Helmbold: dCl/dα = 2πΛ/(2 + √(Λ² + 4))"),
                expected: 2 * .pi * 3 / (2 + 13.0.squareRoot()), tolerance: 0.15, unit: "1/rad", needsCompute: true,
                runLabels: [L("Angle of attack \("0°")"), L("Angle of attack \("4°")")]
            ) { model in
                let level = try await wingLift(model: model, pitch: 0)
                return try await (wingLift(model: model, pitch: 4) - level) / (4 * .pi / 180)
            },
        ]
    }

    /// Settings shared by the cases; bodies in free flow.
    static func settings(referenceArea: Double) -> CFDAnalysisSettings {
        var settings = CFDAnalysisSettings.standard
        settings.solver = .simpleFoam
        settings.inletVelocity = 20
        settings.cellSizeMillimetres = 20
        settings.flowDirection = .plusX
        settings.groundMode = .freeFlow
        settings.characteristicLengthMetres = 0.1
        settings.endTimeOrIterations = 800
        settings.writeInterval = 200
        settings.referenceAreaMode = .custom
        settings.customReferenceAreaSquareMetres = referenceArea
        return settings
    }

    @MainActor
    static func runDragCase(
        model: WorkbenchModel,
        name: String,
        triangles: [STLIntegrity.Triangle],
        referenceArea: Double
    ) async throws -> Double {
        let settings = settings(referenceArea: referenceArea)
        return try await runCase(model: model, name: name, triangles: triangles, settings: settings) { adapter, casePath, box in
            try adapter.loadForceCoefficients(casePath: casePath, settings: settings, boundingBox: box).cd
        }
    }

    /// Case → mesh → solver in a folder of its own; `evaluate` reads the result.
    @MainActor
    static func runCase<Value>(
        model: WorkbenchModel, name: String, triangles: [STLIntegrity.Triangle], settings: CFDAnalysisSettings, pose: CFDBodyPose? = nil,
        domain customDomain: ComputationalDomain? = nil,
        evaluate: (OpenFOAMSolverAdapter, String, STLBoundingBox) async throws -> Value
    ) async throws -> Value {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldValidation-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stl = folder.appendingPathComponent("\(name).stl")
        try STLIntegrity.writeASCII(triangles, name: name, to: stl)

        var settings = settings
        if settings.caseKind == .internalFlow {
            // Openings picked on the end faces as in the face picker.
            let mesh = try STLAnalyzer().parseSTL(at: stl.path)
            for index in settings.openings.indices {
                let end = settings.openings[index].role == .inlet ? 0 : Double(mesh.boundingBox.maxX)
                settings.openings[index].region = FEMReferenceProblem.face(in: mesh, axis: 0, value: end)
            }
        }
        let run = model.validationRun
        try run?.begin(.environment, newCalculation: true)
        if !model.computeBackend.status.isReady {
            try await model.computeBackend.start()
        }
        try run?.begin(.setup)
        let box = try STLAnalyzer().analyzeSTL(at: stl.path)
        let domain = customDomain ?? (settings.caseKind == .internalFlow
            ? CFDInternalFlowBuilder.backgroundBox(box, cellSize: settings.cellSizeMillimetres)
            : DomainCalculator.calculate(for: box, flowDirection: settings.flowDirection, upDirection: settings.effectiveUpDirection, groundMode: settings.groundMode))
        let adapter = OpenFOAMSolverAdapter(compute: model.computeBackend, computeSettings: model.computeSettings)
        let caseURL = try adapter.prepareCase(
            caseName: "Validation_\(name)", stlPath: stl.path, settings: settings, domain: domain, boundingBox: box, pose: pose
        )
        defer { if !ValidationCatalog.keepsCaseFolders { try? FileManager.default.removeItem(at: caseURL) } }
        run?.opened(casePath: caseURL.path, solver: settings.solver.rawValue, maxIterations: settings.endTimeOrIterations)
        try run?.begin(.mesh)
        try await adapter.mesh(casePath: caseURL.path) { message, fraction in
            Task { @MainActor in run?.report(message, fraction: fraction, stage: .mesh) }
        }
        try run?.begin(.solve)
        try await adapter.runSolver(
            casePath: caseURL.path, solver: settings.solver.rawValue,
            endTime: settings.endTimeOrIterations, timeStepSeconds: nil
        ) { message, fraction in run?.report(message, fraction: fraction, stage: .solve) }
        try run?.begin(.evaluate)
        await run?.collectSolverHistory()
        return try await evaluate(adapter, caseURL.path, box)
    }

    /// Aluminium sphere with a heat source inside; Nusselt number on its diameter.
    @MainActor
    static func sphereNusselt(model: WorkbenchModel) async throws -> Double {
        var settings = settings(referenceArea: .pi / 4 * 0.01)
        settings.turbulenceModel = CFDTurbulenceModel.laminar.rawValue
        settings.fluid = .custom
        settings.dynamicViscosity = settings.fluidDensity * settings.inletVelocity * 0.1 / 100
        settings.heat.customHeatCapacity = 1000
        settings.heat.customConductivity = settings.dynamicViscosity * 1000 / 0.71
        let heat = settings.heat
        return try await runCase(model: model, name: "heated_sphere", triangles: sphere(diameter: 100), settings: settings) { _, casePath, _ in
            let result = try await OpenFOAMHeatPipeline(compute: model.computeBackend, settings: model.computeSettings).run(casePath: casePath, heat: heat) { message, fraction in
                model.validationRun?.report(message, fraction: fraction, stage: .solve)
            }
            guard let h = result.coefficient else { throw EvaluationError.noHeatFlow }
            model.validationRun?.note(L("Heat balance error"), String(format: "%.2f %%", result.imbalance * 100))
            return h * 0.1 / result.fluid.conductivity
        }
    }

    enum EvaluationError: LocalizedError {
        case noDuctResult, noTorque, noCoreFlow, noHeatFlow
        var errorDescription: String? {
            switch self {
            case .noDuctResult: return L("The case has no pressure and flow at its openings.")
            case .noTorque: return L("The case has no torque of the rotating part.")
            case .noHeatFlow: return L("No heat flows between body and fluid.")
            case .noCoreFlow: return L("The case has no flow through the radiator core.")
            }
        }
    }

    static func ductSettings(cell: Double) -> CFDAnalysisSettings {
        var settings = settings(referenceArea: 0.01)
        settings.caseKind = .internalFlow
        settings.internalGeometry = .fluidVolume
        settings.cellSizeMillimetres = cell
        return settings
    }

    /// Straight duct along +x whose body is the flow volume, open at both ends.
    @MainActor
    static func runDuct(
        model: WorkbenchModel, name: String, triangles: [STLIntegrity.Triangle], length: Double, velocity: Double, settings: CFDAnalysisSettings
    ) async throws -> CFDInternalFlowResult {
        var settings = settings
        settings.inletVelocity = velocity
        settings.openings = [CFDOpeningPatch(name: "Inlet", role: .inlet, value: velocity),
                             CFDOpeningPatch(name: "Outlet", role: .outlet, value: 0)]
        return try await runCase(model: model, name: name, triangles: triangles, settings: settings) { _, casePath, _ in
            guard let result = CFDInternalFlowResult.read(casePath: casePath) else { throw EvaluationError.noDuctResult }
            model.validationRun?.note(L("Pressure loss"), String(format: "%.4g Pa", result.staticPressureLoss))
            return result
        }
    }

    /// Mean velocity through a free-standing core; the body is a small cube far to the side.
    @MainActor
    static func coreVelocity(model: WorkbenchModel) async throws -> Double {
        var settings = settings(referenceArea: 0.04)
        settings.inletVelocity = 10
        settings.cellSizeMillimetres = 50
        var core = CFDPorousZone()
        (core.minX, core.minY, core.minZ) = (-12.5, -100, -100)
        (core.maxX, core.maxY, core.maxZ) = (12.5, 100, 100)
        core.linearShare = 0
        // The theory knows no side force, which a core that blocks cross flow has.
        core.blocksCrossFlow = false
        core.referenceVelocity = 8
        core.pressureDropPa = 0.5 * settings.fluidDensity * 8 * 8
        settings.porousZones = [core]
        let shift = SIMD3<Double>(0, 900, 0)
        let cube = cube(edge: 40).map { ($0.0 + shift, $0.1 + shift, $0.2 + shift) }
        let domain = ComputationalDomain(minX: -1500, maxX: 2500, minY: -1200, maxY: 1200, minZ: -1200, maxZ: 1200)
        return try await runCase(model: model, name: "radiator", triangles: cube, settings: settings, domain: domain) { _, casePath, _ in
            guard let result = CFDPorousZoneResult.readAll(casePath: casePath).first else { throw EvaluationError.noCoreFlow }
            return result.velocity
        }
    }

    /// Disc Ø 100 × 20 mm in front of a fixed stub; torque of the disc [N·m].
    @MainActor
    static func discTorque(model: WorkbenchModel, rotatingZone: Bool) async throws -> Double {
        let disc = FEMReferenceProblem.roundBar(length: 20, diameter: 100, segments: 96)
        let shift = SIMD3<Double>(120, 0, 0)
        let stub = FEMReferenceProblem.roundBar(length: 60, diameter: 30, segments: 48).map { ($0.0 + shift, $0.1 + shift, $0.2 + shift) }
        var settings = settings(referenceArea: .pi / 4 * 0.01)
        settings.inletVelocity = 5
        var rotor = CFDRotatingPart()
        rotor.region = .cylinder
        rotor.axis = .plusX
        rotor.rpm = 6000
        rotor.usesBodyCentre = false
        rotor.originX = 10
        rotor.radiusMillimetres = 60
        rotor.lengthMillimetres = 40
        rotor.rotatesSurroundingAir = rotatingZone
        settings.rotatingParts = [rotor]
        return try await runCase(model: model, name: rotatingZone ? "disc_mrf" : "disc_wall", triangles: disc + stub, settings: settings) { _, casePath, _ in
            guard let torque = CFDShaftTorqueResult.readAll(casePath: casePath, transient: false).first?.torque, torque != 0 else { throw EvaluationError.noTorque }
            model.validationRun?.note(L("Torque"), String(format: "%.4g N·m", torque))
            return torque
        }
    }

    /// Lift coefficient of the sample wing (chord 200, span 600 mm) at 30 m/s,
    /// pitched the way angle studies and the aero map do it.
    @MainActor
    static func wingLift(model: WorkbenchModel, pitch: Double) async throws -> Double {
        var settings = settings(referenceArea: 0.2 * 0.6)
        settings.inletVelocity = 30
        settings.cellSizeMillimetres = 20
        settings.characteristicLengthMetres = 0.2
        let pose = CFDBodyPose(pitchDegrees: pitch, flowDirection: settings.flowDirection, upDirection: settings.effectiveUpDirection)
        return try await runCase(model: model, name: "wing_\(Int(pitch))", triangles: TutorialSample.wing.triangles(), settings: settings, pose: pose) { adapter, casePath, box in
            let lift = try adapter.loadForceCoefficients(casePath: casePath, settings: settings, boundingBox: box).cl
            model.validationRun?.note(L("Lift coefficient Cl"), String(format: "%.4f", lift))
            return lift
        }
    }

    /// Closed cube in millimetres centred at the origin, outward normals.
    static func cube(edge: Double) -> [STLIntegrity.Triangle] {
        let h = edge / 2
        let v = (0..<8).map { i in SIMD3<Double>(i & 1 == 0 ? -h : h, i & 2 == 0 ? -h : h, i & 4 == 0 ? -h : h) }
        let faces = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]]
        return faces.flatMap { f in [(v[f[0]], v[f[1]], v[f[2]]), (v[f[0]], v[f[2]], v[f[3]])] }
    }

    /// Closed UV sphere in millimetres centred at the origin, outward normals.
    static func sphere(diameter: Double, rings: Int = 32, segments: Int = 64) -> [STLIntegrity.Triangle] {
        let r = diameter / 2
        func point(_ ring: Int, _ segment: Int) -> SIMD3<Double> {
            let theta = Double.pi * Double(ring) / Double(rings)
            let phi = 2 * Double.pi * Double(segment % segments) / Double(segments)
            return SIMD3(r * sin(theta) * cos(phi), r * sin(theta) * sin(phi), r * cos(theta))
        }
        var triangles: [STLIntegrity.Triangle] = []
        for ring in 0..<rings {
            for segment in 0..<segments {
                let a = point(ring, segment), b = point(ring + 1, segment)
                let c = point(ring + 1, segment + 1), d = point(ring, segment + 1)
                if ring > 0 { triangles.append((a, b, d)) }
                if ring < rings - 1 { triangles.append((b, c, d)) }
            }
        }
        return triangles
    }
}
