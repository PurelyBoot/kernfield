//
//  WorkbenchModel+CFDHeat.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

extension WorkbenchModel {
    /// Calculates the temperatures in fluid and body for a finished flow case.
    func startCFDHeat(casePath: String, onFinish: @escaping @MainActor (Result<CFDHeatResult, any Error>) -> Void) {
        guard !isComputeBusy, !isSimulationRunning else {
            onFinish(.failure(CFDHeatError.unavailable(L("Another calculation is running."))))
            return
        }
        isComputeBusy = true
        isCFDHeatRunning = true
        computeProgress = 0
        computeDetail = L("Preparing the body…")
        let settings = cfdSettings.heat
        cfdHeatTask = Task {
            defer { isComputeBusy = false; isCFDHeatRunning = false; computeProgress = 0; cfdHeatTask = nil }
            do {
                if !computeBackend.status.isReady { try await computeBackend.start() }
                let result = try await OpenFOAMHeatPipeline(compute: computeBackend, settings: computeSettings).run(casePath: casePath, heat: settings) { [weak self] text, progress in
                    guard let self, self.isCFDHeatRunning else { return }
                    self.computeDetail = text
                    self.computeProgress = progress
                }
                statusMessage = L("Heat calculation finished: \(String(format: "%.1f", result.bodyMaximum)) °C at the hottest place.")
                computeDetail = statusMessage
                // Other cases may lie on a slow drive; nobody has to wait for them.
                let folder = URL(fileURLWithPath: casePath).appendingPathComponent(CFDHeatCaseWriter.folderName).standardizedFileURL.path
                Task {
                    for slot in resultsWorkspace.slots where slot.path == folder { await resultsWorkspace.reload(slot.id) }
                    await rescanResults()
                }
                onFinish(.success(result))
            } catch {
                let wasCancelled = Task.isCancelled
                statusMessage = wasCancelled ? L("Heat calculation cancelled.") : error.localizedDescription
                computeDetail = statusMessage
                onFinish(.failure(wasCancelled ? CancellationError() : error))
            }
        }
    }

    func cancelCFDHeat(casePath: String) async {
        cfdHeatTask?.cancel()
        // Ends the solver in the compute environment too; while meshing there is none yet.
        try? await OpenFOAMHeatPipeline(compute: computeBackend, settings: computeSettings).cancel(casePath: casePath)
    }
}
