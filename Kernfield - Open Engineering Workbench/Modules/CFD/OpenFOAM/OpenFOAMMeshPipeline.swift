//
//  OpenFOAMMeshPipeline.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

struct OpenFOAMMeshPipeline {
    var compute: any ComputeBackend
    var settings: ComputeSettings

    /// How often to refresh UI while a long mesh step runs.
    var heartbeatNanoseconds: UInt64 = 1_000_000_000

    struct StepResult: Sendable {
        var label: String
        var output: String
        var logPath: String
    }

    func run(
        casePath: String,
        onProgress: @escaping @Sendable (String, Double) -> Void
    ) async throws -> [StepResult] {
        if FileManager.default.fileExists(
            atPath: URL(fileURLWithPath: casePath).appendingPathComponent(CaseBuilder.stepSourceFileName).path
        ) {
            onProgress(L("Tessellating STEP master for CFD mesh…"), 0.01)
            _ = try await Task.detached(priority: .userInitiated) {
                try CaseBuilder().prepareSTEPGeometryForMesh(casePath: casePath)
            }.value
        }
        // Live backend mapping wins over possibly stale Settings (case-sensitive Linux paths).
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

        // Weights reflect typical wall time (snappy dominates with layers + high levels).
        let isBlockMeshOnly = FileManager.default.fileExists(
            atPath: URL(fileURLWithPath: casePath).appendingPathComponent(".kernfield-blockmesh-only").path
        )
        let steps: [(label: String, command: String, weight: Double)] = isBlockMeshOnly ? [
            ("blockMesh", "blockMesh", 0.8),
            ("checkMesh", "checkMesh", 0.2)
        ] : [
            ("blockMesh", "blockMesh", 0.06),
            ("surfaceFeatures", "surfaceFeatures", 0.06),
            ("snappyHexMesh", "snappyHexMesh -overwrite", 0.78),
            (Self.cleanupStepLabel, Self.meshCleanupCommand, 0.04),
            ("checkMesh", "checkMesh", 0.06)
        ]
        let weightSum = steps.reduce(0.0) { $0 + $1.weight }
        let pipelineStarted = Date()

        var results: [StepResult] = []
        var completedWeight = 0.0
        for step in steps {
            let tool = step.label
            let stepStartedAt = Date()
            let logFileName = "log.\(tool)"
            let localLogURL = URL(fileURLWithPath: casePath).appendingPathComponent(logFileName)
            let stepWeight = step.weight / weightSum
            let stepStart = completedWeight
            let stepEnd = completedWeight + stepWeight

            // Also report via local helper so early failures still update bus consumers.
            func report(intra: Double, hint: String) {
                let clampedIntra = min(0.98, max(0.01, intra))
                let fraction = min(0.99, stepStart + stepWeight * clampedIntra)
                let eta = ComputeProgressETA.statusLine(fraction: fraction, startedAt: pipelineStarted)
                let pct = ComputeProgressETA.percentLabel(fraction)
                onProgress("\(tool) · \(pct) · \(hint) · \(eta)", fraction)
            }

            report(intra: 0.02, hint: "starting")

            // Critical: do NOT `| tee` OpenFOAM stdout back through multipass.
            // Large snappyHexMesh runs emit huge logs; buffering them in the Mac
            // process freezes the UI. Keep the full log on the shared mount only.
            let remoteCommand = Self.remoteMeshStepCommand(
                bootstrap: bootstrap,
                tool: tool,
                command: step.command,
                remoteCase: remoteCase,
                logFileName: logFileName,
                usesWorkingCopy: settings.usesVMLocalWorkingCopy
            )

            // Heartbeat MUST stay off the MainActor — sshfs log tails on MainActor
            // freeze the UI (progress stuck at "starting", elapsed never advances).
            let heartbeat = Task.detached(priority: .utility) {
                var tick = 0
                var lastFractionIntra = 0.02
                // Immediate first pulse (do not wait a full second before first update).
                let firstHint = OpenFOAMMeshPipeline.logHeartbeatHint(at: localLogURL, tick: 0)
                let firstFrac = min(0.99, stepStart + stepWeight * 0.03)
                let firstETA = ComputeProgressETA.statusLine(fraction: firstFrac, startedAt: pipelineStarted)
                onProgress(
                    "\(tool) · \(ComputeProgressETA.percentLabel(firstFrac)) · \(firstHint) · \(firstETA)",
                    firstFrac
                )

                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard !Task.isCancelled else { return }
                    tick += 1

                    let hint = OpenFOAMMeshPipeline.logHeartbeatHint(at: localLogURL, tick: tick)
                    var intra = lastFractionIntra
                    if tool == "snappyHexMesh" {
                        let tail = OpenFOAMMeshPipeline.readLogTail(at: localLogURL, maxBytes: 48_000)
                        if let parsed = SnappyHexMeshLogProgress.fraction(fromLogText: tail) {
                            intra = max(intra, parsed)
                        } else {
                            intra = min(0.90, max(intra, 0.03 + Double(tick) * 0.01))
                        }
                    } else {
                        intra = min(0.90, max(intra, 0.05 + Double(tick) * 0.05))
                    }
                    lastFractionIntra = intra

                    let clampedIntra = min(0.98, max(0.01, intra))
                    let fraction = min(0.99, stepStart + stepWeight * clampedIntra)
                    let eta = ComputeProgressETA.statusLine(fraction: fraction, startedAt: pipelineStarted)
                    let pct = ComputeProgressETA.percentLabel(fraction)
                    onProgress("\(tool) · \(pct) · \(hint) · \(eta)", fraction)
                }
            }

            let result: ComputeExecResult
            do {
                result = try await compute.exec(remoteCommand, workingDirectory: nil)
            } catch {
                heartbeat.cancel()
                ComputeTimingStore.record(casePath: casePath, stage: tool, startedAt: stepStartedAt, succeeded: false)
                throw error
            }
            heartbeat.cancel()

            let logTail = Self.readLogTail(at: localLogURL, maxBytes: 16_384)
            let combined = [result.standardOutput, logTail]
                .filter { !$0.isEmpty }
                .joined(separator: "\n")

            guard result.succeeded else {
                ComputeTimingStore.record(casePath: casePath, stage: tool, startedAt: stepStartedAt, succeeded: false)
                throw ComputeBackendError.executionFailed(
                    L("\(tool) failed.\nLog: \(localLogURL.path)\n\(Self.compactFailureOutput(combined))")
                )
            }

            ComputeTimingStore.record(casePath: casePath, stage: tool, startedAt: stepStartedAt, succeeded: true)

            results.append(
                StepResult(
                    label: tool,
                    output: Self.compactFailureOutput(combined),
                    logPath: localLogURL.path
                )
            )
            completedWeight = stepEnd
            let eta = ComputeProgressETA.statusLine(fraction: stepEnd, startedAt: pipelineStarted)
            onProgress(
                L("Finished \(tool). · \(ComputeProgressETA.percentLabel(stepEnd)) · \(eta)"),
                stepEnd
            )
        }
        onProgress(L("Mesh pipeline finished."), 1)
        return results
    }

    /// Shell used inside the VM for one mesh tool. Stdout stays on disk.
    static func remoteMeshStepCommand(
        bootstrap: String,
        tool: String,
        command: String,
        remoteCase: String,
        logFileName: String,
        usesWorkingCopy: Bool = false
    ) -> String {
        if tool == cleanupStepLabel {
            return """
            \(bootstrap); \
            cd \(ShellQuoting.quote(remoteCase)) || exit 1; \
            { \(command) } >\(ShellQuoting.quote(logFileName)) 2>&1; \
            ec=$?; \
            echo "__KERNFIELD_EXIT__${ec}"; \
            echo "__KERNFIELD_LOG__\(logFileName)"; \
            tail -n 30 \(ShellQuoting.quote(logFileName)) 2>/dev/null || true; \
            exit $ec
            """
        }
        if tool == "snappyHexMesh" {
            return remoteParallelSnappyCommand(
                bootstrap: bootstrap,
                remoteCase: remoteCase,
                logFileName: logFileName,
                usesWorkingCopy: usesWorkingCopy
            )
        }
        return """
        \(bootstrap); \
        command -v \(tool) >/dev/null 2>&1 || { echo '\(tool) not found'; exit 127; }; \
        cd \(ShellQuoting.quote(remoteCase)) || exit 1; \
        \(command) >\(ShellQuoting.quote(logFileName)) 2>&1; \
        ec=$?; \
        echo "__KERNFIELD_EXIT__${ec}"; \
        echo "__KERNFIELD_LOG__\(logFileName)"; \
        tail -n 30 \(ShellQuoting.quote(logFileName)) 2>/dev/null || true; \
        exit $ec
        """
    }

    /// Decompose the freshly generated block mesh, run snappy across VM cores,
    /// then reconstruct the constant mesh so later stages see a normal case.
    /// Existing decomposition settings are restored even when a parallel stage
    /// fails. If MPI tools are unavailable, retain the known serial behavior.
    /// With `usesWorkingCopy` the step runs on the VM disk and only the
    /// changed mesh files are copied back (see RemoteWorkingCopy).
    static func remoteParallelSnappyCommand(
        bootstrap: String,
        remoteCase: String,
        logFileName: String,
        usesWorkingCopy: Bool = false
    ) -> String {
        return """
        \(bootstrap); \
        \(RemoteWorkingCopy.enter(remoteCase: remoteCase, enabled: usesWorkingCopy)) \
        kf_log=\(RemoteWorkingCopy.shared(logFileName)); \
        kf_finish() { ec=$1; kf_leave || { [ "$ec" -eq 0 ] && ec=74; }; echo "__KERNFIELD_EXIT__${ec}"; echo "__KERNFIELD_LOG__\(logFileName)"; tail -n 30 "$kf_log" 2>/dev/null || true; exit "$ec"; }; \
        if ! command -v mpirun >/dev/null 2>&1 || ! command -v decomposePar >/dev/null 2>&1 || ! command -v reconstructPar >/dev/null 2>&1; then \
          echo 'MPI decomposition tools unavailable; using serial snappyHexMesh'; \
          snappyHexMesh -overwrite >"$kf_log" 2>&1; kf_finish $?; \
        fi; \
        cores=$(nproc 2>/dev/null || echo 1); \
        ranks=$((cores - 2)); [ "$ranks" -gt 12 ] && ranks=12; \
        if [ "$ranks" -lt 2 ]; then \
          echo 'VM has fewer than four cores; using serial snappyHexMesh'; \
          snappyHexMesh -overwrite >"$kf_log" 2>&1; kf_finish $?; \
        fi; \
        backup=system/decomposeParDict.kernfield-backup.$$; had_dict=0; \
        if [ -f system/decomposeParDict ]; then cp -p system/decomposeParDict "$backup" || kf_finish 1; had_dict=1; fi; \
        restore_dict() { if [ "$had_dict" -eq 1 ]; then mv -f "$backup" system/decomposeParDict; else rm -f system/decomposeParDict; fi; }; \
        printf 'FoamFile\\n{\\n    version 2.0;\\n    format ascii;\\n    class dictionary;\\n    object decomposeParDict;\\n}\\nnumberOfSubdomains %s;\\nmethod scotch;\\n' "$ranks" > system/decomposeParDict; \
        echo "Decomposing mesh for $ranks MPI ranks" >"$kf_log"; \
        decomposePar -copyZero -force >"$kf_src"/log.decomposePar 2>&1 || { ec=$?; tail -n 30 "$kf_src"/log.decomposePar; restore_dict; kf_finish $ec; }; \
        echo "snappyHexMesh on $ranks MPI ranks" >>"$kf_log"; \
        mpirun -np "$ranks" snappyHexMesh -parallel -overwrite >>"$kf_log" 2>&1; ec=$?; \
        if [ "$ec" -eq 0 ]; then reconstructPar -constant -noFields >"$kf_src"/log.reconstructParMesh 2>&1; ec=$?; fi; \
        if [ "$ec" -ne 0 ]; then tail -n 30 "$kf_log"; tail -n 20 "$kf_src"/log.reconstructParMesh 2>/dev/null || true; fi; \
        restore_dict; \
        kf_finish "$ec"
        """
    }

    static let cleanupStepLabel = "meshCleanup"

    /// After snappyHexMesh, before checkMesh:
    /// 1. Keep only the cells connected to `locationInMesh`. snappy can leave
    ///    a few cells that touch the fluid only at points (Benchy test 8: five
    ///    regions, four stray cells); their pressure has no reference, GAMG
    ///    returns NaN at the very first iteration and the run is lost.
    ///    topoSet `regionToCell` + `subsetMesh` (fields, cellLevel and
    ///    pointLevel are subset too; no faces are exposed).
    /// 2. renumberMesh: bandwidth-reducing cell order, so the linear solvers
    ///    run faster (Benchy 8: band 126,063 → 1,888).
    /// Both are best effort: a failure is logged and meshing continues.
    static let meshCleanupCommand = [
        #"kf_loc=$(sed -n 's/^[[:space:]]*locationInMesh[[:space:]]*(\(.*\));.*/\1/p' system/snappyHexMeshDict | head -n 1);"#,
        #"kf_total=$(grep -a -o 'nCells:[0-9]*' constant/polyMesh/owner | head -n 1 | cut -d: -f2);"#,
        #"if [ -n "$kf_loc" ] && [ -n "$kf_total" ] && command -v topoSet >/dev/null 2>&1 && command -v subsetMesh >/dev/null 2>&1; then"#,
        #"printf 'FoamFile { version 2.0; format ascii; class dictionary; object topoSetDict; }\nactions ( { name kernfieldFluid; type cellSet; action new; source regionToCell; insidePoints ((%s)); } );\n' "$kf_loc" >system/topoSetDict.kernfieldFluid;"#,
        #"topoSet -constant -noFunctionObjects -dict system/topoSetDict.kernfieldFluid >log.topoSet.fluid 2>&1 || echo 'Kernfield: topoSet failed; keeping the mesh as is.';"#,
        #"kf_kept=$(sed -n 's/.*cellSet kernfieldFluid now size \([0-9]*\).*/\1/p' log.topoSet.fluid | tail -n 1);"#,
        #"if [ -n "$kf_kept" ] && [ "$kf_kept" -gt 0 ] && [ "$kf_kept" -lt "$kf_total" ]; then"#,
        #"echo "Kernfield: removing $((kf_total - kf_kept)) cells not connected to the flow region ($kf_total -> $kf_kept).";"#,
        #"subsetMesh -cellSet kernfieldFluid -noFunctionObjects || echo 'Kernfield: subsetMesh failed; keeping the mesh as is.';"#,
        #"else echo "Kernfield: one connected flow region ($kf_total cells)."; fi;"#,
        #"rm -f constant/polyMesh/sets/kernfieldFluid;"#,
        #"fi;"#,
        #"if command -v renumberMesh >/dev/null 2>&1; then renumberMesh -noFunctionObjects || echo 'Kernfield: renumberMesh failed; keeping the cell order.'; fi;"#,
        #"true;"#,
    ].joined(separator: " ")

    nonisolated static func logHeartbeatHint(at url: URL, tick: Int) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let size = attrs?[.size] as? NSNumber
        let bytes = size?.intValue ?? 0
        if bytes <= 0 {
            return L("waiting for log… \(tick)s")
        }
        let line = lastNonEmptyLine(at: url) ?? "…"
        let trimmed = line.count > 72 ? String(line.prefix(69)) + "…" : line
        return L("\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) · \(trimmed)")
    }

    nonisolated static func lastNonEmptyLine(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let fileSize = (try? handle.seekToEnd()) ?? 0
        let window = min(fileSize, 8_192)
        guard window > 0 else { return nil }
        do {
            try handle.seek(toOffset: fileSize - window)
            guard let data = try handle.readToEnd(), !data.isEmpty else { return nil }
            let text = String(decoding: data, as: UTF8.self)
            return text
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .last { line in
                    guard !line.isEmpty else { return false }
                    return !line.allSatisfy { "-_=*".contains($0) }
                }
        } catch {
            return nil
        }
    }

    nonisolated static func readLogTail(at url: URL, maxBytes: Int) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        let window = min(fileSize, UInt64(max(0, maxBytes)))
        guard window > 0 else { return "" }
        do {
            try handle.seek(toOffset: fileSize - window)
            guard let data = try handle.readToEnd() else { return "" }
            return String(decoding: data, as: UTF8.self)
        } catch {
            return ""
        }
    }

    static func compactFailureOutput(_ text: String, maxChars: Int = 4_000) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let hint = CFDSymmetryBoundarySync.nonPlanarHint(in: trimmed).map { $0 + "\n" } ?? ""
        guard trimmed.count > maxChars else { return hint + trimmed }
        return hint + "…\n" + String(trimmed.suffix(maxChars))
    }
}
