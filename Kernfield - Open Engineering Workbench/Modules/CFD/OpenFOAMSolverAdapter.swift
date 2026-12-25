//
//  OpenFOAMSolverAdapter.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

final class OpenFOAMSolverAdapter: SolverAdapter {
    let id = "cfd.openfoam"
    let displayName = "OpenFOAM"

    private let compute: any ComputeBackend
    private let computeSettings: ComputeSettings
    private let caseBuilder = CaseBuilder()
    private let forceCoeffsReader = ForceCoeffsReader()

    private(set) var lastCaseURL: URL?

    init(compute: any ComputeBackend, computeSettings: ComputeSettings = ComputeSettings()) {
        self.compute = compute
        self.computeSettings = computeSettings
    }

    func prepareCase(
        caseName: String,
        stlPath: String,
        settings: CFDAnalysisSettings,
        domain: ComputationalDomain,
        boundingBox: STLBoundingBox,
        masterSTEPPath: String? = nil,
        pose: CFDBodyPose? = nil
    ) throws -> URL {
        let macRoot = computeSettings.macPath
        guard !macRoot.isEmpty else {
            throw SolverAdapterError.failed(L("Configure the Mac mount path in Settings before creating a case."))
        }

        var simulation = settings.asSimulationSettings()
        simulation.pose = pose
        let url = try caseBuilder.createCase(
            caseName: caseName,
            macOpenFOAMPath: macRoot,
            stlPath: stlPath,
            settings: simulation,
            domain: domain,
            boundingBox: boundingBox,
            masterSTEPPath: masterSTEPPath
        )
        lastCaseURL = url
        return url
    }

    func prepareCase(project: EngineeringProject) async throws {
        throw SolverAdapterError.notImplemented(.prepareCase)
    }

    func mesh(project: EngineeringProject) async throws {
        throw SolverAdapterError.notImplemented(.mesh)
    }

    func mesh(
        casePath: String,
        onProgress: @escaping @Sendable (String, Double) -> Void
    ) async throws {
        let pipeline = OpenFOAMMeshPipeline(compute: compute, settings: computeSettings)
        _ = try await pipeline.run(casePath: casePath, onProgress: onProgress)
    }

    func run(project: EngineeringProject) async throws {
        throw SolverAdapterError.notImplemented(.run)
    }

    func runSolver(
        casePath: String,
        solver: String,
        endTime: Double,
        timeStepSeconds: Double? = nil,
        continuingFrom startTime: Double? = nil,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws {
        let pipeline = OpenFOAMSolverPipeline(compute: compute, settings: computeSettings)
        try await pipeline.run(
            casePath: casePath,
            solver: solver,
            endTime: endTime,
            timeStepSeconds: timeStepSeconds,
            continuingFrom: startTime,
            onProgress: onProgress
        )
    }

    func cancelSolver(casePath: String, solver: String) async throws {
        let pipeline = OpenFOAMSolverPipeline(compute: compute, settings: computeSettings)
        try await pipeline.cancel(casePath: casePath, solver: solver)
    }

    func loadForceCoefficients(
        casePath: String,
        settings: CFDAnalysisSettings,
        boundingBox: STLBoundingBox?
    ) throws -> ForceCoefficientsResult {
        let result = forceCoeffsReader.readLatest(
            from: casePath,
            settings: settings.asSimulationSettings(),
            boundingBox: boundingBox
        )
        switch result {
        case .success(let value):
            return value
        case .failure(let error):
            throw error
        }
    }

    func prepareSurfacePreview(
        casePath: String,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws -> URL {
        let pipeline = OpenFOAMSurfacePreviewPipeline(compute: compute, settings: computeSettings)
        return try await pipeline.prepareSurfaceVTK(casePath: casePath, onProgress: onProgress)
    }

    func loadSurfaceMesh(
        casePath: String,
        quantity: ResultsColorQuantity,
        inletVelocity: Double
    ) throws -> ResultsMeshData {
        let pipeline = OpenFOAMSurfacePreviewPipeline(compute: compute, settings: computeSettings)
        return try pipeline.loadSurfaceMesh(
            casePath: casePath,
            quantity: quantity,
            inletVelocity: inletVelocity
        )
    }

    func prepareStreamlines(
        casePath: String,
        settings: CFDAnalysisSettings,
        domain: ComputationalDomain?,
        bodyBoundsMetres: (min: SIMD3<Double>, max: SIMD3<Double>)? = nil,
        rakeShiftBodyLengths: Double = 0,
        verticalShift: Double = 0,
        seedMode: CFDStreamlineSeedMode = .rake,
        probeRadiusFraction: Double = 0.10,
        probeDensity: Double = 0.45,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws -> StreamlineSet {
        let pipeline = OpenFOAMStreamlinesPipeline(compute: compute, settings: computeSettings)
        return try await pipeline.prepareStreamlines(
            casePath: casePath,
            analysis: settings,
            domain: domain,
            bodyBoundsMetres: bodyBoundsMetres,
            rakeShiftBodyLengths: rakeShiftBodyLengths,
            verticalShift: verticalShift,
            seedMode: seedMode,
            probeRadiusFraction: probeRadiusFraction,
            probeDensity: probeDensity,
            onProgress: onProgress
        )
    }

    func reintegrateStreamlines(
        casePath: String,
        settings: CFDAnalysisSettings,
        bodyBoundsMetres: (min: SIMD3<Double>, max: SIMD3<Double>)? = nil,
        rakeShiftBodyLengths: Double = 0,
        verticalShift: Double = 0,
        seedMode: CFDStreamlineSeedMode = .rake,
        probeRadiusFraction: Double = 0.10,
        probeDensity: Double = 0.45
    ) throws -> StreamlineSet {
        let pipeline = OpenFOAMStreamlinesPipeline(compute: compute, settings: computeSettings)
        return try pipeline.reintegrateStreamlines(
            casePath: casePath,
            analysis: settings,
            bodyBoundsMetres: bodyBoundsMetres,
            rakeShiftBodyLengths: rakeShiftBodyLengths,
            verticalShift: verticalShift,
            seedMode: seedMode,
            probeRadiusFraction: probeRadiusFraction,
            probeDensity: probeDensity
        )
    }

    func loadStreamlines(casePath: String) throws -> StreamlineSet {
        let pipeline = OpenFOAMStreamlinesPipeline(compute: compute, settings: computeSettings)
        return try pipeline.loadExistingStreamlines(casePath: casePath)
    }
}
