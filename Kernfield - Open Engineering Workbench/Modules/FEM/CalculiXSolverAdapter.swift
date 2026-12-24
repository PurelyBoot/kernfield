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
        tetSource: FEMTetGeometrySource? = nil,
        bodyMaterials: [Int: EngineeringMaterial] = [:],
        usesSizeField: Bool = false,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws {
        let pipeline = CalculiXMeshPipeline(compute: compute, settings: computeSettings)
        let meshStartedAt = Date()
        // Face picks refer to the project STL triangle indices, not to the voxelized case geometry.
        let mappingSTL = sourceSTLPath
            ?? URL(fileURLWithPath: casePath).appendingPathComponent(CalculiXCaseBuilder.geometryFileName).path
        try await Task.detached {
            let needsPicks = settings.usesConformingMesh && (!settings.tetMesh.refinements.isEmpty || !settings.bearings.isEmpty)
            let picked = needsPicks ? try STLAnalyzer().parseSTL(at: mappingSTL) : nil
            if let picked { try Self.checkBearingSeats(settings.bearings, mesh: picked) }
            try CalculiXMeshPipeline.prepareMeshMethod(
                casePath: casePath, settings: settings, stlMesh: picked,
                source: tetSource, usesSizeField: usesSizeField)
        }.value
        do {
            let hasPressFit = settings.contact.isEnabled && settings.contact.pairs.contains { $0.interferenceMillimetres > 0 }
            let result = try await pipeline.run(casePath: casePath, elementSizeMillimetres: settings.elementSizeMillimetres,
                                                allowsStraightEdges: !hasPressFit) { message, progress in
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
        var writer = inpWriter
        writer.bodyMaterials = bodyMaterials
        if !settings.usesConformingMesh, let levels = CalculiXVoxelMesher.printLevels(casePath: casePath) {
            writer.bodyMaterials = PrintedFill.materials(levels: levels, base: material)
        }
        writer.solverMemoryGiB = Double(computeSettings.effectiveResources().memoryGiB)
        let (progressStream, progressContinuation) = AsyncStream<(String, Double)>.makeStream()
        let progressTask = Task {
            for await (message, fraction) in progressStream {
                await onProgress(message, 0.35 + fraction * 0.60)
            }
        }
        do {
            _ = try await Task.detached {
                if settings.usesConformingMesh { try Self.recordParts(casePath: casePath, settings: settings) }
                return try writer.writeJob(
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

    /// Finds an unusable seat before the mesh is generated.
    static func checkBearingSeats(_ bearings: [FEMBearing], mesh: STLMesh) throws {
        for bearing in bearings {
            guard let fit = FEMCylinderFit.fit(mesh: mesh, triangleIndices: bearing.region.triangleIndices), fit.isCylinder else {
                throw CalculiXInpWriterError.writeFailed(L("Bearing “\(bearing.name)” needs a cylindrical seat."))
            }
        }
    }

    /// Part list and touching surfaces for the contact settings.
    static func recordParts(casePath: String, settings: FEMAnalysisSettings) throws {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(CalculiXVoxelMesher.meshFileName)
        let mesh = try CalculiXInpWriter.parseMSH2(at: url)
        let surface = FEMConformingSurface(mesh: mesh)
        var parts = FEMMeshAssembly(bodies: FEMMeshAssembly.bodies(of: mesh, positions: surface.positions))
        if parts.bodies.count > 1 {
            parts.contacts = surface.contactPairs(toleranceMetres: max(settings.contact.searchToleranceMillimetres, 1e-3) * 1e-3).map {
                FEMMeshContact(bodyA: $0.bodyA, bodyB: $0.bodyB, areaSquareMillimetres: $0.areaSquareMetres * 1e6)
            }
        }
        try parts.write(casePath: casePath)
    }

    func run(project: EngineeringProject) async throws {
        throw SolverAdapterError.notImplemented(.run)
    }

    func runSolver(
        casePath: String,
        solverThreads: Int = 0,
        onConvergence: (@MainActor (CCXConvergence) -> Void)? = nil,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws {
        let pipeline = CalculiXSolverPipeline(compute: compute, settings: computeSettings, solverThreads: solverThreads)
        try await pipeline.run(casePath: casePath, onConvergence: onConvergence, onProgress: onProgress)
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
