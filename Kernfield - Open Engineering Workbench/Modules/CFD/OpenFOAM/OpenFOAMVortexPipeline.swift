//
//  OpenFOAMVortexPipeline.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum OpenFOAMVortexError: LocalizedError, Equatable {
    case noVortexSurface
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .noVortexSurface:
            return L("No vortices found at this threshold. Choose “Fine” to show weaker vortices.")
        case .exportFailed(let detail):
            return detail
        }
    }
}

/// How strong a swirl must be to get a vortex surface. Scaled with the
/// freestream: Q is compared with (U∞ / L)², so the same level fits a model
/// car and a full-size wing.
enum CFDVortexThreshold: String, CaseIterable, Identifiable, Sendable {
    case fine
    case medium
    case coarse

    var id: String { rawValue }

    var title: String {
        switch self {
        case .fine: return L("Fine")
        case .medium: return L("Medium")
        case .coarse: return L("Coarse")
        }
    }

    var factor: Double {
        switch self {
        case .fine: return 5
        case .medium: return 25
        case .coarse: return 100
        }
    }
}

/// Vortex view: OpenFOAM computes the Q-criterion (where rotation outweighs
/// strain) and wraps an iso-surface around those regions, carrying |U| so the
/// app can color the vortex tubes by speed.
struct OpenFOAMVortexPipeline {
    var compute: any ComputeBackend
    var settings: ComputeSettings

    static let outputDirectory = "postProcessing/vortexKernfield"
    /// Function objects that write vortex frames during a transient solve.
    static let frameQFunctionName = "kernfieldVortexQ"
    static let frameFunctionName = "kernfieldVortexFrames"

    struct Frame: Equatable, Sendable {
        let time: Double
        let url: URL
    }

    /// Vortex frames written during the solve, oldest first. Frames whose
    /// iso-surface is empty (still air at the start) are kept so the video
    /// shows the build-up from nothing.
    static func frames(casePath: String) -> [Frame] {
        let root = URL(fileURLWithPath: casePath)
            .appendingPathComponent("postProcessing", isDirectory: true)
            .appendingPathComponent(frameFunctionName, isDirectory: true)
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { return [] }
        return entries.compactMap { folder -> Frame? in
            guard let time = Double(folder.lastPathComponent) else { return nil }
            let url = folder.appendingPathComponent("vortex.vtk")
            return FileManager.default.fileExists(atPath: url.path) ? Frame(time: time, url: url) : nil
        }
        .sorted { $0.time < $1.time }
    }

    /// Reads one frame; an empty iso-surface gives an empty mesh, not an error.
    static func readFrame(_ frame: Frame) -> ResultsMeshData {
        guard let poly = try? VTKLegacyPolyDataReader().read(from: frame.url) else {
            return .empty(label: ResultsColorQuantity.velocityMagnitude.title, unit: ResultsColorQuantity.velocityMagnitude.unit)
        }
        return poly.meshData(preferredScalar: .velocityMagnitude)
    }
    static let outputFileName = "vortex.vtk"

    static func vortexVTKURL(casePath: String) -> URL {
        URL(fileURLWithPath: casePath)
            .appendingPathComponent(outputDirectory, isDirectory: true)
            .appendingPathComponent(outputFileName)
    }

    /// The boundary layer has high Q along every wall, so a plain iso-surface
    /// wraps the body in a thick skin that hides the real vortices. Iso-surfaces
    /// are therefore cut to this cell zone: every cell farther than
    /// `wallMaskDistance` from the body patches (built by topoSet).
    static let wallMaskZoneName = "kernfieldVortexZone"
    static let wallMaskSetName = "kernfieldVortexNearWall"
    static let wallMaskDictPath = "system/topoSetDict.kernfieldVortex"
    /// On the Test-16 wing (chord 0.285 m) 5 % of the chord removes the skin
    /// while the tip vortices and the shear layers above and below the wing stay.
    static let wallMaskLengthFraction = 0.05

    /// Function object dictionary for the latest-time vortex surface.
    static let latestFunctionName = "kernfieldVortexLatest"
    static let latestDictPath = "system/kernfieldVortexDict"

    static func wallMaskDistance(characteristicLengthMetres: Double) -> Double {
        wallMaskLengthFraction * max(characteristicLengthMetres, 1e-3)
    }

    /// One line, so it can also be written by a shell command. The near-wall set
    /// is only a stepping stone and is removed again (it would hold ~all cells).
    static func wallMaskTopoSetDictText(distance: Double) -> String {
        let value = OpenFOAMNumberFormatting.formatOpenFOAMNumber(distance)
        return "FoamFile { version 2.0; format ascii; class dictionary; object topoSetDict; } "
            + "actions ( "
            + "{ name \(wallMaskSetName); type cellSet; action new; source patchDistanceToCell; patches (\"vehicle.*\"); distance \(value); } "
            + "{ name \(wallMaskSetName); type cellSet; action invert; } "
            + "{ name \(wallMaskZoneName); type cellZoneSet; action new; source setToCellZone; set \(wallMaskSetName); } "
            + "{ name \(wallMaskSetName); type cellSet; action remove; } "
            + ");"
    }

    /// Builds the far-from-wall zone. Never fatal: without the zone OpenFOAM
    /// only warns and iso-surfaces the whole mesh (skin included).
    static func wallMaskSetupCommand(logPath: String) -> String {
        "{ topoSet -noFunctionObjects -dict \(wallMaskDictPath) >\(logPath) 2>&1 "
            + "|| echo 'Kernfield: vortex wall mask skipped' >>\(logPath); }"
    }

    static func latestFunctionsDictText(isoValue: Double) -> String {
        let value = OpenFOAMNumberFormatting.formatOpenFOAMNumber(isoValue)
        return "FoamFile { version 2.0; format ascii; class dictionary; object kernfieldVortexDict; } "
            + "\(latestFunctionName) { type surfaces; libs (\"libsampling.so\"); surfaceFormat vtk; "
            + "interpolationScheme cellPoint; fields (U); "
            + "surfaces { vortex { type isoSurface; isoField Q; isoValue \(value); interpolate true; zone \(wallMaskZoneName); } } }"
    }

    static func isoValue(
        threshold: CFDVortexThreshold,
        inletVelocity: Double,
        characteristicLengthMetres: Double
    ) -> Double {
        let rate = max(inletVelocity, 0.01) / max(characteristicLengthMetres, 1e-4)
        return threshold.factor * rate * rate
    }

    func prepareVortexSurface(
        casePath: String,
        isoValue: Double,
        wallMaskDistance: Double,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws -> URL {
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
        let command = Self.remoteVortexCommand(
            bootstrap: "source \(ShellQuoting.quote(bootstrapPath))",
            remoteCase: remoteCase,
            isoValue: isoValue,
            wallMaskDistance: wallMaskDistance
        )

        await onProgress(L("Computing Q-criterion and vortex surface…"), 0.2)
        let result = try await compute.exec(command, workingDirectory: nil)
        guard result.succeeded else {
            let logURL = URL(fileURLWithPath: casePath).appendingPathComponent("log.vortex")
            let logTail = OpenFOAMMeshPipeline.readLogTail(at: logURL, maxBytes: 16_384)
            throw OpenFOAMVortexError.exportFailed(
                OpenFOAMMeshPipeline.compactFailureOutput(logTail.isEmpty ? result.standardOutput : logTail)
            )
        }

        let url = Self.vortexVTKURL(casePath: casePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw OpenFOAMVortexError.noVortexSurface
        }
        await onProgress(L("Vortex surface ready."), 1)
        return url
    }

    /// Q is written into the latest time folder, the cells near the body are
    /// masked out (see `wallMaskZoneName`), then Q is iso-surfaced. The surface
    /// lands in a folder named after the time, so it is moved to a fixed path
    /// the app can find again.
    static func remoteVortexCommand(
        bootstrap: String,
        remoteCase: String,
        isoValue: Double,
        wallMaskDistance: Double
    ) -> String {
        let latestOutput = "postProcessing/\(latestFunctionName)"
        return """
        \(bootstrap); \
        command -v foamPostProcess >/dev/null 2>&1 || { echo 'foamPostProcess not found'; exit 127; }; \
        cd \(ShellQuoting.quote(remoteCase)) || exit 1; \
        rm -rf postProcessing/isoSurface\\(* \(latestOutput) \(outputDirectory); \
        printf '%s\\n' \(ShellQuoting.quote(wallMaskTopoSetDictText(distance: wallMaskDistance))) >\(wallMaskDictPath); \
        printf '%s\\n' \(ShellQuoting.quote(latestFunctionsDictText(isoValue: isoValue))) >\(latestDictPath); \
        foamPostProcess -latestTime -func Q >log.vortex 2>&1 \
          && \(wallMaskSetupCommand(logPath: "log.vortexMask")) \
          && foamPostProcess -latestTime -dict \(latestDictPath) >>log.vortex 2>&1; \
        status=$?; \
        if [ "$status" -eq 0 ]; then \
          f=$(find \(latestOutput) -name '*.vtk' 2>/dev/null | sort | tail -n 1); \
          if [ -n "$f" ] && grep -q '^POLYGONS [1-9]' "$f"; then \
            mkdir -p \(outputDirectory) && mv "$f" \(outputDirectory)/\(outputFileName); \
          fi; \
          rm -rf \(latestOutput); \
        fi; \
        echo "__KERNFIELD_EXIT__${status}"; \
        tail -n 20 log.vortex 2>/dev/null || true; \
        exit $status
        """
    }

    /// Pure file parsing (no compute backend), safe to run off the main actor.
    static func readVortexMesh(casePath: String) throws -> ResultsMeshData {
        let url = vortexVTKURL(casePath: casePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw OpenFOAMVortexError.noVortexSurface
        }
        do {
            let poly = try VTKLegacyPolyDataReader().read(from: url)
            return poly.meshData(preferredScalar: .velocityMagnitude)
        } catch VTKLegacyReaderError.noCells, VTKLegacyReaderError.noPoints {
            throw OpenFOAMVortexError.noVortexSurface
        }
    }
}
