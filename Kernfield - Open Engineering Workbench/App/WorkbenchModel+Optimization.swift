//
//  WorkbenchModel+Optimization.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Runs an optimisation study: for every design the CAD parameters are set,
/// the B-rep is rebuilt as project geometry, mass comes from its volume, and
/// CFD and FEM run through the normal pipelines. FEM supports and loads are
/// found again on the new geometry (see OptimizationGeometry.remap). At the
/// end the original parameters and geometry are restored.
extension WorkbenchModel {
    func setOptimizationStudy(_ study: OptimizationStudy) {
        guard !isOptimizationRunning else { return }
        var study = study
        study.generateDesigns()
        optimizationStudy = study
        saveOptimizationStudy()
    }

    func startOptimization() {
        guard !isOptimizationRunning, !isComputeBusy, !isSimulationRunning, !isFEMSimulationRunning,
              optimizationStudy?.designs.contains(where: { $0.status == .queued }) == true else { return }
        isOptimizationRunning = true
        optimizationTask = Task { [weak self] in await self?.runOptimizationDesigns() }
    }

    func cancelOptimization() async {
        optimizationTask?.cancel()
        if isSimulationRunning { await cancelOpenFOAMSolver() }
        if isFEMSimulationRunning { await cancelCalculiXSolver() }
    }

    /// Writes a design's parameter values into the CAD table (e.g. to adopt a Pareto point).
    func applyOptimizationDesign(_ design: OptimizationDesign) {
        applyCADParameterValues(design.values)
        buildCADBRep()
    }

    private func applyCADParameterValues(_ values: [String: Double]) {
        for index in cadDocument.parameters.indices {
            if let value = values[cadDocument.parameters[index].name] {
                cadDocument.parameters[index].expression = String(format: "%.6g", value)
            }
        }
        // Dimensions that refer to the parameters follow (the B-rep build does the same).
        _ = try? CADParameterResolver.apply(&cadDocument)
    }

    private func runOptimizationDesigns() async {
        guard let initial = optimizationStudy else { return }
        let originalParameters = cadDocument.parameters
        let cfdBase = cfdSettings
        let femBase = femSettings
        let baseName = ProjectExportNaming.sanitizeStem(project.name.isEmpty ? "Opt" : project.name) + "_opt"
        var completed = 0
        var failed = 0

        while !Task.isCancelled, let index = optimizationStudy?.designs.firstIndex(where: { $0.status == .queued }) {
            guard var design = optimizationStudy?.designs[index] else { break }
            design.status = .running
            updateOptimizationDesign(design)
            do {
                design = try await evaluate(design, study: initial, baseName: baseName, cfdBase: cfdBase, femBase: femBase)
                design.status = .done
                completed += 1
            } catch is CancellationError {
                design.status = .cancelled
            } catch {
                design.status = Task.isCancelled ? .cancelled : .failed
                design.message = error.localizedDescription
                if design.status == .failed { failed += 1 }
            }
            updateOptimizationDesign(design)
            saveOptimizationStudy()
            postOptimizationEvent(design)
        }

        // Back to where the user started.
        if var study = optimizationStudy {
            for i in study.designs.indices where study.designs[i].status == .running { study.designs[i].status = .cancelled }
            optimizationStudy = study
        }
        cfdSettings = cfdBase
        femSettings = femBase
        cadDocument.parameters = originalParameters
        _ = try? await rebuildCADGeometry()
        isOptimizationRunning = false
        optimizationTask = nil
        saveOptimizationStudy()
        ComputeEventBus.shared.post(.queueDrained(completed: completed, failed: failed))
    }

    private func evaluate(
        _ input: OptimizationDesign, study: OptimizationStudy, baseName: String,
        cfdBase: CFDAnalysisSettings, femBase: FEMAnalysisSettings
    ) async throws -> OptimizationDesign {
        var design = input
        applyCADParameterValues(design.values)
        try await rebuildCADGeometry()
        try Task.checkCancellation()

        let stlPath = importedGeometryPath
        let mesh = try await Task.detached(priority: .userInitiated) { try STLAnalyzer().parseSTL(at: stlPath) }.value
        let volumeMM3 = OptimizationGeometry.volume(of: mesh)
        let density = selectedFEMMaterial?.densityKgM3 ?? 2700
        design.metrics[.volume] = volumeMM3 / 1000
        design.metrics[.mass] = volumeMM3 * 1e-9 * density

        if study.needsCFD {
            let run = try await runCFDPipeline(caseName: "\(baseName)\(design.index)_cfd", settings: cfdBase)
            design.cfdCasePath = run.casePath
            design.metrics[.cd] = run.forces.cd
            design.metrics[.cl] = run.forces.cl
            design.metrics[.dragForce] = run.forces.dragForce
            design.metrics[.liftToDrag] = abs(run.forces.cd) > 1e-12 ? run.forces.cl / run.forces.cd : nil
        }
        if study.needsFEM {
            femSettings = try Self.remapped(femBase, onto: mesh)
            calculiXCaseName = "\(baseName)\(design.index)_fem"
            let previousCase = calculiXCasePath
            await createCalculiXCase()
            try Task.checkCancellation()
            guard calculiXCasePath != previousCase, !calculiXCasePath.isEmpty else {
                throw CFDStudyError.step(L("FEM case creation failed"), statusMessage)
            }
            design.femCasePath = calculiXCasePath
            await runCalculiXMesh()
            try Task.checkCancellation()
            femResultsSummary = nil
            await runCalculiXSolver()
            await awaitCalculiXSolverRun()
            try Task.checkCancellation()
            guard let summary = femResultsSummary, let stress = summary.maxVonMises else {
                throw CFDStudyError.step(L("FEM solve failed"), femSolveStatusText)
            }
            design.metrics[.maxStress] = stress / 1e6
            design.metrics[.maxDisplacement] = summary.maxDisplacementMagnitude.map { $0 * 1000 }
        }
        return design
    }

    /// Supports, loads and moments picked on the original geometry, found
    /// again on the new one. Fails when a picked face no longer exists.
    static func remapped(_ settings: FEMAnalysisSettings, onto mesh: STLMesh) throws -> FEMAnalysisSettings {
        var out = settings
        func remap(_ region: FEMFaceRegion, _ name: String) throws -> FEMFaceRegion {
            guard let found = OptimizationGeometry.remap(region, onto: mesh) else {
                throw CFDStudyError.step(L("FEM setup"), L("The face of “\(name)” was not found on this design."))
            }
            return found
        }
        for i in out.surfaceSupports.indices { out.surfaceSupports[i].region = try remap(out.surfaceSupports[i].region, out.surfaceSupports[i].name) }
        for i in out.surfaceLoads.indices { out.surfaceLoads[i].region = try remap(out.surfaceLoads[i].region, out.surfaceLoads[i].name) }
        for i in out.surfaceMoments.indices { out.surfaceMoments[i].region = try remap(out.surfaceMoments[i].region, out.surfaceMoments[i].name) }
        // A case that is not solved may keep a face this design no longer has.
        for c in out.loadCases.indices where out.loadCases[c].isIncluded && out.loadCases[c].id != out.activeLoadCaseID {
            for i in out.loadCases[c].surfaceSupports.indices { out.loadCases[c].surfaceSupports[i].region = try remap(out.loadCases[c].surfaceSupports[i].region, out.loadCases[c].surfaceSupports[i].name) }
            for i in out.loadCases[c].surfaceLoads.indices { out.loadCases[c].surfaceLoads[i].region = try remap(out.loadCases[c].surfaceLoads[i].region, out.loadCases[c].surfaceLoads[i].name) }
            for i in out.loadCases[c].surfaceMoments.indices { out.loadCases[c].surfaceMoments[i].region = try remap(out.loadCases[c].surfaceMoments[i].region, out.loadCases[c].surfaceMoments[i].name) }
        }
        for i in out.bearings.indices { out.bearings[i].region = try remap(out.bearings[i].region, out.bearings[i].name) }
        for i in out.bolts.indices {
            out.bolts[i].headRegion = try remap(out.bolts[i].headRegion, out.bolts[i].name)
            out.bolts[i].threadRegion = try remap(out.bolts[i].threadRegion, out.bolts[i].name)
        }
        for i in out.tetMesh.refinements.indices {
            out.tetMesh.refinements[i].region = try remap(out.tetMesh.refinements[i].region, out.tetMesh.refinements[i].name)
        }
        return out
    }

    private func rebuildCADGeometry() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            buildCADBRep(then: { continuation.resume() }, onFailure: { message in
                continuation.resume(throwing: CFDStudyError.step(L("CAD rebuild failed"), message))
            })
        }
    }

    private func updateOptimizationDesign(_ design: OptimizationDesign) {
        guard var study = optimizationStudy, let index = study.designs.firstIndex(where: { $0.id == design.id }) else { return }
        study.designs[index] = design
        optimizationStudy = study
    }

    private func postOptimizationEvent(_ design: OptimizationDesign) {
        guard design.status == .done || design.status == .failed else { return }
        let figures = design.metrics.sorted { $0.key.rawValue < $1.key.rawValue }.map {
            ComputeFigure(label: $0.key.title, value: String(format: "%.4g", $0.value) + ($0.key.unit.isEmpty ? "" : " " + $0.key.unit))
        }
        ComputeEventBus.shared.post(.jobFinished(ComputeJobSummary(
            id: design.id,
            title: L("Optimization · design \(design.index)"),
            moduleID: "optimization",
            succeeded: design.status == .done,
            summary: design.status == .done ? figures.prefix(3).map { "\($0.label) \($0.value)" }.joined(separator: " · ") : (design.message ?? ""),
            casePath: design.cfdCasePath ?? design.femCasePath,
            figures: figures
        )))
    }

    /// study.json and study.csv under exports/Optimization/.
    func saveOptimizationStudy() {
        guard let study = optimizationStudy,
              let folder = exportsDirectoryURL(for: .optimization, run: Self.studySlug(study.name)) else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? encoder.encode(study).write(to: folder.appendingPathComponent("study.json"), options: .atomic)
        try? study.csv().write(to: folder.appendingPathComponent("study.csv"), atomically: true, encoding: .utf8)
    }
}
