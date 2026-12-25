//
//  OpenFOAMSurfacePreviewPipeline.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum OpenFOAMSurfacePreviewError: LocalizedError, Equatable {
    case noCase
    case noSurfaceVTK
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .noCase:
            return L("No OpenFOAM case path.")
        case .noSurfaceVTK:
            return L("No vehicle/body surface VTK found. Run “Prepare surface preview” after the solve.")
        case .exportFailed(let detail):
            return detail
        }
    }
}

/// Runs foamToVTK on the VM (optional) and locates a surface patch VTK for in-app coloring.
///
/// TODO(phase-2): volume VTK streamlines / vorticity-colored isosurfaces + multi-timestep CFD video.
/// Current v1 intentionally sticks to a single latest-time body/wall surface for speed and UI clarity.
struct OpenFOAMSurfacePreviewPipeline {
    var compute: any ComputeBackend
    var settings: ComputeSettings

    static let preferredPatchHints = ["vehicle", "body", "fuselage", "aircraft", "motorBike", "wing", "hull"]
    var heartbeatNanoseconds: UInt64 = 1_000_000_000

    /// Prefer an existing surface VTK under `VTK/`; otherwise run foamToVTK -latestTime -ascii.
    func prepareSurfaceVTK(
        casePath: String,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws -> URL {
        if let existing = Self.findPreferredSurfaceVTK(in: casePath) {
            await onProgress(L("Using existing surface VTK."), 1)
            return existing
        }

        guard let mapping = compute.pathMapping ?? settings.pathMapping else {
            throw ComputeBackendError.notReady(L("Mac/remote mount paths are not configured."))
        }
        guard let remoteCase = mapping.remotePath(forMacPath: casePath)
                ?? mapping.remotePath(forMacPath: casePath.hasSuffix("/") ? String(casePath.dropLast()) : casePath + "/") else {
            throw ComputeBackendError.notReady(L("Case is not under the configured Mac mount path (\(mapping.macRoot))."))
        }

        let bootstrapPath = settings.environmentBootstrapPath.isEmpty
            ? ComputeSettings.defaultEnvironmentBootstrapPath
            : settings.environmentBootstrapPath
        let bootstrap = "source \(ShellQuoting.quote(bootstrapPath))"

        let vtkRoot = URL(fileURLWithPath: casePath).appendingPathComponent("VTK", isDirectory: true)
        let localLogURL = URL(fileURLWithPath: casePath).appendingPathComponent("log.foamToVTK.surface")
        let startedAt = Date()
        await onProgress(L("foamToVTK · starting surface patches…"), 0.12)
        let command = Self.remoteSurfaceFoamToVTKCommand(bootstrap: bootstrap, remoteCase: remoteCase)

        // foamToVTK writes little console output while serialising. Poll the files
        // on the shared mount off the MainActor so the UI keeps moving and reports
        // concrete output rather than sitting indefinitely at 20%.
        let heartbeat = Task.detached(priority: .utility) {
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: heartbeatNanoseconds)
                guard !Task.isCancelled else { return }
                tick += 1
                let bytes = Self.surfaceVTKByteCount(in: vtkRoot)
                let elapsed = Date().timeIntervalSince(startedAt)
                let activity = bytes > 0 ? min(1, log10(Double(bytes) + 1) / 8) : 0
                let crawl = min(0.78, 0.14 + Double(tick) * 0.012)
                let fraction = max(crawl, 0.14 + activity * 0.64)
                let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                let elapsedText = ComputeProgressETA.formatDuration(elapsed)
                await onProgress(L("foamToVTK · surface patches \(size) · elapsed \(elapsedText)"), fraction)
            }
        }

        let result: ComputeExecResult
        do {
            result = try await compute.exec(command, workingDirectory: nil)
            heartbeat.cancel()
        } catch {
            heartbeat.cancel()
            throw error
        }
        guard result.succeeded else {
            let logTail = OpenFOAMMeshPipeline.readLogTail(at: localLogURL, maxBytes: 16_384)
            throw OpenFOAMSurfacePreviewError.exportFailed(
                OpenFOAMMeshPipeline.compactFailureOutput(logTail.isEmpty ? result.standardOutput : logTail)
            )
        }

        await onProgress(L("foamToVTK finished · loading surface…"), 0.9)
        guard let url = Self.findPreferredSurfaceVTK(in: casePath) else {
            throw OpenFOAMSurfacePreviewError.noSurfaceVTK
        }
        await onProgress(L("Surface VTK ready."), 1)
        return url
    }

    func loadSurfaceMesh(
        casePath: String,
        quantity: ResultsColorQuantity = .pressure,
        inletVelocity: Double = 30
    ) throws -> ResultsMeshData {
        try Self.readSurfaceMesh(casePath: casePath, quantity: quantity, inletVelocity: inletVelocity)
    }

    /// Pure file parsing (no compute backend), safe to run off the main actor.
    static func readSurfaceMesh(
        casePath: String,
        quantity: ResultsColorQuantity,
        inletVelocity: Double
    ) throws -> ResultsMeshData {
        guard let vtkURL = findPreferredSurfaceVTK(in: casePath) else {
            throw OpenFOAMSurfacePreviewError.noSurfaceVTK
        }
        let poly = VTKPolyData.merged([try VTKLegacyPolyDataReader().read(from: vtkURL)]
            + rotatingPartSurfaceVTKs(besides: vtkURL).compactMap { try? VTKLegacyPolyDataReader().read(from: $0) })
        return poly.meshData(
            preferredScalar: quantity,
            inletVelocityForCp: inletVelocity
        )
    }

    /// Rotating parts are wall patches of their own (`vehicle_rotorN`,
    /// written by foamToVTK as `VTK/vehicle_rotorN/vehicle_rotorN_<time>.vtk`);
    /// the surface view shows them with the body. Matched by the time suffix
    /// of the body file.
    static func rotatingPartSurfaceVTKs(besides body: URL) -> [URL] {
        let bodyPatch = body.deletingLastPathComponent().lastPathComponent
        let bodyName = body.deletingPathExtension().lastPathComponent
        // Without a stationary rest, a rotor is the body file itself.
        guard bodyPatch == "vehicle" || bodyPatch.hasPrefix("vehicle_rotor"), bodyName.hasPrefix(bodyPatch) else { return [] }
        let suffix = bodyName.dropFirst(bodyPatch.count)
        let root = body.deletingLastPathComponent().deletingLastPathComponent()
        guard let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        return folders
            .filter { $0.lastPathComponent.hasPrefix("vehicle_rotor") && $0.lastPathComponent != bodyPatch }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .map { $0.appendingPathComponent("\($0.lastPathComponent)\(suffix).vtk") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func remoteSurfaceFoamToVTKCommand(bootstrap: String, remoteCase: String) -> String {
        """
        \(bootstrap); \
        command -v foamToVTK >/dev/null 2>&1 || { echo 'foamToVTK not found'; exit 127; }; \
        cd \(ShellQuoting.quote(remoteCase)) || exit 1; \
        foamToVTK -latestTime -ascii -noInternal -fields '(p U wallShearStress)' -excludePatches '(xmin xmax ymin ymax zmin zmax inlet outlet atmosphere ground front back top bottom sides)' >log.foamToVTK.surface 2>&1; \
        status=$?; \
        echo "__KERNFIELD_EXIT__${status}"; \
        tail -n 20 log.foamToVTK.surface 2>/dev/null || true; \
        exit $status
        """
    }

    /// Volume export is intentionally separate: surface coloring must never pay
    /// the cost of serialising millions of internal cells. Binary by default;
    /// the small surface patches stay ASCII.
    static func remoteVolumeFoamToVTKCommand(bootstrap: String, remoteCase: String, ascii: Bool = false) -> String {
        """
        \(bootstrap); \
        command -v foamToVTK >/dev/null 2>&1 || { echo 'foamToVTK not found'; exit 127; }; \
        cd \(ShellQuoting.quote(remoteCase)) || exit 1; \
        foamToVTK -latestTime\(ascii ? " -ascii" : "") -fields '(p U wallShearStress)' >log.foamToVTK.volume 2>&1; \
        status=$?; \
        echo "__KERNFIELD_EXIT__${status}"; \
        tail -n 20 log.foamToVTK.volume 2>/dev/null || true; \
        exit $status
        """
    }

    /// Compatibility for callers/tests created before surface and volume export
    /// were separated. Surface preview is the safe default.
    static func remoteFoamToVTKCommand(bootstrap: String, remoteCase: String) -> String {
        remoteSurfaceFoamToVTKCommand(bootstrap: bootstrap, remoteCase: remoteCase)
    }

    static func findPreferredSurfaceVTK(in casePath: String) -> URL? {
        let vtkRoot = URL(fileURLWithPath: casePath).appendingPathComponent("VTK", isDirectory: true)
        guard FileManager.default.fileExists(atPath: vtkRoot.path) else { return nil }

        let enumerator = FileManager.default.enumerator(
            at: vtkRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        )

        var candidates: [(url: URL, score: Int, size: UInt64)] = []
        while let item = enumerator?.nextObject() as? URL {
            guard item.pathExtension.lowercased() == "vtk" else { continue }
            // Internal volume files live directly under VTK/. Patch files live
            // in VTK/<patch>/. Case names commonly contain underscores, so the
            // filename itself cannot distinguish the two.
            guard item.deletingLastPathComponent().standardizedFileURL != vtkRoot.standardizedFileURL else {
                continue
            }
            let name = item.deletingPathExtension().lastPathComponent.lowercased()

            var score = 0
            for (idx, hint) in preferredPatchHints.enumerated() {
                if name.contains(hint.lowercased()) {
                    score += 100 - idx
                }
            }
            // Prefer non-boundary far-field patches less
            if name.contains("inlet") || name.contains("outlet") || name.contains("atmosphere")
                || name.contains("ground") || name.contains("front") || name.contains("back")
                || name.contains("top") || name.contains("bottom") || name.contains("sides") {
                score -= 50
            }
            if score <= 0 { score = 1 }

            let size = (try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt64.init) ?? 0
            candidates.append((item, score, size))
        }

        return candidates
            .sorted {
                if $0.score != $1.score { return $0.score > $1.score }
                return $0.size > $1.size
            }
            .first?
            .url
    }

    nonisolated static func surfaceVTKByteCount(in vtkRoot: URL) -> UInt64 {
        guard let enumerator = FileManager.default.enumerator(
            at: vtkRoot,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else { return 0 }

        var total: UInt64 = 0
        while let item = enumerator.nextObject() as? URL {
            guard item.pathExtension.lowercased() == "vtk",
                  item.deletingLastPathComponent().standardizedFileURL != vtkRoot.standardizedFileURL else { continue }
            total += UInt64((try? item.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }
}
