//
//  WorkbenchModel+CFDMeshView.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

extension WorkbenchModel {
    /// Writes the three cut planes and the meshed body once, then shows the
    /// selected section.
    func prepareCFDMeshView() async {
        guard !openFOAMCasePath.isEmpty, !isComputeBusy, !isSimulationRunning else { return }
        guard FileManager.default.fileExists(atPath: URL(fileURLWithPath: openFOAMCasePath)
            .appendingPathComponent("log.checkMesh").path) else {
            statusMessage = L("Generate the mesh first.")
            return
        }
        guard let centre = OpenFOAMMeshViewPipeline.bodyCentreMetres(casePath: openFOAMCasePath) else {
            statusMessage = L("The case has no body STL in constant/triSurface.")
            return
        }
        guard await stageCaseForCompute(moduleID: "cfd.openfoam") else { return }
        isComputeBusy = true
        computeProgress = 0.2
        computeDetail = L("Cutting the mesh (foamPostProcess)…")
        defer { isComputeBusy = false; computeProgress = 0 }
        let axes = CFDPressureSection.Axes(flowDirection: cfdSettings.flowDirection, upDirection: cfdSettings.effectiveUpDirection)
        do {
            try await runCaseCommand { bootstrap, remote in
                OpenFOAMMeshViewPipeline.remoteCommand(bootstrap: bootstrap, remoteCase: remote, centre: centre, axes: axes)
            }
            await loadCFDMeshView()
            if cfdMeshView == nil {
                statusMessage = L("OpenFOAM wrote no mesh sections (see \(OpenFOAMMeshViewPipeline.logFileName)).")
            }
        } catch {
            statusMessage = error.localizedDescription
            presentToolchainFailure(error)
        }
    }

    /// Reads the prepared section from disk (no compute).
    func loadCFDMeshView() async {
        let casePath = openFOAMCasePath
        let section = cfdMeshViewSection
        guard !casePath.isEmpty, OpenFOAMMeshViewPipeline.isPrepared(casePath: casePath) else {
            cfdMeshView = nil
            cfdMeshViewInfo = nil
            return
        }
        let view = await Task.detached(priority: .userInitiated) {
            OpenFOAMMeshViewPipeline.readView(casePath: casePath, section: section)
        }.value
        guard casePath == openFOAMCasePath, section == cfdMeshViewSection else { return }
        cfdMeshView = view?.mesh
        cfdMeshViewInfo = view?.section
    }
}
