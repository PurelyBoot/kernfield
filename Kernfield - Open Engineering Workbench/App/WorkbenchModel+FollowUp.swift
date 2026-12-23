import Foundation

/// Sets up the calculations recommended in the result report. Nothing here starts a solver.
extension WorkbenchModel {
    /// Only while geometry and inputs are still those of the run; otherwise the
    /// follow-up would answer a different question.
    func canPrepareFollowUp(_ action: RunRecommendation.Action, for run: SimulationRun) -> Bool {
        guard !isComputeBusy, !isCFDStudyRunning, run.status == .completed,
              let hash = run.geometryHash, hash == activeGeometrySHA256,
              let config = run.configuration, config == (try? currentInputConfiguration(moduleID: run.module)) else { return false }
        switch action {
        case .meshStudy: return run.module == "cfd.openfoam"
        case .runUntilConverged:
            return run.module == "cfd.openfoam" && cfdSettings.solver == .simpleFoam && !cfdSettings.runUntilConverged
        case .finerFEMMesh: return run.module == "fem.calculix"
        }
    }

    func prepareFollowUp(_ action: RunRecommendation.Action, for run: SimulationRun) {
        guard canPrepareFollowUp(action, for: run), verifyCaseGeometry(moduleID: run.module) else { return }
        switch action {
        case .meshStudy:
            setCFDStudy(.meshIndependence(baseCellSizeMillimetres: cfdSettings.cellSizeMillimetres,
                                          name: "GCI-" + run.id.uuidString.prefix(8)))
            cfdStep = .run
            statusMessage = L("Three-mesh study prepared. Start it on the Run page.")
        case .runUntilConverged:
            cfdSettings.runUntilConverged = true
            cfdStep = .run
            statusMessage = L("Run until converged is on. Start the solver again.")
        case .finerFEMMesh:
            femSettings.elementSizeMillimetres /= 1.5
            femStep = .mesh
            statusMessage = L("Element size reduced to \(String(format: "%.3g", femSettings.elementSizeMillimetres)) mm. Mesh and solve again.")
        }
        selection = .module(run.module)
    }
}
