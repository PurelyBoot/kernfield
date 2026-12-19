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
            ValidationCase(
                id: "cfd.sphere", moduleID: "cfd.openfoam",
                title: L("Sphere, Ø 100 mm, 20 m/s"),
                reference: L("Subcritical sphere: Cd ≈ 0.47 (Re ≈ 1.4·10⁵; Schlichting, Achenbach 1972)"),
                expected: 0.47, tolerance: 0.20, unit: "Cd", needsCompute: true
            ) { model in
                try await runDragCase(model: model, name: "sphere", triangles: sphere(diameter: 100), referenceArea: .pi / 4 * 0.01)
            },
        ]
    }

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
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldValidation-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let stl = folder.appendingPathComponent("\(name).stl")
        try STLIntegrity.writeASCII(triangles, name: name, to: stl)

        if !model.computeBackend.status.isReady {
            try await model.computeBackend.start()
        }
        let settings = settings(referenceArea: referenceArea)
        let box = try STLAnalyzer().analyzeSTL(at: stl.path)
        let domain = DomainCalculator.calculate(for: box, flowDirection: settings.flowDirection, upDirection: settings.effectiveUpDirection, groundMode: settings.groundMode)
        let adapter = OpenFOAMSolverAdapter(compute: model.computeBackend, computeSettings: model.computeSettings)
        let caseURL = try adapter.prepareCase(
            caseName: "Validation_\(name)", stlPath: stl.path, settings: settings, domain: domain, boundingBox: box
        )
        try await adapter.mesh(casePath: caseURL.path) { _, _ in }
        try await adapter.runSolver(
            casePath: caseURL.path, solver: settings.solver.rawValue,
            endTime: settings.endTimeOrIterations, timeStepSeconds: nil
        ) { _, _ in }
        return try adapter.loadForceCoefficients(casePath: caseURL.path, settings: settings, boundingBox: box).cd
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
