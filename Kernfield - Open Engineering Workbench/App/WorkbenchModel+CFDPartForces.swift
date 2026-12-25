//
//  WorkbenchModel+CFDPartForces.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

extension WorkbenchModel {
    /// Axles and ground [mm]; without input the axles are centred on the body.
    var cfdAxles: (front: Double, wheelbase: Double, ground: Double) {
        let own = cfdSettings.forceBreakdown, flow = cfdSettings.flowDirection, up = cfdSettings.effectiveUpDirection
        let base = own.wheelbaseMillimetres ?? formulaStudentSettings.wheelbaseMetres * 1000
        var front = 0.0
        if let set = own.frontAxleMillimetres {
            front = set
        } else if let box = geometryBoundingBox {
            let middle = (box.lower(flow.axis) + box.upper(flow.axis)) / 2
            front = middle - flow.sign * base / 2
        }
        let ground = currentComputationalDomain.map { up.sign > 0 ? $0.lower(up.axis) : $0.upper(up.axis) } ?? 0
        return (front, base, ground)
    }

    /// Wall loads of a finished case; exports the wall surface when it is missing or older than the run.
    func cfdSurfaceLoads(casePath: String, exports: Bool = true) async throws -> CFDSurfaceLoads {
        let geometry = importedGeometryPath
        let solved = URL(fileURLWithPath: casePath).appendingPathComponent("postProcessing/forceCoeffs1")
        let surface = OpenFOAMSurfacePreviewPipeline.findPreferredSurfaceVTK(in: casePath)
        func date(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        if exports, surface.map({ date($0) < date(solved) }) ?? true { try await exportCFDSurface(casePath: casePath) }
        return try await Task.detached(priority: .userInitiated) { try CFDSurfaceLoads.load(casePath: casePath, geometryPath: geometry) }.value
    }

    private func exportCFDSurface(casePath: String) async throws {
        _ = try await OpenFOAMSolverAdapter(compute: computeBackend, computeSettings: computeSettings)
            .prepareSurfacePreview(casePath: casePath) { message, progress in
                self.computeDetail = message
                self.computeProgress = progress
            }
    }

    /// Adds the wall shear to a case solved before 1.14 and exports the surface again.
    func computeCFDWallShear(casePath: String) async throws {
        guard !isComputeBusy, !isSimulationRunning else { throw CFDStudyError.step(L("Another calculation is running."), "") }
        guard let mapping = computeBackend.pathMapping ?? computeSettings.pathMapping, let remote = mapping.remotePath(forMacPath: casePath) else {
            throw ComputeBackendError.notReady(L("Mac/remote mount paths are not configured."))
        }
        isComputeBusy = true
        computeProgress = 0.1
        computeDetail = L("Calculating wall friction…")
        defer { isComputeBusy = false; computeProgress = 0 }
        let bootstrap = computeSettings.environmentBootstrapPath.isEmpty ? ComputeSettings.defaultEnvironmentBootstrapPath : computeSettings.environmentBootstrapPath
        let command = "source \(ShellQuoting.quote(bootstrap)); cd \(ShellQuoting.quote(remote)) || exit 1; "
            + "foamPostProcess -solver incompressibleFluid -func wallShearStress -latestTime >log.wallShearStress 2>&1; status=$?; tail -n 15 log.wallShearStress; exit $status"
        let result = try await computeBackend.exec(command, workingDirectory: nil)
        guard result.succeeded else {
            throw OpenFOAMSurfacePreviewError.exportFailed(OpenFOAMMeshPipeline.compactFailureOutput(result.standardOutput))
        }
        try await exportCFDSurface(casePath: casePath)
    }
}
