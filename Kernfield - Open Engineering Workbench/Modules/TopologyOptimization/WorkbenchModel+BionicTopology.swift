//
//  WorkbenchModel+BionicTopology.swift
//  Kernfield - Open Engineering Workbench
//
//  Runs the load-path optimisation with the loads, supports and material of
//  the FEM setup. A solved FEM case is not required: the optimiser solves the
//  part itself in every iteration.
//

import Foundation

extension WorkbenchModel {
    func runBionicTopologyOptimization() async {
        guard !isComputeBusy, !isFEMSimulationRunning, !isSimulationRunning else { return }
        let input: GenerativeDesignInput
        do {
            input = try generativeDesignInput()
            guard (input.yieldStrengthPa ?? 0) > 0 else { throw TopologyOptimizationError.missingYieldStrength }
        } catch {
            topoStatusText = error.localizedDescription
            statusMessage = topoStatusText
            return
        }
        let flag = GenerativeCancelFlag()
        topoCancelFlag = flag
        isComputeBusy = true
        computeProgress = 0.02
        computeDetail = L("Running topology optimization…")
        statusMessage = computeDetail
        topoStatusText = computeDetail
        topoDensityField = nil
        topoOptimizationResult = nil
        topoSolvedSettings = nil
        topoLivePoints = []
        let loadCases = femSettings.includedLoadCases
        defer {
            isComputeBusy = false
            topoCancelFlag = nil
            topoLiveShape = nil
        }
        let settings = topoSettings
        let live = TopologyLiveShapeBuilder { shape in
            Task { @MainActor in
                // A late surface must not reappear after the run or in the next one.
                guard self.isComputeBusy, self.topoCancelFlag === flag, shape.number > self.topoLiveShape?.number ?? 0 else { return }
                self.topoLiveShape = shape
            }
        }
        do {
            let outcome = try await Task.detached(priority: .userInitiated) {
                try TopologyBionicOptimizer.explore(
                    input: input, settings: settings, isCancelled: { flag.isCancelled }, live: live,
                    onIterate: { point in
                        Task { @MainActor in
                            guard self.isComputeBusy, self.topoCancelFlag === flag else { return }
                            self.topoLivePoints.append(point)
                        }
                    },
                    onProgress: { message, fraction in
                        Task { @MainActor in
                            guard self.isComputeBusy, self.topoCancelFlag === flag else { return }
                            self.computeProgress = fraction
                            self.computeDetail = message
                            self.topoStatusText = message
                        }
                    }
                )
            }.value
            let result = outcome.result
            storeTopologyResult(result, settings: settings, loadCases: loadCases, variants: outcome.results.count > 1 ? outcome.results : [])
            let summary = result.bionic
            topoStatusText = String(
                format: L("Bionic proposal: %.0f%% of the volume kept, %.0f%% of the original stiffness, stress %@ of %@ allowable. %@"),
                result.volumeFractionAchieved * 100, (summary?.relativeStiffness ?? 0) * 100,
                formatTopoStress(summary?.designStressPa ?? 0), formatTopoStress(result.allowableStressPa), result.notes
            )
            if settings.goal != .volume {
                topoStatusText = result.stopReason + " " + L("\(outcome.results.count) parts were calculated; compare them in the results.") + " " + topoStatusText
            }
            computeProgress = 1
            topoStep = .results
        } catch is CancellationError {
            topoStatusText = L("Run stopped.")
            computeProgress = 0
        } catch {
            topoStatusText = error.localizedDescription
            computeProgress = 0
        }
        statusMessage = topoStatusText
        computeDetail = topoStatusText
    }

    func cancelBionicTopologyOptimization() {
        topoCancelFlag?.cancel()
        topoStatusText = L("Stopping after the current iteration…")
    }
}
