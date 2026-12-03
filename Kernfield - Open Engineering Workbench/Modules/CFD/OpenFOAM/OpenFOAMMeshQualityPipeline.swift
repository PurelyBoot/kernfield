//
//  OpenFOAMMeshQualityPipeline.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Finds the cells most likely to make a solve diverge and shows them on the
/// body before the solver runs.
///
/// checkMesh only fails a mesh for extreme cells; Test-17 V3 passed it ("Mesh
/// OK") and still diverged at step 13 from squeezed boundary-layer cells. The
/// thresholds here are therefore stricter than checkMesh's own.
///
/// Pipeline (all at time 0, nothing in the solve changes):
/// checkMesh -writeFields → topoSet (one cellSet per criterion, merged, then
/// turned into the faces of those cells) → foamToVTK of that faceSet and of
/// the body patch.
struct OpenFOAMMeshQualityPipeline {
    var compute: any ComputeBackend
    var settings: ComputeSettings

    struct Criterion: Equatable, Sendable {
        let setName: String
        let field: String
        let min: Double
        let max: Double
        let title: String
    }

    static let criteria: [Criterion] = [
        Criterion(setName: "kfSkew", field: "skewness", min: 2, max: 1e30, title: L("Skewness > 2")),
        Criterion(setName: "kfNonOrtho", field: "nonOrthoAngle", min: 60, max: 180, title: L("Non-orthogonality > 60°")),
        Criterion(setName: "kfAspect", field: "aspectRatio", min: 200, max: 1e30, title: L("Aspect ratio > 200 (squeezed layers)")),
        Criterion(setName: "kfVolumeJump", field: "cellVolumeRatio", min: 0, max: 0.02, title: L("Volume jump to a neighbour > 50×")),
    ]

    static let badCellSet = "kfBadCells"
    static let badFaceSet = "kfBadFaces"
    static let dictPath = "system/topoSetDict.kernfieldQuality"
    static let logFileName = "log.kernfieldMeshQuality"
    static let outputDirectory = "postProcessing/meshQualityKernfield"

    struct Report: Equatable, Sendable {
        /// Cell count per criterion, in `criteria` order.
        var counts: [Int]
        var totalBadCells: Int

        var isClean: Bool { totalBadCells == 0 }

        var summary: String {
            if isClean { return L("No problem cells found.") }
            let parts = zip(OpenFOAMMeshQualityPipeline.criteria, counts)
                .filter { $0.1 > 0 }
                .map { "\($0.0.title): \($0.1)" }
            return L("\(totalBadCells) problem cells (\(parts.joined(separator: "; "))). They are marked red on the body.")
        }
    }

    static func topoSetDictText() -> String {
        func select(_ name: String, _ action: String, _ criterion: Criterion) -> String {
            "{ name \(name); type cellSet; action \(action); source fieldToCell; field \(criterion.field); "
                + "min \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(criterion.min)); "
                + "max \(OpenFOAMNumberFormatting.formatOpenFOAMNumber(criterion.max)); }"
        }
        // One set per criterion for the counts, and the union built the same way.
        var actions = criteria.map { select($0.setName, "new", $0) }
        actions += criteria.enumerated().map { select(badCellSet, $0.offset == 0 ? "new" : "add", $0.element) }
        actions.append("{ name \(badFaceSet); type faceSet; action new; source cellToFace; set \(badCellSet); option all; }")
        return "FoamFile { version 2.0; format ascii; class dictionary; object topoSetDict; } actions ( "
            + actions.joined(separator: " ") + " );"
    }

    /// The quality fields are written into 0/ and removed again afterwards, so
    /// the solver never sees them. Both VTK files are moved out of VTK/, where
    /// the surface preview would otherwise pick up the field-less body.
    static func remoteCommand(bootstrap: String, remoteCase: String) -> String {
        let fields = criteria.map(\.field)
        let log = logFileName
        return """
        \(bootstrap); \
        command -v checkMesh >/dev/null 2>&1 || { echo 'checkMesh not found'; exit 127; }; \
        cd \(ShellQuoting.quote(remoteCase)) || exit 1; \
        rm -rf \(outputDirectory) VTK/\(badFaceSet); mkdir -p \(outputDirectory); \
        printf '%s\\n' \(ShellQuoting.quote(topoSetDictText())) >\(dictPath); \
        checkMesh -time 0 -writeFields '(\(fields.joined(separator: " ")))' >\(log) 2>&1 \
          && topoSet -time 0 -noFunctionObjects -dict \(dictPath) >>\(log) 2>&1 \
          && foamToVTK -time 0 -noFunctionObjects -faceSet \(badFaceSet) -fields '()' >>\(log) 2>&1; \
        status=$?; \
        ex=$(sed -n 's/^    \\([A-Za-z_][^ ]*\\)$/\\1/p' constant/polyMesh/boundary 2>/dev/null | grep -vx vehicle | tr '\\n' ' '); \
        foamToVTK -time 0 -noFunctionObjects -noInternal -fields '()' -excludePatches "($ex)" >>\(log) 2>&1 || true; \
        rm -f \(fields.map { "0/\($0)" }.joined(separator: " ")); \
        f=$(find VTK/\(badFaceSet) -name '*.vtk' 2>/dev/null | sort | tail -n 1); \
        [ -n "$f" ] && mv "$f" \(outputDirectory)/badFaces.vtk; \
        b=$(find VTK/vehicle -name 'vehicle_0.vtk' 2>/dev/null | head -n 1); \
        [ -n "$b" ] && mv "$b" \(outputDirectory)/body.vtk; \
        rm -rf VTK/\(badFaceSet); \
        echo "__KERNFIELD_EXIT__${status}"; \
        tail -n 20 \(log) 2>/dev/null || true; \
        exit $status
        """
    }

    /// topoSet prints "cellSet <name> now size <n>" after every action.
    nonisolated static func report(fromLog text: String) -> Report? {
        guard let regex = try? NSRegularExpression(pattern: #"cellSet\s+(\w+)\s+now size\s+(\d+)"#) else { return nil }
        let ns = text as NSString
        var sizes: [String: Int] = [:]
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            sizes[ns.substring(with: match.range(at: 1))] = Int(ns.substring(with: match.range(at: 2)))
        }
        guard let total = sizes[badCellSet] else { return nil }
        return Report(counts: criteria.map { sizes[$0.setName] ?? 0 }, totalBadCells: total)
    }

    /// Body as a translucent clay shell with the problem faces as a red overlay.
    nonisolated static func readPreview(casePath: String) -> ResultsMeshData? {
        let root = URL(fileURLWithPath: casePath).appendingPathComponent(outputDirectory, isDirectory: true)
        let reader = VTKLegacyPolyDataReader()
        let label = L("Problem cells")
        var body = (try? reader.read(from: root.appendingPathComponent("body.vtk")))
            .map { $0.meshData(preferredScalar: .pressure) } ?? .empty(label: label)
        body.claySurface = true
        body.shellOpacity = 0.35
        guard var bad = try? reader.read(from: root.appendingPathComponent("badFaces.vtk")).meshData(preferredScalar: .pressure) else {
            return body.vertices.isEmpty ? nil : body
        }
        bad.scalars = Array(repeating: 1, count: bad.vertices.count)
        bad.minScalar = 0
        bad.maxScalar = 1
        bad.scalarLabel = label
        bad.scalarUnit = ""
        if body.vertices.isEmpty { return bad }
        body.overlayMeshes = [bad]
        return body
    }

    func run(
        casePath: String,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws -> Report? {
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
        await onProgress(L("Checking cell quality (checkMesh, topoSet)…"), 0.2)
        let result = try await compute.exec(
            Self.remoteCommand(bootstrap: "source \(ShellQuoting.quote(bootstrapPath))", remoteCase: remoteCase),
            workingDirectory: nil
        )
        let logURL = URL(fileURLWithPath: casePath).appendingPathComponent(Self.logFileName)
        let log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? result.standardOutput
        guard result.succeeded else {
            throw ComputeBackendError.executionFailed(
                L("Mesh quality check failed.") + "\n" + OpenFOAMMeshPipeline.compactFailureOutput(log)
            )
        }
        await onProgress(L("Mesh quality ready."), 1)
        return Self.report(fromLog: log)
    }
}
