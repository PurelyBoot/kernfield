//
//  CalculiXSolverAdapter.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// CalculiX adapter — prepare locally, mesh/solve on Multipass (gmsh + ccx).
final class CalculiXSolverAdapter: SolverAdapter {
    let id = "fem.calculix"
    let displayName = "CalculiX"

    private let compute: any ComputeBackend
    private let computeSettings: ComputeSettings
    private let caseBuilder = CalculiXCaseBuilder()
    private let inpWriter = CalculiXInpWriter()
    private let resultsReader = CalculiXResultsReader()

    private(set) var lastCaseURL: URL?

    init(compute: any ComputeBackend, computeSettings: ComputeSettings = ComputeSettings()) {
        self.compute = compute
        self.computeSettings = computeSettings
    }

    func prepareCase(
        caseName: String,
        stlPath: String,
        settings: FEMAnalysisSettings,
        material: EngineeringMaterial,
        boundingBox: STLBoundingBox?,
        prebuiltSolid: VoxelSolid? = nil,
        deferVoxelMesh: Bool = false
    ) throws -> URL {
        let url = try caseBuilder.createCase(
            caseName: caseName,
            macRoot: computeSettings.macPath,
            stlPath: stlPath,
            settings: settings,
            material: material,
            boundingBox: boundingBox,
            prebuiltSolid: prebuiltSolid,
            deferVoxelMesh: deferVoxelMesh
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
        material: EngineeringMaterial,
        settings: FEMAnalysisSettings,
        sourceSTLPath: String? = nil,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws {
        let pipeline = CalculiXMeshPipeline(compute: compute, settings: computeSettings)
        let meshStartedAt = Date()
        do {
            let result = try await pipeline.run(casePath: casePath, elementSizeMillimetres: settings.elementSizeMillimetres) { message, progress in
                // Keep early mesh phase in the first third of the bar.
                onProgress(message, min(0.32, progress * 0.32))
            }
            ComputeTimingStore.record(casePath: casePath, stage: result.label == "voxel" ? "Voxel mesh reuse" : "gmsh volume mesh", startedAt: meshStartedAt, succeeded: true)
        } catch {
            ComputeTimingStore.record(casePath: casePath, stage: "gmsh volume mesh", startedAt: meshStartedAt, succeeded: false)
            throw error
        }
        let inputStartedAt = Date()
        await onProgress(L("Writing CalculiX job.inp…"), 0.35)
        // Face picks refer to the project STL triangle indices — not the voxelized case geometry.
        let mappingSTL = sourceSTLPath
            ?? URL(fileURLWithPath: casePath).appendingPathComponent(CalculiXCaseBuilder.geometryFileName).path
        var writer = inpWriter
        writer.solverMemoryGiB = Double(computeSettings.effectiveResources().memoryGiB)
        let (progressStream, progressContinuation) = AsyncStream<(String, Double)>.makeStream()
        let progressTask = Task {
            for await (message, fraction) in progressStream {
                await onProgress(message, 0.35 + fraction * 0.60)
            }
        }
        do {
            _ = try await Task.detached {
                try writer.writeJob(
                    casePath: casePath,
                    material: material,
                    settings: settings,
                    stlPath: mappingSTL,
                    onProgress: { message, fraction in
                        progressContinuation.yield((message, fraction))
                    }
                )
            }.value
            progressContinuation.finish()
            await progressTask.value
            ComputeTimingStore.record(casePath: casePath, stage: "job.inp generation", startedAt: inputStartedAt, succeeded: true)
        } catch {
            progressContinuation.finish()
            await progressTask.value
            ComputeTimingStore.record(casePath: casePath, stage: "job.inp generation", startedAt: inputStartedAt, succeeded: false)
            throw error
        }
        await onProgress(L("Mesh + job.inp ready."), 1)
    }


    func run(project: EngineeringProject) async throws {
        throw SolverAdapterError.notImplemented(.run)
    }

    func runSolver(
        casePath: String,
        solverThreads: Int = 0,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws {
        let pipeline = CalculiXSolverPipeline(compute: compute, settings: computeSettings, solverThreads: solverThreads)
        try await pipeline.run(casePath: casePath, onProgress: onProgress)
    }

    func cancelSolver(casePath: String) async throws {
        let pipeline = CalculiXSolverPipeline(compute: compute, settings: computeSettings)
        try await pipeline.cancel(casePath: casePath)
    }

    func loadResults(casePath: String) -> CalculiXSolveSummary {
        resultsReader.readSummary(casePath: casePath)
    }

    func loadNodalResults(casePath: String) throws -> FEMNodalResults {
        try resultsReader.readNodalResults(casePath: casePath)
    }
}
