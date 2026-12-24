//
//  CalculiXMeshPipeline.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

struct CalculiXMeshPipeline {
    var compute: any ComputeBackend
    var settings: ComputeSettings
    var heartbeatNanoseconds: UInt64 = 2_000_000_000

    struct StepResult: Sendable {
        var label: String
        var output: String
        var logPath: String
    }

    func run(
        casePath: String,
        elementSizeMillimetres: Double? = nil,
        allowsStraightEdges: Bool = true,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws -> StepResult {
        let logFileName = "log.gmsh"
        let statusFileName = "status.gmsh"
        let localLogURL = URL(fileURLWithPath: casePath).appendingPathComponent(logFileName)
        let localStatusURL = URL(fileURLWithPath: casePath).appendingPathComponent(statusFileName)
        let meshOutput = CalculiXVoxelMesher.meshFileName
        let mshURL = URL(fileURLWithPath: casePath).appendingPathComponent(meshOutput)

        // Dense print STLs: volume mesh already written at case create — fully local, no Multipass.
        if Self.prefersPrebuiltVoxelMesh(casePath: casePath),
           FileManager.default.fileExists(atPath: mshURL.path) {
            await onProgress(L("Using local voxel mesh (skipping gmsh)…"), 0.15)
            await onProgress(L("Voxel mesh ready."), 0.28)
            return StepResult(
                label: "voxel",
                output: "meshSource=voxel path=\(mshURL.lastPathComponent)",
                logPath: localLogURL.path
            )
        }

        if Self.isPendingVoxelMesh(casePath: casePath) {
            await onProgress(L("Building local voxel mesh…"), 0.1)
            let result = try await Task.detached(priority: .userInitiated) {
                try Self.buildPendingVoxelMesh(casePath: casePath, requestedCellSizeMillimetres: elementSizeMillimetres)
            }.value
            await onProgress(L("Voxel mesh ready."), 1)
            return StepResult(label: "voxel", output: "meshSource=voxel cells=\(result)", logPath: localLogURL.path)
        }

        guard let mapping = compute.pathMapping ?? settings.pathMapping else {
            throw ComputeBackendError.notReady(L("Mac/remote mount paths are not configured."))
        }
        guard let remoteCase = mapping.remotePath(forMacPath: casePath)
                ?? mapping.remotePath(forMacPath: casePath.hasSuffix("/") ? String(casePath.dropLast()) : casePath + "/") else {
            throw ComputeBackendError.notReady(L("Case is not under the configured Mac mount path (\(mapping.macRoot))."))
        }

        await onProgress(L("Starting gmsh…"), 0.05)

        func mesh(script: String, note: String?) async throws -> (result: ComputeExecResult, output: String) {
            let remoteCommand = Self.remoteGmshCommand(
                remoteCase: remoteCase,
                geoFileName: script,
                meshFileName: meshOutput,
                logFileName: logFileName,
                statusFileName: statusFileName,
                timeoutSeconds: GmshTetMesh.timeoutSeconds
            )
            let heartbeat = Task {
                let startedAt = Date()
                var shown = 0.1
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: heartbeatNanoseconds)
                    guard !Task.isCancelled else { return }
                    let step = OpenFOAMMeshPipeline.lastNonEmptyLine(at: localStatusURL).flatMap(Self.gmshProgress)
                    // Gmsh restarts its percentages in every phase; the bar only moves forward.
                    shown = max(shown, step?.fraction ?? 0)
                    let seconds = Int(Date().timeIntervalSince(startedAt))
                    let text = L("\(step?.text ?? L("Gmsh is meshing the part")) · \(seconds) s")
                    await onProgress(note.map { "\($0) \(text)" } ?? text, shown)
                }
            }

            let result: ComputeExecResult
            do {
                result = try await compute.exec(remoteCommand, workingDirectory: nil)
            } catch {
                heartbeat.cancel()
                throw error
            }
            heartbeat.cancel()

            let logTail = OpenFOAMMeshPipeline.readLogTail(at: localLogURL, maxBytes: 16_384)
            let combined = [result.standardOutput, logTail]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
                .split(separator: "\n").filter { !$0.hasPrefix("Info ") }.joined(separator: "\n")
            return (result, combined)
        }

        var (result, combined) = try await mesh(script: CalculiXCaseBuilder.meshScriptFileName, note: nil)
        if !result.succeeded, GmshTetMesh.reportsInvertedElements(combined) {
            guard allowsStraightEdges else {
                throw ComputeBackendError.executionFailed(
                    L("Some curved tetrahedra are turned inside out, so stresses there would be wrong. The surface has very small or narrow faces there. Straight element edges would avoid it, but are too inaccurate for press fits. Remove or merge those faces in the CAD, or change the element size.\nLog: \(localLogURL.path)")
                )
            }
            // Curving an extremely flat tetrahedron onto a rounding can turn it
            // inside out. Straight edges cannot; the nodes stay second order.
            let folder = URL(fileURLWithPath: casePath)
            let script = try String(contentsOf: folder.appendingPathComponent(CalculiXCaseBuilder.meshScriptFileName), encoding: .utf8)
            let straightURL = folder.appendingPathComponent(GmshTetMesh.straightScriptFileName)
            try GmshTetMesh.straightEdged(script).write(to: straightURL, atomically: true, encoding: .utf8)
            do {
                (result, combined) = try await mesh(script: GmshTetMesh.straightScriptFileName, note: L("Second attempt with straight element edges:"))
            } catch {
                try? FileManager.default.removeItem(at: straightURL)
                throw error
            }
            if !result.succeeded { try? FileManager.default.removeItem(at: straightURL) }
        }

        guard result.succeeded else {
            throw ComputeBackendError.executionFailed(
                L("gmsh failed.\nLog: \(localLogURL.path)\n\(OpenFOAMMeshPipeline.compactFailureOutput(combined))")
            )
        }

        guard FileManager.default.fileExists(atPath: mshURL.path) else {
            throw ComputeBackendError.executionFailed(
                L("gmsh finished but \(meshOutput) was not found under \(casePath).")
            )
        }

        await onProgress(L("gmsh finished."), 1)
        return StepResult(
            label: "gmsh",
            output: OpenFOAMMeshPipeline.compactFailureOutput(combined),
            logPath: localLogURL.path
        )
    }

    /// Switches an existing case between the voxel grid and tetrahedra and
    /// writes the current Gmsh script. Works on the case folder only.
    static func prepareMeshMethod(casePath: String, settings: FEMAnalysisSettings, stlMesh: STLMesh?,
                                  source: FEMTetGeometrySource?, usesSizeField: Bool) throws {
        let folder = URL(fileURLWithPath: casePath)
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(GmshTetMesh.straightScriptFileName))
        if settings.meshMethod == .voxel, prefersPrebuiltVoxelMesh(casePath: casePath) || isPendingVoxelMesh(casePath: casePath) { return }
        let manifestURL = folder.appendingPathComponent(CalculiXCaseBuilder.manifestFileName)
        var manifest = try decodeManifest(Data(contentsOf: manifestURL))
        let previous = manifest.meshSource
        manifest.elementOrder = settings.elementOrder == .second ? 2 : 1
        if settings.meshMethod == .voxel {
            // A mesh left behind by Gmsh is no voxel mesh.
            if previous == "tetrahedral" { manifest.meshSource = "pendingVoxel" }
        } else {
            manifest.meshSource = "tetrahedral"
            let stepURL = folder.appendingPathComponent(GmshTetMesh.stepFileName)
            if let source, !FileManager.default.fileExists(atPath: stepURL.path) {
                try FileManager.default.copyItem(at: URL(fileURLWithPath: source.stepPath), to: stepURL)
            }
            if settings.contact.isEnabled, source == nil {
                throw ComputeBackendError.executionFailed(L("Contact between parts needs a STEP assembly; an STL holds no separate solids."))
            }
            var input = GmshTetMesh.Input(stepUnitScale: source?.unitScale, elementSizeMillimetres: settings.elementSizeMillimetres,
                                          elementOrder: settings.elementOrder, settings: settings.tetMesh)
            input.keepsBodiesSeparate = settings.contact.isEnabled
            input.usesSizeField = usesSizeField
            input.hasPressFit = settings.contact.isEnabled && settings.contact.pairs.contains { $0.interferenceMillimetres > 0 }
            if let stlMesh { input.refinementPoints = settings.tetMesh.refinements.map { GmshTetMesh.samplePoints($0, stlMesh: stlMesh) } }
            try GmshTetMesh.script(input).write(to: folder.appendingPathComponent(CalculiXCaseBuilder.meshScriptFileName), atomically: true, encoding: .utf8)
            // Parts and results of the previous mesh no longer apply.
            for name in [CalculiXVoxelMesher.meshFileName, CalculiXVoxelMesher.printLevelsFileName, FEMMeshAssembly.fileName] {
                try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
    }

    /// True when case create wrote a local voxel volume mesh (dense STLs).
    static func prefersPrebuiltVoxelMesh(casePath: String) -> Bool {
        let manifestURL = URL(fileURLWithPath: casePath)
            .appendingPathComponent(CalculiXCaseBuilder.manifestFileName)
        guard let data = try? Data(contentsOf: manifestURL) else { return false }
        // Prefer a light string check so date decoding quirks never skip the voxel path.
        if let text = String(data: data, encoding: .utf8),
           text.contains("\"meshSource\"") && text.contains("\"voxel\"") {
            return true
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let manifest = try? decoder.decode(CalculiXCaseManifest.self, from: data) else {
            return false
        }
        return manifest.meshSource == "voxel"
    }

    static func isPendingVoxelMesh(casePath: String) -> Bool {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(CalculiXCaseBuilder.manifestFileName)
        guard let data = try? Data(contentsOf: url),
              let manifest = try? decodeManifest(data) else { return false }
        return manifest.meshSource == "pendingVoxel"
    }

    /// The project STL is the selection projection; the volume mesh is only
    /// produced after boundary conditions and element size have been chosen.
    static func buildPendingVoxelMesh(casePath: String, requestedCellSizeMillimetres: Double? = nil) throws -> Int {
        let caseURL = URL(fileURLWithPath: casePath)
        let manifestURL = caseURL.appendingPathComponent(CalculiXCaseBuilder.manifestFileName)
        var manifest = try decodeManifest(Data(contentsOf: manifestURL))
        guard manifest.meshSource == "pendingVoxel" else {
            throw ComputeBackendError.executionFailed("FEM case is not awaiting a voxel mesh.")
        }
        let stlURL = caseURL.appendingPathComponent(CalculiXCaseBuilder.geometryFileName)
        let target = max(requestedCellSizeMillimetres ?? manifest.elementSizeMillimetres, STLMeshPrep.minCellMillimetres)
        guard target.isFinite else {
            throw ComputeBackendError.executionFailed("FEM mesh size must be finite.")
        }
        let solid: VoxelSolid
        let stored = VoxelSolidStore.loadIfPresent(nextToSTL: stlURL)
        if let stored, stored.validPrintData != nil {
            // The print file knows no finer detail than its own cells.
            solid = stored.coarsenedPrint(cellMillimetres: target)
        } else if let stored,
           stored.solidCellCount > 0, stored.effectiveCellMillimetres <= target * 1.05 {
            solid = stored
        } else {
            let mesh = try STLAnalyzer().parseSTL(at: stlURL.path)
            let healed = STLMeshPrep.stripDegenerateTriangles(mesh)
            guard healed.triangleCount > 0 else { throw STLMeshPrepError.emptyAfterHeal }
            solid = try STLMeshPrep.voxelize(mesh: healed, cellSizeMillimetres: target,
                                             maxCellsPerAxis: STLMeshPrep.femMaxCellsPerAxis,
                                             maxGridCells: STLMeshPrep.femMaxGridCells)
            _ = try? VoxelSolidStore.write(solid, nextToSTL: stlURL)
        }
        let meshURL = caseURL.appendingPathComponent(CalculiXVoxelMesher.meshFileName)
        try CalculiXVoxelMesher.writeMSH2(solid: solid, to: meshURL)
        manifest.meshSource = "voxel"
        manifest.elementSizeMillimetres = target
        manifest.effectiveVoxelCellMillimetres = solid.effectiveCellMillimetres
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(manifest).write(to: manifestURL, options: .atomic)
        return solid.solidCellCount
    }

    private static func decodeManifest(_ data: Data) throws -> CalculiXCaseManifest {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(CalculiXCaseManifest.self, from: data)
    }

    /// Plain step and overall progress for one line of the Gmsh log.
    static func gmshProgress(_ line: String) -> (text: String, fraction: Double)? {
        var percent = 0.0
        if let open = line.firstIndex(of: "["), let close = line[open...].firstIndex(of: "%") {
            percent = (Double(line[line.index(after: open)..<close].trimmingCharacters(in: .whitespaces)) ?? 0) / 100
        }
        let secondOrder = line.contains(" order 2")
        if secondOrder { return (L("Making second-order elements"), 0.75 + 0.1 * percent) }
        if line.contains("Meshing curve") || line.contains("Meshing 1D") { return (L("Meshing edges"), 0.1 + 0.05 * percent) }
        if line.contains("Meshing surface") || line.contains("Meshing 2D") { return (L("Meshing surfaces"), 0.15 + 0.2 * percent) }
        if line.contains("nodes created") {
            let words = line.split(separator: " ")
            if let index = words.firstIndex(of: "nodes"), index > 0, let nodes = Int(words[index - 1]) {
                // The final node count is unknown: approach the end of the phase.
                let share = Double(nodes) / (Double(nodes) + 100_000)
                return (L("Filling the volume · \(nodes.formatted()) nodes"), 0.4 + 0.3 * share)
            }
        }
        if line.contains("Meshing 3D") || line.contains("3D Meshing") || line.contains("etrahedriz") { return (L("Filling the volume"), 0.4) }
        if line.contains("high-order") || line.contains("patch") { return (L("Improving mesh quality"), 0.87) }
        if line.contains("ptimiz") { return (L("Improving mesh quality"), 0.7) }
        if line.contains("Writing") { return (L("Writing mesh"), 0.92) }
        return nil
    }

    /// Shell used inside the VM. Full gmsh log stays on local /tmp (sshfs is too slow);
    /// a tiny status file on the mount keeps the UI alive; log is copied when finished.
    static func remoteGmshCommand(
        remoteCase: String,
        geoFileName: String,
        meshFileName: String,
        logFileName: String,
        statusFileName: String = "status.gmsh",
        timeoutSeconds: Int? = nil
    ) -> String {
        let limit = timeoutSeconds.map { "timeout \($0) " } ?? ""
        return
        """
        command -v gmsh >/dev/null 2>&1 || { echo 'gmsh not found — install gmsh on the kernfield VM'; exit 127; }; \
        cd \(ShellQuoting.quote(remoteCase)) || exit 1; \
        rm -f \(ShellQuoting.quote(meshFileName)) \(ShellQuoting.quote(logFileName)) \(ShellQuoting.quote(statusFileName)); \
        _kf_log="/tmp/kernfield-gmsh-$$.log"; \
        _kf_ec="/tmp/kernfield-gmsh-$$.ec"; \
        rm -f "$_kf_log" "$_kf_ec"; \
        ( \(limit)stdbuf -oL -eL gmsh -nt 0 -v 4 -3 \(ShellQuoting.quote(geoFileName)) -o \(ShellQuoting.quote(meshFileName)) -format msh2 >"$_kf_log" 2>&1; echo $? >"$_kf_ec" ) & \
        _kf_pid=$!; \
        echo "gmsh started (pid $_kf_pid)" >\(ShellQuoting.quote(statusFileName)); \
        while kill -0 $_kf_pid 2>/dev/null; do \
          tail -n 1 "$_kf_log" 2>/dev/null >\(ShellQuoting.quote(statusFileName)) || true; \
          sleep 2; \
        done; \
        wait $_kf_pid 2>/dev/null || true; \
        ec=$(cat "$_kf_ec" 2>/dev/null || echo 1); \
        cp "$_kf_log" \(ShellQuoting.quote(logFileName)) 2>/dev/null || true; \
        rm -f "$_kf_log" "$_kf_ec"; \
        echo "__KERNFIELD_EXIT__${ec}"; \
        echo "__KERNFIELD_LOG__\(logFileName)"; \
        tail -n 30 \(ShellQuoting.quote(logFileName)) 2>/dev/null || true; \
        exit $ec
        """
    }
}
