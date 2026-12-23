//
//  FEMValidationCases.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import simd

/// End-to-end FEM reference cases (voxel mesh → CalculiX → result). Each case
/// builds a straight bar as STL, picks its end faces like the face picker does,
/// and runs the normal pipeline in its own case folder; the open project is not
/// touched. The same problems run as unit tests with an independent hex solver.
enum FEMValidationCases {
    @MainActor static var all: [ValidationCase] {
        (FEMReferenceProblem.all + FEMReferenceProblem.advanced).map { problem in
            ValidationCase(
                id: problem.id, moduleID: "fem.calculix",
                title: problem.title, reference: problem.reference,
                expected: problem.expected, tolerance: problem.tolerance, unit: problem.unit,
                needsCompute: true
            ) { model in
                try await problem.run(model: model)
            }
        }
    }
}

/// Straight bar along +x (0…L), cross-section centred on the x axis, clamped at
/// x = 0. Units: mm for geometry, N for forces.
struct FEMReferenceProblem: Sendable {
    enum Measure: Equatable, Sendable {
        /// Mean −u_z of the free end face [mm].
        case tipDeflection
        /// Mean u_x of the free end face [mm].
        case tipElongation
        /// Mean von Mises stress on the top face at mid-span, away from the edges [MPa].
        case topStressAtMidspan
        /// Mean von Mises stress over the mid-span cross-section [MPa].
        case sectionStressAtMidspan
        /// Eigenfrequency of the n-th elastic mode (1-based) [Hz].
        case frequency(mode: Int)
        /// Rate of twist between 30 % and 70 % of the length [°/m]
        /// (Saint-Venant: away from the clamp and the loaded face).
        case twistRate
        /// Shear stress at mid-span scaled to r = R/2: mean of τ·(R/2)/r over
        /// nodes with 0.35 R ≤ r ≤ 0.65 R, τ = σ_vM/√3 in pure shear [MPa].
        case torsionShearAtMidspan
        /// Engineering strain between 30 % and 70 % of the length [%].
        case axialStrain
        /// n-th load factor of a buckling analysis [1].
        case bucklingFactor(mode: Int)
    }

    let id: String
    let title: String
    let reference: String
    var lengthMillimetres: Double = 200
    var widthMillimetres: Double = 20
    var heightMillimetres: Double = 20
    var elementSizeMillimetres: Double = 2
    /// Load on the free end face, nil for none.
    var tipLoad: (direction: FEMLoadDirection, newtons: Double)?
    var gravity: Double = 0
    /// False for a free-free (unsupported) bar.
    var clampRoot = true
    /// Round bar of this diameter instead of the rectangular box.
    var diameterMillimetres: Double?
    /// Torque about +x on the free end face [N·m], about the axis of a
    /// cylindrical coordinate system fitted to the bar's lateral face.
    var tipTorque: Double?
    var momentApplication: FEMMomentApplication = .distributed
    var nonlinear = FEMNonlinearSettings()
    /// Nil uses `Self.material`.
    var customMaterial: EngineeringMaterial?
    let measure: Measure
    let expected: Double
    let tolerance: Double
    let unit: String

    /// Steel with round numbers so the expected values are easy to recompute.
    static let material = EngineeringMaterial(
        name: "Validation steel (E = 210 GPa, ν = 0.3)", category: .metals, family: "Steel",
        densityKgM3: 7850, youngsModulusPa: 210e9, poissonsRatio: 0.3, yieldStrengthPa: 355e6
    )

    var solvedMaterial: EngineeringMaterial { customMaterial ?? Self.material }

    /// Beyond linear isotropic elasticity; only CalculiX can run these.
    static var advanced: [FEMReferenceProblem] {
        let e = material.youngsModulusPa, axial = 160_000.0, area = 0.02 * 0.02
        // 400 × 20 × 10 mm, bending about the thin side: EI in N·m².
        let stiffness = e * 0.02 * pow(0.01, 3) / 12, length = 0.4
        var large = FEMNonlinearSettings(); large.largeDeformation = true
        var plastic = FEMNonlinearSettings(); plastic.plasticity = true
        var printed = FEMNonlinearSettings(); printed.directionalStiffness = true
        printed.primaryAxis = .z; printed.normalAxis = .x
        var hardening = material
        hardening.plasticTangentModulusPa = e / 10
        hardening.elongationAtBreakPercent = 20
        var print = material
        print.name = "Validation print"
        print.youngsModulusDirectionalPa = DirectionalScalars(v1: 3.5e9, v2: 3.5e9, v3: 2.4e9)
        // Finite strain: σ = F/A₀·e^ε, ε = σ/E + (σ − σ_y)/H with 1/H = 1/E_t − 1/E.
        var strain = 0.0
        for _ in 0..<50 {
            let stress = axial / area * exp(strain)
            strain = stress / e + (stress - 355e6) * (10 / e - 1 / e)
        }
        return [
            FEMReferenceProblem(id: "fem.buckling.euler", title: L("Column 400 × 20 × 10 mm, 1 kN compression: buckling factor"),
                                reference: L("Euler, one end clamped: F = π²EI/(4L²)"), lengthMillimetres: 400, heightMillimetres: 10,
                                tipLoad: (.minusX, 1000), measure: .bucklingFactor(mode: 1),
                                expected: .pi * .pi * stiffness / (4 * length * length) / 1000, tolerance: 0.05, unit: "×"),
            FEMReferenceProblem(id: "fem.elastica.deflection", title: L("Cantilever 400 × 20 × 10 mm, F·L²/EI = 1: large deflection"),
                                reference: L("Elastica (Mattiasson 1981): w/L = 0.30172"), lengthMillimetres: 400, heightMillimetres: 10,
                                tipLoad: (.minusZ, stiffness / (length * length)), nonlinear: large, measure: .tipDeflection,
                                expected: 0.30172 * 400, tolerance: 0.05, unit: "mm"),
            FEMReferenceProblem(id: "fem.plastic.rod", title: L("Tension rod 20 × 20 mm above yield: strain"),
                                reference: L("Bilinear hardening with E_t = E/10 at finite strain"), tipLoad: (.plusX, axial),
                                nonlinear: plastic, customMaterial: hardening, measure: .axialStrain,
                                expected: (exp(strain) - 1) * 100, tolerance: 0.05, unit: "%"),
            FEMReferenceProblem(id: "fem.orthotropic.rod", title: L("Printed rod 20 × 20 mm pulled along the build direction: strain"),
                                reference: L("ε = F/(E₃A)"), tipLoad: (.plusX, 1000), nonlinear: printed, customMaterial: print,
                                measure: .axialStrain, expected: 1000 / (2.4e9 * area) * 100, tolerance: 0.03, unit: "%"),
        ]
    }

    static var all: [FEMReferenceProblem] {
        let e = material.youngsModulusPa, nu = material.poissonsRatio
        let length = 0.2, side = 0.02
        let area = side * side
        let inertia = side * side * side * side / 12
        let shear = e / (2 * (1 + nu))
        let force = 1000.0, axial = 10_000.0
        let bending = force * length * length * length / (3 * e * inertia) + force * length / (5.0 / 6 * shear * area)
        let weight = material.densityKgM3 * 9.81 * area
        // Slender 400 × 20 × 10 mm bar bending about its thin side: f = (βL)²/(2πL²)·√(EI/ρA).
        let slender = (length: 0.4, width: 0.02, height: 0.01)
        let beam = (e * slender.width * pow(slender.height, 3) / 12 / (material.densityKgM3 * slender.width * slender.height)).squareRoot()
        func frequency(_ betaL: Double) -> Double { betaL * betaL / (2 * .pi * slender.length * slender.length) * beam }
        func modal(_ id: String, _ title: String, _ reference: String, mode: Int, betaL: Double, clamped: Bool, tolerance: Double) -> FEMReferenceProblem {
            FEMReferenceProblem(id: id, title: title, reference: reference, lengthMillimetres: 400, widthMillimetres: 20,
                                heightMillimetres: 10, clampRoot: clamped, measure: .frequency(mode: mode),
                                expected: frequency(betaL), tolerance: tolerance, unit: "Hz")
        }
        // Round bar Ø 20 × 100 mm in torsion: τ = M·r/I_p, φ' = M/(G·I_p).
        let torque = 100.0, diameter = 0.02
        let polar = Double.pi * pow(diameter, 4) / 32
        func torsion(_ id: String, _ title: String, _ reference: String, measure: Measure, expected: Double, unit: String,
                     application: FEMMomentApplication = .distributed) -> FEMReferenceProblem {
            FEMReferenceProblem(id: id, title: title, reference: reference, lengthMillimetres: 100,
                                widthMillimetres: 20, heightMillimetres: 20, elementSizeMillimetres: 1.25,
                                diameterMillimetres: diameter * 1000, tipTorque: torque, momentApplication: application,
                                measure: measure, expected: expected, tolerance: 0.05, unit: unit)
        }
        return [
            FEMReferenceProblem(
                id: "fem.cantilever.deflection",
                title: L("Cantilever 200 × 20 × 20 mm, 1 kN end load: deflection"),
                reference: L("Timoshenko beam: w = FL³/3EI + FL/(κGA), κ = 5/6"),
                tipLoad: (.minusZ, force), measure: .tipDeflection,
                expected: bending * 1000, tolerance: 0.05, unit: "mm"
            ),
            FEMReferenceProblem(
                id: "fem.cantilever.stress",
                title: L("Cantilever 200 × 20 × 20 mm, 1 kN end load: bending stress at mid-span"),
                reference: L("Euler–Bernoulli: σ = M·c/I with M = F·L/2"),
                tipLoad: (.minusZ, force), measure: .topStressAtMidspan,
                expected: force * length / 2 * (side / 2) / inertia / 1e6, tolerance: 0.05, unit: "MPa"
            ),
            FEMReferenceProblem(
                id: "fem.rod.elongation",
                title: L("Tension rod 200 × 20 × 20 mm, 10 kN: elongation"),
                reference: L("Hooke: ΔL = FL/EA"),
                tipLoad: (.plusX, axial), measure: .tipElongation,
                expected: axial * length / (e * area) * 1000, tolerance: 0.03, unit: "mm"
            ),
            FEMReferenceProblem(
                id: "fem.rod.stress",
                title: L("Tension rod 200 × 20 × 20 mm, 10 kN: axial stress"),
                reference: L("σ = F/A"),
                tipLoad: (.plusX, axial), measure: .sectionStressAtMidspan,
                expected: axial / area / 1e6, tolerance: 0.03, unit: "MPa"
            ),
            FEMReferenceProblem(
                id: "fem.cantilever.gravity",
                title: L("Cantilever 200 × 20 × 20 mm under its own weight: deflection"),
                reference: L("Euler–Bernoulli: w = qL⁴/8EI with q = ρgA"),
                gravity: 9.81, measure: .tipDeflection,
                expected: weight * pow(length, 4) / (8 * e * inertia) * 1000, tolerance: 0.05, unit: "mm"
            ),
            modal("fem.modal.cantilever1", L("Cantilever 400 × 20 × 10 mm: 1st bending frequency"),
                  L("Euler–Bernoulli, βL = 1.8751"), mode: 1, betaL: 1.8751, clamped: true, tolerance: 0.03),
            modal("fem.modal.cantilever2", L("Cantilever 400 × 20 × 10 mm: 2nd flat-wise bending frequency (mode 3)"),
                  L("Euler–Bernoulli, βL = 4.6941"), mode: 3, betaL: 4.6941, clamped: true, tolerance: 0.05),
            modal("fem.modal.freefree1", L("Free-free bar 400 × 20 × 10 mm: 1st elastic frequency"),
                  L("Euler–Bernoulli, free-free, βL = 4.7300 (rigid-body modes excluded)"), mode: 1, betaL: 4.7300, clamped: false, tolerance: 0.05),
            torsion("fem.torsion.twist", L("Round bar Ø 20 × 100 mm, 100 N·m torque: rate of twist"),
                    L("Saint-Venant torsion: φ' = M/(G·I_p), I_p = πd⁴/32"), measure: .twistRate,
                    expected: torque / (shear * polar) * 180 / .pi, unit: "°/m"),
            torsion("fem.torsion.stress", L("Round bar Ø 20 × 100 mm, 100 N·m torque: shear stress at r = d/4"),
                    L("τ = M·r/I_p, from σ_vM = √3·τ"), measure: .torsionShearAtMidspan,
                    expected: torque * diameter / 4 / polar / 1e6, unit: "MPa"),
        ]
    }

    // MARK: Geometry and set-up

    /// Closed box or round bar, outward normals, millimetres.
    func triangles() -> [STLIntegrity.Triangle] {
        if let diameterMillimetres {
            return Self.roundBar(length: lengthMillimetres, diameter: diameterMillimetres, segments: 96)
        }
        return Self.box(length: lengthMillimetres, width: widthMillimetres, height: heightMillimetres)
    }

    /// Cylinder along +x (0…length) on the x axis: two fan caps and the
    /// lateral face, outward normals, millimetres.
    static func roundBar(length: Double, diameter: Double, segments: Int) -> [STLIntegrity.Triangle] {
        let r = diameter / 2
        func rim(_ x: Double, _ k: Int) -> SIMD3<Double> {
            let angle = 2 * Double.pi * Double(k % segments) / Double(segments)
            return SIMD3(x, r * cos(angle), r * sin(angle))
        }
        var triangles: [STLIntegrity.Triangle] = []
        for k in 0..<segments {
            triangles.append((SIMD3(0, 0, 0), rim(0, k + 1), rim(0, k)))
            triangles.append((SIMD3(length, 0, 0), rim(length, k), rim(length, k + 1)))
            triangles.append((rim(0, k), rim(0, k + 1), rim(length, k + 1)))
            triangles.append((rim(0, k), rim(length, k + 1), rim(length, k)))
        }
        return triangles
    }

    /// Box x ∈ [0, length], centred in y and z, outward normals, millimetres.
    static func box(length: Double, width: Double, height: Double) -> [STLIntegrity.Triangle] {
        let hy = width / 2, hz = height / 2
        let v = (0..<8).map { i in
            SIMD3<Double>(i & 1 == 0 ? 0 : length, i & 2 == 0 ? -hy : hy, i & 4 == 0 ? -hz : hz)
        }
        let faces = [[0, 2, 3, 1], [4, 5, 7, 6], [0, 1, 5, 4], [2, 6, 7, 3], [0, 4, 6, 2], [1, 3, 7, 5]]
        return faces.flatMap { f in [(v[f[0]], v[f[1]], v[f[2]]), (v[f[0]], v[f[2]], v[f[3]])] }
    }

    /// The planar face whose vertices all have coordinate `axis` (0 = x) equal to `value`,
    /// picked from one seed triangle as the face picker does.
    static func face(in mesh: STLMesh, axis: Int, value: Double) -> FEMFaceRegion? {
        let seed = (0..<mesh.triangleCount).first { t in
            (0..<3).allSatisfy { k in abs(Double(mesh.vertices[Int(mesh.indices[t * 3 + k]) * 3 + axis]) - value) < 1e-6 }
        }
        return seed.flatMap { STLFaceClusterer.region(from: mesh, seedTriangleIndex: $0) }
    }

    enum SetupError: LocalizedError {
        case facePick(String)
        var errorDescription: String? {
            switch self {
            case .facePick(let face): return L("The reference bar has no \(face) face to pick.")
            }
        }
    }

    /// Writes the bar STL into `folder` and returns it with the analysis settings
    /// (supports and loads picked on the end faces as in the face picker).
    func prepare(in folder: URL) throws -> (stl: URL, settings: FEMAnalysisSettings) {
        let stl = folder.appendingPathComponent("\(id).stl")
        try STLIntegrity.writeASCII(triangles(), name: id, to: stl)
        let mesh = try STLAnalyzer().parseSTL(at: stl.path)
        func face(atX x: Double, name: String) throws -> FEMFaceRegion {
            guard let region = Self.face(in: mesh, axis: 0, value: x) else { throw SetupError.facePick(name) }
            return region
        }
        var settings = FEMAnalysisSettings.standard
        settings.elementSizeMillimetres = elementSizeMillimetres
        settings.elementOrder = .first
        settings.gravityMagnitude = gravity
        settings.autoFixMinZ = false
        if clampRoot {
            settings.surfaceSupports = [FEMSurfaceSupport(name: "Clamp", region: try face(atX: 0, name: L("clamped end")), restraint: .fixed)]
        }
        settings.nonlinear = nonlinear
        if case .bucklingFactor(let mode) = measure {
            settings.analysisKind = .buckling
            settings.nonlinear.bucklingModeCount = mode + 2
        }
        if case .frequency(let mode) = measure {
            settings.analysisKind = .modal
            settings.modalModeCount = mode + 2
            settings.modalExcludeRigidBodyModes = true
        }
        if let tipTorque {
            // The lateral face gives the axis, as "Axis of the picked face" does in the editor.
            let lateral = (0..<mesh.triangleCount).filter { abs(STLFaceClusterer.triangleNormal(mesh: mesh, triangle: $0).0) < 0.5 }
            guard let shaft = STLFaceClusterer.region(from: mesh, triangleIndices: lateral) else { throw SetupError.facePick(L("lateral")) }
            var system = FEMCoordinateSystem.fitted(to: shaft, mesh: mesh, name: "Shaft axis")
            // Fitted axes carry an arbitrary sign; torque is about +x.
            if system.basis.z.x < 0 { system.axisX *= -1; system.axisY *= -1; system.axisZ *= -1 }
            settings.coordinateSystems = [system]
            var moment = FEMSurfaceMoment(name: "Torque", region: try face(atX: lengthMillimetres, name: L("loaded end")),
                                          magnitudeNewtonMetres: tipTorque)
            moment.coordinateSystemID = system.id
            moment.localAxisIndex = 2
            moment.application = momentApplication
            settings.surfaceMoments = [moment]
        }
        if let tipLoad {
            settings.surfaceLoads = [FEMSurfaceLoad(
                name: "End load", region: try face(atX: lengthMillimetres, name: L("loaded end")),
                direction: tipLoad.direction, magnitudeKind: .forceNewtons, magnitude: tipLoad.newtons
            )]
        }
        return (stl, settings)
    }

    // MARK: Evaluation

    enum EvaluationError: LocalizedError {
        case noNodes(String)
        case noStress
        var errorDescription: String? {
            switch self {
            case .noNodes(let place): return L("The result has no nodes at the \(place).")
            case .noStress: return L("The result has no von Mises stress.")
            }
        }
    }

    /// Frequency of the measured elastic mode.
    func evaluate(_ modal: FEMModalResults) throws -> Double {
        if case .bucklingFactor(let mode) = measure {
            guard modal.isBuckling, mode >= 1, mode <= modal.modes.count else { throw FEMModalResults.Failure.noBucklingFactors }
            return modal.modes[mode - 1].frequencyHz
        }
        guard case .frequency(let mode) = measure, mode >= 1, mode <= modal.modes.count else { throw FEMModalResults.Failure.noModes }
        return modal.modes[mode - 1].frequencyHz
    }

    /// Value of `measure` from nodal results in metres and pascal.
    func evaluate(_ results: FEMNodalResults) throws -> Double {
        let cell = elementSizeMillimetres / 1000
        let length = lengthMillimetres / 1000
        let band = cell * 0.25
        func mean(_ values: [Double], place: String) throws -> Double {
            guard !values.isEmpty else { throw EvaluationError.noNodes(place) }
            return values.reduce(0, +) / Double(values.count)
        }
        switch measure {
        case .tipDeflection, .tipElongation:
            let tip = results.nodes.filter { abs($0.position.x - length) < band }
            let values = tip.map { measure == .tipDeflection ? -$0.displacement.z : $0.displacement.x }
            return try mean(values, place: L("free end")) * 1000
        case .topStressAtMidspan, .sectionStressAtMidspan:
            let top = heightMillimetres / 2000, halfWidth = widthMillimetres / 2000
            let section = results.nodes.filter { abs($0.position.x - length / 2) < band }
            let picked = measure == .sectionStressAtMidspan ? section
                : section.filter { abs($0.position.z - top) < band && abs($0.position.y) <= halfWidth / 2 + band }
            let stresses = picked.compactMap(\.vonMises)
            guard !picked.isEmpty else { throw EvaluationError.noNodes(L("mid-span section")) }
            guard stresses.count == picked.count else { throw EvaluationError.noStress }
            return try mean(stresses, place: L("mid-span section")) / 1e6
        case .axialStrain:
            let x1 = nearestLayer(results, to: length * 0.3), x2 = nearestLayer(results, to: length * 0.7)
            func shift(_ x: Double) throws -> Double {
                try mean(results.nodes.filter { abs($0.position.x - x) < band }.map(\.displacement.x), place: L("section"))
            }
            return try (shift(x2) - shift(x1)) / (x2 - x1) * 100
        case .frequency, .bucklingFactor:
            throw FEMModalResults.Failure.noModes
        case .twistRate:
            // φ = u_θ / r with e_θ = x̂ × r̂ for the bar axis along x.
            func twist(at x: Double) throws -> Double {
                let radius = (diameterMillimetres ?? widthMillimetres) / 2000
                let values = results.nodes.compactMap { node -> Double? in
                    let p = node.position
                    let r = (p.y * p.y + p.z * p.z).squareRoot()
                    guard abs(p.x - x) < band, r > radius / 3 else { return nil }
                    return (-p.z * node.displacement.y + p.y * node.displacement.z) / (r * r)
                }
                return try mean(values, place: L("section"))
            }
            let x1 = length * 0.3, x2 = length * 0.7
            let s1 = nearestLayer(results, to: x1), s2 = nearestLayer(results, to: x2)
            return (try twist(at: s2) - twist(at: s1)) / (s2 - s1) * 180 / .pi
        case .torsionShearAtMidspan:
            let radius = (diameterMillimetres ?? widthMillimetres) / 2000
            let x = nearestLayer(results, to: length / 2)
            let values = results.nodes.compactMap { node -> Double? in
                let p = node.position
                let r = (p.y * p.y + p.z * p.z).squareRoot()
                guard abs(p.x - x) < band, r >= 0.35 * radius, r <= 0.65 * radius, let mises = node.vonMises else { return nil }
                return mises / 3.0.squareRoot() * (radius / 2) / r
            }
            return try mean(values, place: L("mid-span section")) / 1e6
        }
    }

    /// x of the node layer closest to `x` (voxel layers need not hit it exactly).
    private func nearestLayer(_ results: FEMNodalResults, to x: Double) -> Double {
        results.nodes.map(\.position.x).min { abs($0 - x) < abs($1 - x) } ?? x
    }

    // MARK: End-to-end run

    @MainActor
    func run(model: WorkbenchModel) async throws -> Double {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldValidation-\(id)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let (stl, settings) = try prepare(in: folder)

        let run = model.validationRun
        try run?.begin(.environment, newCalculation: true)
        if !model.computeBackend.status.isReady {
            try await model.computeBackend.start()
        }
        try run?.begin(.setup)
        let adapter = CalculiXSolverAdapter(compute: model.computeBackend, computeSettings: model.computeSettings)
        let caseURL = try adapter.prepareCase(
            caseName: "Validation_\(id.replacingOccurrences(of: ".", with: "_"))", stlPath: stl.path,
            settings: settings, material: solvedMaterial, boundingBox: try STLAnalyzer().analyzeSTL(at: stl.path)
        )
        defer { if !ValidationCatalog.keepsCaseFolders { try? FileManager.default.removeItem(at: caseURL) } }
        run?.opened(casePath: caseURL.path, solver: CalculiXSolverPipeline.solverBinary)
        try run?.begin(.mesh)
        try await adapter.mesh(casePath: caseURL.path, material: solvedMaterial, settings: settings, sourceSTLPath: stl.path) { message, fraction in
            run?.report(message, fraction: fraction, stage: .mesh)
        }
        try run?.begin(.solve)
        try await adapter.runSolver(casePath: caseURL.path) { message, fraction in run?.report(message, fraction: fraction, stage: .solve) }
        try run?.begin(.evaluate)
        run?.note(L("Element size"), String(format: "%.3g mm", elementSizeMillimetres))
        if case .frequency = measure {
            return try evaluate(try FEMModalResults.read(casePath: caseURL.path, rigidBodyCutoffHz: CalculiXInpWriter.rigidBodyCutoffHz))
        }
        if case .bucklingFactor = measure { return try evaluate(try FEMModalResults.readBuckling(casePath: caseURL.path)) }
        let results = try adapter.loadNodalResults(casePath: caseURL.path)
        run?.note(L("Nodes"), results.nodes.count.formatted())
        return try evaluate(results)
    }
}
