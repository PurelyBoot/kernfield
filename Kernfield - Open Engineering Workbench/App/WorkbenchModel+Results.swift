//
//  WorkbenchModel+Results.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

extension WorkbenchModel {
    /// Looks for finished cases in the case folders and in the project.
    func rescanResults() async {
        let recorded = project.analyses.compactMap(\.caseDirectoryPath) + [openFOAMCasePath, calculiXCasePath]
        await resultsWorkspace.rescan(roots: [caseWorkspace.workingRoot, caseWorkspace.archiveRoot], paths: recorded.filter { !$0.isEmpty })
    }

    /// Opens a finished case in the Results module.
    func showInResults(casePath: String) {
        selection = .module(ResultsModule.moduleID)
        Task {
            let path = URL(fileURLWithPath: casePath).standardizedFileURL.path
            // The other cases may lie on a slow drive; this one opens at once.
            await resultsWorkspace.addSource(at: path)
            Task { await rescanResults() }
            guard let slot = resultsWorkspace.slots.first, slot.path != path || slot.dataset == nil else { return }
            await resultsWorkspace.open(path, in: slot.id)
        }
    }

    /// Writes the flow volume of a finished case with foamToVTK.
    func exportResultsVolume(casePath: String) async -> Bool {
        guard !isComputeBusy, !isSimulationRunning else {
            statusMessage = L("Another calculation is running.")
            return false
        }
        isComputeBusy = true
        computeProgress = 0.05
        defer { isComputeBusy = false; computeProgress = 0 }
        do {
            try await OpenFOAMStreamlinesPipeline(compute: computeBackend, settings: computeSettings).exportVolumeVTK(casePath: casePath) { message, progress in
                self.computeDetail = message
                self.computeProgress = progress
            }
            return true
        } catch {
            statusMessage = error.localizedDescription
            presentToolchainFailure(error)
            return false
        }
    }
}
