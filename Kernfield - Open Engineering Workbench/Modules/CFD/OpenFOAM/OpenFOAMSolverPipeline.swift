//
//  OpenFOAMSolverPipeline.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

struct OpenFOAMSolverPipeline {
    var compute: any ComputeBackend
    var settings: ComputeSettings

    /// Keep this modest — log tails go over the shared mount.
    var heartbeatNanoseconds: UInt64 = 1_000_000_000

    static func pidFileName(for solver: String) -> String {
        ".kernfield.\(solver).pid"
    }

    static func logFileName(for solver: String) -> String {
        "log.\(solver)"
    }

    func run(
        casePath: String,
        solver: String,
        endTime: Double,
        timeStepSeconds: Double? = nil,
        continuingFrom startTime: Double? = nil,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws {
        let mapping = try resolvedMapping()
        let remoteCase = try remoteCasePath(casePath: casePath, mapping: mapping)
        let bootstrap = bootstrapCommand()
        let logName = Self.logFileName(for: solver)
        let pidName = Self.pidFileName(for: solver)
        let localLogURL = URL(fileURLWithPath: casePath).appendingPathComponent(logName)
        let localRanksURL = URL(fileURLWithPath: casePath).appendingPathComponent(".kernfield.parallel-ranks")

        await onProgress(L("Preparing parallel \(solver) run…"), 0.05)

        let remoteCommand = Self.remoteSolverCommand(
            bootstrap: bootstrap,
            solver: solver,
            remoteCase: remoteCase,
            logFileName: logName,
            pidFileName: pidName,
            usesWorkingCopy: settings.usesVMLocalWorkingCopy,
            continuing: startTime != nil
        )

        let startedAt = Date()
        // File I/O stays off the MainActor — sshfs reads on MainActor freeze the UI.
        let pipeline = self
        let heartbeat = Task.detached(priority: .utility) {
            var lastFraction = 0.08
            var cancelledForDivergence = false
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }

                let logTail = OpenFOAMMeshPipeline.readLogTail(at: localLogURL, maxBytes: 16_384)
                let latest = Self.latestSimulationTime(from: logTail)
                let ranks = Self.parallelRanks(from: localRanksURL)
                let solverLabel = ranks > 1 ? "\(solver) ×\(ranks)" : solver
                if Self.divergenceDetected(in: logTail) {
                    // A diverged solve never recovers; each step then runs every
                    // linear solver to its iteration limit (minutes per step).
                    guard !cancelledForDivergence else { continue }
                    cancelledForDivergence = true
                    await onProgress(L("\(solverLabel) · solution diverged (NaN) · stopping…"), lastFraction)
                    try? await pipeline.cancel(casePath: casePath, solver: solver)
                } else if Self.solverFinished(in: logTail) {
                    lastFraction = 0.99
                    let phase = ranks > 1 ? L("reconstructing parallel results") : L("finalizing results")
                    let elapsed = ComputeProgressETA.formatDuration(Date().timeIntervalSince(startedAt))
                    await onProgress(L("\(solverLabel) · solver finished · \(phase)… · elapsed \(elapsed)"), lastFraction)
                } else if let latest {
                    let progress = Self.stepProgress(latestTime: latest, endTime: endTime, timeStepSeconds: timeStepSeconds, startTime: startTime ?? 0)
                    lastFraction = max(lastFraction, min(0.99, max(0.08, progress.fraction)))
                    let eta = ComputeProgressETA.statusLine(fraction: lastFraction, startedAt: startedAt)
                    let pct = ComputeProgressETA.percentLabel(lastFraction)
                    let message = "\(solverLabel) · \(pct) · \(progress.label) · \(eta)"
                    await onProgress(message, lastFraction)
                } else {
                    let elapsed = Date().timeIntervalSince(startedAt)
                    let crawl = min(0.12, 0.08 + elapsed * 0.002)
                    lastFraction = max(lastFraction, crawl)
                    let eta = ComputeProgressETA.statusLine(fraction: lastFraction, startedAt: startedAt)
                    let phase = ranks > 1 ? L("decomposing mesh / starting MPI…") : "starting…"
                    await onProgress("\(solverLabel) · \(phase) · \(eta)", lastFraction)
                }
            }
        }

        do {
            let result = try await compute.exec(remoteCommand, workingDirectory: nil)
            heartbeat.cancel()

            if result.succeeded {
                await onProgress("\(solver) finished.", 1)
                return
            }

            let tail = await Task.detached {
                OpenFOAMMeshPipeline.readLogTail(at: localLogURL, maxBytes: 16_384)
            }.value
            if Self.divergenceDetected(in: tail) {
                let step = Self.latestSimulationTime(from: tail).map { time in
                    timeStepSeconds.map { Int(($0 > 0 ? time / $0 : time).rounded()) } ?? Int(time.rounded())
                }
                throw ComputeBackendError.executionFailed(
                    Self.divergenceMessage(solver: solver, step: step, casePath: casePath)
                )
            }
            throw ComputeBackendError.executionFailed(
                L("\(solver) failed.\nLog: \(localLogURL.path)\n\(OpenFOAMMeshPipeline.compactFailureOutput(tail.isEmpty ? result.standardOutput : tail))")
            )
        } catch {
            heartbeat.cancel()
            throw error
        }
    }

    func cancel(casePath: String, solver: String) async throws {
        let mapping = try resolvedMapping()
        let remoteCase = try remoteCasePath(casePath: casePath, mapping: mapping)
        let pidName = Self.pidFileName(for: solver)
        let command = Self.remoteCancelCommand(
            remoteCase: remoteCase,
            solver: solver,
            pidFileName: pidName
        )
        _ = try await compute.exec(command, workingDirectory: nil)
    }

    static func remoteSolverCommand(
        bootstrap: String,
        solver: String,
        remoteCase: String,
        logFileName: String,
        pidFileName: String,
        usesWorkingCopy: Bool = false,
        continuing: Bool = false
    ) -> String {
        // A continued run keeps the previous log next to the new one and
        // decomposes the latest written time instead of the initial fields.
        let keepLog = continuing
            ? "[ -f \(RemoteWorkingCopy.shared(logFileName)) ] && mv -f \(RemoteWorkingCopy.shared(logFileName)) \(RemoteWorkingCopy.shared(logFileName + ".previous")); "
            : ""
        let decomposeTime = continuing ? "-latestTime" : "-time 0"
        // Logs, PID and rank files live in the shared case folder so the Mac
        // can follow progress and cancel; the solver itself may run in a
        // working copy on the VM disk (see RemoteWorkingCopy).
        let log = RemoteWorkingCopy.shared(logFileName)
        let pid = RemoteWorkingCopy.shared(pidFileName)
        let ranksFile = RemoteWorkingCopy.shared(".kernfield.parallel-ranks")
        return """
        \(bootstrap); \
        command -v \(solver) >/dev/null 2>&1 || { echo '\(solver) not found'; exit 127; }; \
        \(RemoteWorkingCopy.enter(remoteCase: remoteCase, enabled: usesWorkingCopy)) \
        \(keepLog)rm -f \(log) \(pid) \(ranksFile) "$kf_src"/log.decomposePar "$kf_src"/log.reconstructPar; \
        cores=$(nproc 2>/dev/null || echo 1); \
        ranks=$((cores > 2 ? cores - 2 : cores)); \
        [ "$ranks" -gt 12 ] && ranks=12; \
        [ "$ranks" -lt 1 ] && ranks=1; \
        echo "$ranks" >\(ranksFile); \
        if [ -f \(OpenFOAMVortexPipeline.wallMaskDictPath) ]; then \(OpenFOAMVortexPipeline.wallMaskSetupCommand(logPath: "\"$kf_src\"/log.topoSet.vortex")); fi; \
        if [ "$ranks" -gt 1 ] && command -v mpirun >/dev/null 2>&1 && command -v decomposePar >/dev/null 2>&1 && command -v reconstructPar >/dev/null 2>&1; then \
          printf 'FoamFile\n{\n    version 2.0;\n    format ascii;\n    class dictionary;\n    object decomposeParDict;\n}\nnumberOfSubdomains %s;\nmethod scotch;\n' "$ranks" >system/decomposeParDict; \
          decomposePar \(decomposeTime) -force >"$kf_src"/log.decomposePar 2>&1 || { tail -n 30 "$kf_src"/log.decomposePar; kf_leave; exit 1; }; \
          mpirun -np "$ranks" stdbuf -oL -eL \(solver) -parallel >\(log) 2>&1 & \
          echo $! >\(pid); \
          wait $(cat \(pid)); \
          status=$?; \
          if [ "$status" -eq 0 ]; then reconstructPar -latestTime >"$kf_src"/log.reconstructPar 2>&1; status=$?; \
          else reconstructPar -latestTime >"$kf_src"/log.reconstructPar 2>&1 || true; fi; \
        else \
          echo 1 >\(ranksFile); \
          stdbuf -oL -eL \(solver) >\(log) 2>&1 & \
          echo $! >\(pid); \
          wait $(cat \(pid)); \
          status=$?; \
        fi; \
        rm -f \(pid); \
        kf_leave || { [ "$status" -eq 0 ] && status=74; }; \
        echo "__KERNFIELD_EXIT__${status}"; \
        tail -n 20 \(log) 2>/dev/null || true; \
        exit $status
        """
    }

    static func recommendedParallelRanks(availableCores: Int) -> Int {
        min(12, max(1, availableCores > 2 ? availableCores - 2 : availableCores))
    }

    nonisolated static func parallelRanks(from url: URL) -> Int {
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let ranks = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return 1 }
        return max(1, ranks)
    }

    static func remoteCancelCommand(remoteCase: String, solver: String, pidFileName: String) -> String {
        """
        cd \(ShellQuoting.quote(remoteCase)) 2>/dev/null || true; \
        if [ -f \(ShellQuoting.quote(pidFileName)) ]; then \
          pid=$(cat \(ShellQuoting.quote(pidFileName))); \
          kill -TERM "$pid" 2>/dev/null || true; \
          sleep 1; \
          kill -KILL "$pid" 2>/dev/null || true; \
          rm -f \(ShellQuoting.quote(pidFileName)); \
        fi; \
        pkill -TERM -f \(ShellQuoting.quote(solverProcessPattern(solver))) 2>/dev/null || true; \
        sleep 1; \
        pkill -KILL -f \(ShellQuoting.quote(solverProcessPattern(solver))) 2>/dev/null || true; \
        echo cancelled
        """
    }

    /// Matches processes whose program is the solver itself, not shells whose
    /// command line merely mentions it (the run script must survive a cancel
    /// so it can copy partial results back from the working copy).
    static func solverProcessPattern(_ solver: String) -> String {
        "^([^ ]*/)?\(solver)( |$)"
    }

    nonisolated static func latestSimulationTime(fromLogAt url: URL) -> Double? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        let window = min(fileSize, 16_384)
        guard window > 0 else { return nil }
        do {
            try handle.seek(toOffset: fileSize - window)
            guard let data = try handle.readToEnd() else { return nil }
            return latestSimulationTime(from: String(decoding: data, as: UTF8.self))
        } catch {
            return nil
        }
    }

    nonisolated static func latestSimulationTime(from logText: String) -> Double? {
        let pattern = #"(?m)^\s*Time\s*=\s*([0-9]+(?:\.[0-9]+)?(?:[eE][-+]?[0-9]+)?)s?\s*$"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = logText as NSString
        let matches = regex.matches(in: logText, range: NSRange(location: 0, length: ns.length))
        guard let last = matches.last, last.numberOfRanges >= 2 else { return nil }
        return Double(ns.substring(with: last.range(at: 1)))
    }

    /// Progress from the latest log time. Transient runs count time steps
    /// (time ÷ Δt); their physical end time is tiny (e.g. 0.057 s), so it must
    /// never be clamped to 1 the way iteration counts can be.
    nonisolated static func stepProgress(
        latestTime: Double,
        endTime: Double,
        timeStepSeconds: Double?,
        startTime: Double = 0
    ) -> (fraction: Double, label: String) {
        let span = endTime - startTime
        let fraction = span > 0 ? max(0, latestTime - startTime) / span : 0
        if let dt = timeStepSeconds, dt > 0 {
            let step = Int((latestTime / dt).rounded())
            let total = Int((endTime / dt).rounded())
            return (fraction, L("Step \(step) / \(total) · t = \(formatTime(latestTime)) s"))
        }
        return (fraction, L("Iteration \(Int(latestTime.rounded())) / \(Int(endTime.rounded()))"))
    }

    /// Latest time folder (> 0) the case holds, i.e. where a continued run
    /// starts. nil when only the initial fields exist.
    nonisolated static func latestResultTime(casePath: String) -> Double? {
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: casePath) else { return nil }
        let times = entries.compactMap { name -> Double? in
            guard let time = Double(name), time > 0 else { return nil }
            var isDirectory: ObjCBool = false
            let path = (casePath as NSString).appendingPathComponent(name)
            let hasFields = FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent("U"))
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue && hasFields
                ? time : nil
        }
        return times.max()
    }

    /// NaN residuals or Courant numbers: the solution has blown up.
    nonisolated static func divergenceDetected(in logText: String) -> Bool {
        logText.split(whereSeparator: \.isNewline).contains { line in
            (line.hasPrefix("Courant Number") || line.contains("Initial residual")) && line.contains("nan")
        }
    }

    /// Explains a divergence with what the case itself shows: failed mesh
    /// checks and a body resting exactly on the ground plane.
    nonisolated static func divergenceMessage(solver: String, step: Int?, casePath: String) -> String {
        let caseURL = URL(fileURLWithPath: casePath)
        var causes: [String] = []
        if let checkMesh = try? String(contentsOf: caseURL.appendingPathComponent("log.checkMesh"), encoding: .utf8) {
            if let skew = checkMesh.split(whereSeparator: \.isNewline).first(where: { $0.contains("highly skew faces") }) {
                causes.append(L("the mesh failed its quality check (\(skew.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "***", with: "")))"))
            } else if checkMesh.contains("Failed") {
                causes.append(L("the mesh failed at least one quality check (see log.checkMesh)"))
            }
        }
        if let geometry = try? String(contentsOf: caseURL.appendingPathComponent(CaseBuilder.geometryCheckFileName), encoding: .utf8),
           geometry.contains("not closed") || geometry.contains("nicht geschlossen") {
            causes.append(L("the body STL is not closed (see the geometry check)"))
        }
        if bodyRestsOnDomainFloor(caseURL: caseURL) {
            causes.append(L("the body rests exactly on the ground plane; snappyHexMesh then creates sliver cells where they touch. Lift the geometry a few millimetres or lower the ground"))
        }
        if let log = try? String(contentsOf: caseURL.appendingPathComponent("log.\(solver)"), encoding: .utf8),
           let courant = initialCourant(in: log), courant.max > 5, courant.max > 20 * courant.mean {
            let peak = String(format: "%.1f", courant.max)
            let mean = String(format: "%.2f", courant.mean)
            causes.append(L("already at the first time step a few cells had a Courant number of \(peak) (mean \(mean)). These are a few extremely thin cells, usually boundary layers squeezed at sharp edges. Cases created with this version drop such layers; mesh again"))
        }
        let at = step.map { L(" at time step \($0)") } ?? ""
        var message = L("\(solver) diverged\(at): the solution became NaN and the run was stopped.")
        if !causes.isEmpty {
            message += "\n" + L("Likely cause: ") + causes.joined(separator: "; ") + "."
        }
        message += "\n" + L("Also helpful: fewer boundary layers or a coarser cell size near the problem area; for transient runs a smaller time step.")
        return message
    }

    /// Courant number of the first time step ("Courant Number mean: a max: b").
    nonisolated static func initialCourant(in logText: String) -> (mean: Double, max: Double)? {
        guard let line = logText.split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("Courant Number mean:") }) else { return nil }
        let numbers = line.split(whereSeparator: { $0 == " " || $0 == ":" }).compactMap { Double($0) }
        return numbers.count >= 2 ? (numbers[0], numbers[1]) : nil
    }

    /// Compares the STL bounds (log.surfaceFeatures) with the domain floor
    /// (blockMeshDict); both are in millimetres.
    nonisolated static func bodyRestsOnDomainFloor(caseURL: URL) -> Bool {
        guard let features = try? String(contentsOf: caseURL.appendingPathComponent("log.surfaceFeatures"), encoding: .utf8),
              let blockMesh = try? String(contentsOf: caseURL.appendingPathComponent("system/blockMeshDict"), encoding: .utf8),
              let boxLine = features.split(whereSeparator: \.isNewline).first(where: { $0.contains("Bounding Box") }) else { return false }
        func vectors(_ text: Substring) -> [[Double]] {
            text.split(separator: "(").dropFirst().compactMap { part in
                let numbers = part.prefix { $0 != ")" }.split(whereSeparator: \.isWhitespace).compactMap { Double($0) }
                return numbers.count == 3 ? numbers : nil
            }
        }
        guard let bodyMinZ = vectors(boxLine).first?[2],
              let verticesStart = blockMesh.range(of: "vertices") else { return false }
        let verticesBlock = blockMesh[verticesStart.upperBound...].prefix { $0 != ";" }
        guard let floorZ = vectors(verticesBlock).map({ $0[2] }).min() else { return false }
        return abs(bodyMinZ - floorZ) < 1e-6 * max(1, abs(floorZ))
    }

    nonisolated static func solverFinished(in logText: String) -> Bool {
        logText.split(whereSeparator: \.isNewline).contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines) == "End"
        }
    }

    nonisolated static func formatTime(_ value: Double) -> String {
        if value == floor(value) {
            return String(format: "%.0f", value)
        }
        return String(format: "%.3g", value)
    }

    private func resolvedMapping() throws -> ComputePathMapping {
        guard let mapping = compute.pathMapping ?? settings.pathMapping else {
            throw ComputeBackendError.notReady(L("Mac/remote mount paths are not configured."))
        }
        return mapping
    }

    private func remoteCasePath(casePath: String, mapping: ComputePathMapping) throws -> String {
        if let remote = mapping.remotePath(forMacPath: casePath) {
            return remote
        }
        throw ComputeBackendError.notReady(L("Case is not under the configured Mac mount path (\(mapping.macRoot))."))
    }

    private func bootstrapCommand() -> String {
        let bootstrapPath = settings.environmentBootstrapPath.isEmpty
            ? ComputeSettings.defaultEnvironmentBootstrapPath
            : settings.environmentBootstrapPath
        return "source \(ShellQuoting.quote(bootstrapPath))"
    }
}
