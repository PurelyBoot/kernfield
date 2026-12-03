//
//  WorkbenchModel+CFDRefinement.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

extension WorkbenchModel {
    /// Marks under-resolved cells of the solved case (no mesh change yet).
    func analyzeCFDRefinement() async {
        guard !openFOAMCasePath.isEmpty, !isComputeBusy, !isSimulationRunning else { return }
        guard let time = OpenFOAMMeshAdaptation.latestTimeDirectory(casePath: openFOAMCasePath) else {
            statusMessage = OpenFOAMMeshAdaptation.AdaptationError.noSolution.localizedDescription
            return
        }
        guard await stageCaseForCompute(moduleID: "cfd.openfoam") else { return }
        isComputeBusy = true
        computeProgress = 0.1
        computeDetail = L("Computing velocity gradients and cell sizes…")
        defer { isComputeBusy = false; computeProgress = 0 }
        let casePath = openFOAMCasePath
        let threshold = cfdRefinementSensitivity.threshold
        let freestream = OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: casePath)
            .map(\.inletVelocity).flatMap { $0 > 0 ? $0 : nil } ?? cfdSettings.inletVelocity
        do {
            try await runCaseCommand { bootstrap, remote in
                OpenFOAMMeshAdaptation.remoteAnalyzeCommand(bootstrap: bootstrap, remoteCase: remote)
            }
            computeDetail = L("Evaluating the refinement indicator…")
            computeProgress = 0.6
            let plan = try await Task.detached(priority: .userInitiated) { () throws -> OpenFOAMMeshAdaptation.Plan in
                let folder = URL(fileURLWithPath: casePath).appendingPathComponent(time, isDirectory: true)
                let grad = try OpenFOAMMeshAdaptation.readInternalScalarField(folder.appendingPathComponent("mag(grad(U))"))
                let volume = try OpenFOAMMeshAdaptation.readInternalScalarField(folder.appendingPathComponent("V"))
                let indicator = try OpenFOAMMeshAdaptation.indicator(magGradU: grad, cellVolumes: volume, freestream: freestream)
                try OpenFOAMMeshAdaptation.indicatorFieldText(indicator)
                    .write(to: folder.appendingPathComponent(OpenFOAMMeshAdaptation.indicatorField), atomically: true, encoding: .utf8)
                return OpenFOAMMeshAdaptation.plan(indicator: indicator, threshold: threshold, timeDirectory: time)
            }.value
            cfdRefinementPlan = plan
            statusMessage = plan.summary
        } catch {
            cfdRefinementPlan = nil
            statusMessage = error.localizedDescription
            presentToolchainFailure(error)
        }
    }

    /// Splits the marked cells and maps the solution onto the finer mesh.
    /// Continue the run afterwards ("Continue") to converge on it.
    func refineCFDMesh() async {
        guard let plan = cfdRefinementPlan, !isComputeBusy, !isSimulationRunning else { return }
        guard plan.markedCells > 0 else {
            statusMessage = OpenFOAMMeshAdaptation.AdaptationError.nothingToRefine(plan.maximumIndicator).localizedDescription
            return
        }
        guard plan.estimatedCells <= cfdRefinementCellLimit else {
            statusMessage = OpenFOAMMeshAdaptation.AdaptationError.tooManyCells(plan.estimatedCells, cfdRefinementCellLimit).localizedDescription
            return
        }
        guard await stageCaseForCompute(moduleID: "cfd.openfoam") else { return }
        isComputeBusy = true
        computeProgress = 0.2
        computeDetail = L("Refining \(plan.markedCells) cells (refineHexMesh)…")
        defer { isComputeBusy = false; computeProgress = 0 }
        let wall = OpenFOAMMeshAdaptation.wallDistance(cellSizeMillimetres: cfdSettings.cellSizeMillimetres)
        do {
            try await runCaseCommand { bootstrap, remote in
                OpenFOAMMeshAdaptation.remoteRefineCommand(bootstrap: bootstrap, remoteCase: remote, threshold: plan.threshold, wallDistance: wall)
            }
            // Views and caches belong to the old mesh.
            clearCFDViewCaches()
            cfdMeshQualityReport = nil
            cfdMeshQualityPreview = nil
            cfdRefinementPlan = nil
            let cells = (try? String(contentsOf: URL(fileURLWithPath: openFOAMCasePath).appendingPathComponent(OpenFOAMMeshAdaptation.logFileName), encoding: .utf8))
                .flatMap(WorkbenchModel.cellCount(fromCheckMesh:))
            statusMessage = L("Mesh refined") + (cells.map { L(" · \($0) cells") } ?? "") + ". " + L("Continue the run to converge on the finer mesh.")
            computeProgress = 1
        } catch {
            statusMessage = error.localizedDescription
            presentToolchainFailure(error)
        }
    }

    /// Runs a shell command in the open case on the compute backend.
    func runCaseCommand(_ build: (String, String) -> String) async throws {
        guard let mapping = computeBackend.pathMapping ?? computeSettings.pathMapping,
              let remote = mapping.remotePath(forMacPath: openFOAMCasePath) else {
            throw ComputeBackendError.notReady(L("Mac/remote mount paths are not configured."))
        }
        if !computeBackend.status.isReady { try await computeBackend.start() }
        let bootstrapPath = computeSettings.environmentBootstrapPath.isEmpty
            ? ComputeSettings.defaultEnvironmentBootstrapPath
            : computeSettings.environmentBootstrapPath
        let result = try await computeBackend.exec(build("source \(ShellQuoting.quote(bootstrapPath))", remote), workingDirectory: nil)
        guard result.succeeded else {
            throw ComputeBackendError.executionFailed(OpenFOAMMeshPipeline.compactFailureOutput(result.standardOutput))
        }
    }
}
