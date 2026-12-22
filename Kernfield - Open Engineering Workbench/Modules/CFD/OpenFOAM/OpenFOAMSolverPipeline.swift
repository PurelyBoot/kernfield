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

    /// Runs the solver; when a fresh steady run diverges and the case carries
    /// CaseBuilder's robust fallback, it restarts once with those settings.
    func run(
        casePath: String,
        solver: String,
        endTime: Double,
        timeStepSeconds: Double? = nil,
        continuingFrom startTime: Double? = nil,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws {
        do {
            try await runOnce(casePath: casePath, solver: solver, endTime: endTime,
                              timeStepSeconds: timeStepSeconds, continuingFrom: startTime, onProgress: onProgress)
        } catch {
            guard startTime == nil else { throw error }
            let restarted = await Task.detached(priority: .utility) {
                Self.prepareRobustRestart(casePath: casePath, solver: solver)
            }.value
            guard restarted else { throw error }
            await onProgress(L("\(solver) diverged with the fast settings · restarting once with robust settings…"), 0.08)
            try await runOnce(casePath: casePath, solver: solver, endTime: endTime,
                              timeStepSeconds: timeStepSeconds, continuingFrom: nil, onProgress: onProgress)
        }
    }

    /// Swaps in `system/fvSolution.kernfield-robust` after a diverged fresh
    /// run and clears what that run left behind, so the restart begins from
    /// the initial fields. Returns false (and changes nothing) unless the log
    /// shows a divergence and the case has the fallback; the fallback file is
    /// consumed, so a case retries at most once and keeps the robust settings.
    nonisolated static func prepareRobustRestart(casePath: String, solver: String) -> Bool {
        let fileManager = FileManager.default
        let caseURL = URL(fileURLWithPath: casePath)
        let system = caseURL.appendingPathComponent("system")
        let robust = system.appendingPathComponent(CaseBuilder.robustFvSolutionFileName)
        let logURL = caseURL.appendingPathComponent(logFileName(for: solver))
        guard fileManager.fileExists(atPath: robust.path),
              divergenceDetected(in: OpenFOAMMeshPipeline.readLogTail(at: logURL, maxBytes: 16_384)) else { return false }
        func swap(_ name: String, with fallback: String) -> Bool {
            let current = system.appendingPathComponent(name)
            let replacement = system.appendingPathComponent(fallback)
            guard fileManager.fileExists(atPath: replacement.path) else { return true }
            let fast = system.appendingPathComponent(name + ".kernfield-fast")
            try? fileManager.removeItem(at: fast)
            do {
                try fileManager.moveItem(at: current, to: fast)
                try fileManager.moveItem(at: replacement, to: current)
                return true
            } catch {
                return false
            }
        }
        guard swap("fvSolution", with: CaseBuilder.robustFvSolutionFileName) else { return false }
        _ = swap("fvSchemes", with: CaseBuilder.robustFvSchemesFileName)
        // Transient fallback: half the Courant limit (OpenFOAM shrinks Δt).
        let controlDict = system.appendingPathComponent("controlDict")
        if let text = try? String(contentsOf: controlDict, encoding: .utf8),
           let halved = halvedMaxCourant(inControlDict: text) {
            try? halved.write(to: controlDict, atomically: true, encoding: .utf8)
        }
        let diverged = caseURL.appendingPathComponent(logFileName(for: solver) + ".diverged")
        try? fileManager.removeItem(at: diverged)
        try? fileManager.moveItem(at: logURL, to: diverged)
        let entries = (try? fileManager.contentsOfDirectory(atPath: casePath)) ?? []
        for name in entries where (Double(name).map { $0 > 0 } ?? false) || name.hasPrefix("processor") {
            try? fileManager.removeItem(at: caseURL.appendingPathComponent(name))
        }
        for output in ["postProcessing/forceCoeffs1", "postProcessing/\(CFDWallResolution.functionName)", OpenFOAMVortexPipeline.outputDirectory,
                       "postProcessing/\(OpenFOAMVortexPipeline.frameFunctionName)"] + CFDInternalFlowWriter.outputDirectories(caseURL: caseURL) {
            try? fileManager.removeItem(at: caseURL.appendingPathComponent(output))
        }
        return true
    }

    /// Iteration at which the convergence watcher stopped the last run, if it did.
    nonisolated static func settledIteration(casePath: String) -> Int? {
        let url = URL(fileURLWithPath: casePath).appendingPathComponent(convergenceLogFileName)
        guard let text = try? String(contentsOf: url, encoding: .utf8),
              let range = text.range(of: #"at iteration ([0-9.eE+-]+)"#, options: .regularExpression) else { return nil }
        let number = text[range].split(separator: " ").last.flatMap { Double($0) }
        return number.map { Int($0.rounded()) }
    }

    /// controlDict with `maxCo` halved; nil when it has no maxCo entry (steady).
    nonisolated static func halvedMaxCourant(inControlDict text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"(?m)^(\s*maxCo\s+)([0-9.eE+-]+)\s*;"#),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let valueRange = Range(match.range(at: 2), in: text),
              let value = Double(text[valueRange]), value > 0 else { return nil }
        var result = text
        result.replaceSubrange(valueRange, with: OpenFOAMNumberFormatting.formatOpenFOAMNumber(value / 2))
        return result
    }

    private func runOnce(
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
                let settled = await Task.detached {
                    Self.settledIteration(casePath: casePath)
                }.value
                if let settled {
                    await onProgress(L("\(solver) finished early: forces settled at iteration \(settled)."), 1)
                } else {
                    await onProgress("\(solver) finished.", 1)
                }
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
        // Logs, PID and rank files live in the shared case folder so the Mac
        // can follow progress and cancel; the solver itself may run in a
        // working copy on the VM disk (see RemoteWorkingCopy).
        let log = RemoteWorkingCopy.shared(logFileName)
        let pid = RemoteWorkingCopy.shared(pidFileName)
        let ranksFile = RemoteWorkingCopy.shared(".kernfield.parallel-ranks")
        let potential = potentialFlowFragments(continuing: continuing)
        let watcher = forceConvergenceWatcher(enabled: !continuing)
        let decompose = continuing
            ? reuseDecompositionFragment
            : #"decomposePar -time 0 -force >"$kf_src"/log.decomposePar 2>&1"#
        return """
        \(bootstrap); \
        command -v \(solver) >/dev/null 2>&1 || { echo '\(solver) not found'; exit 127; }; \
        \(RemoteWorkingCopy.enter(remoteCase: remoteCase, enabled: usesWorkingCopy)) \
        \(keepLog)rm -f \(log) \(pid) \(ranksFile) "$kf_src"/log.decomposePar "$kf_src"/log.reconstructPar "$kf_src"/\(convergenceLogFileName); \
        cores=$(nproc 2>/dev/null || echo 1); \
        ranks=$((cores > 2 ? cores - 2 : cores)); \
        [ "$ranks" -gt 12 ] && ranks=12; \
        \(rankCapByCellsFragment) \
        [ "$ranks" -lt 1 ] && ranks=1; \
        echo "$ranks" >\(ranksFile); \
        if [ -f \(OpenFOAMVortexPipeline.wallMaskDictPath) ]; then \(OpenFOAMVortexPipeline.wallMaskSetupCommand(logPath: "\"$kf_src\"/log.topoSet.vortex")); fi; \
        \(watcher.start) \
        if [ "$ranks" -gt 1 ] && command -v mpirun >/dev/null 2>&1 && command -v decomposePar >/dev/null 2>&1 && command -v reconstructPar >/dev/null 2>&1; then \
          printf 'FoamFile\n{\n    version 2.0;\n    format ascii;\n    class dictionary;\n    object decomposeParDict;\n}\nnumberOfSubdomains %s;\nmethod scotch;\n' "$ranks" >system/decomposeParDict; \
          \(decompose) || { tail -n 30 "$kf_src"/log.decomposePar; kf_leave; exit 1; }; \
          \(potential.parallel) \
          mpirun -np "$ranks" stdbuf -oL -eL \(solver) -parallel >\(log) 2>&1 & \
          echo $! >\(pid); \
          wait $(cat \(pid)); \
          status=$?; \
          if [ "$status" -eq 0 ]; then reconstructPar -latestTime >"$kf_src"/log.reconstructPar 2>&1; status=$?; \
          else reconstructPar -latestTime >"$kf_src"/log.reconstructPar 2>&1 || true; fi; \
        else \
          echo 1 >\(ranksFile); \
          \(potential.serial) \
          stdbuf -oL -eL \(solver) >\(log) 2>&1 & \
          echo $! >\(pid); \
          wait $(cat \(pid)); \
          status=$?; \
        fi; \
        rm -f \(pid); \
        \(watcher.stop) \
        \(potential.restore) \
        kf_leave || { [ "$status" -eq 0 ] && status=74; }; \
        echo "__KERNFIELD_EXIT__${status}"; \
        tail -n 20 \(log) 2>/dev/null || true; \
        exit $status
        """
    }

    /// Written to the shared case when the watcher stopped a run on settled forces.
    static let convergenceLogFileName = "log.kernfieldConvergence"

    /// awk program: exit 0 when the last `w` rows of a forceCoeffs file (and
    /// at least `n` rows) keep Cd and Cl within `tol` (see CaseBuilder).
    /// Columns are found by name in the `# Time Cm Cd Cl …` header.
    static let forceConvergenceAwk = #"/^#/ { if ($2 == "Time") { for (i = 3; i <= NF; i++) { if ($i == "Cd") cd = i - 1; if ($i == "Cl") cl = i - 1 } } next } cd && cl && NF >= cl && NF >= cd { k++; d[k % w] = $cd; l[k % w] = $cl } END { if (!cd || !cl || k < n || k < w) exit 1; for (i = 0; i < w; i++) { x = d[i]; y = l[i]; if (i == 0 || x < a) a = x; if (i == 0 || x > b) b = x; if (i == 0 || y < c) c = y; if (i == 0 || y > e) e = y; sd += x; sy += y } md = sd / w; my = sy / w; s = md < 0 ? -md : md; if (s < 0.001) s = 0.001; t = my < 0 ? -my : my; if (t < s) t = s; exit !((b - a) <= tol * s && (e - c) <= tol * t) }"#

    /// awk program for the other monitored values (flow through a radiator,
    /// opening pressures, rotor torque): exit 0 when every column stays within
    /// `tol` × the length of the mean row over the last `w` iterations.
    static let monitorConvergenceAwk = #"/^#/ { next } NF > 1 { gsub(/[()]/, " "); $0 = $0; k++; t[k] = $1; c = NF; for (i = 2; i <= NF; i++) v[k, i] = $i } END { if (k < 2 || t[k] - t[1] < w - 1) exit 1; for (i = 2; i <= c; i++) { n = 0; s = 0; for (j = k; j > 0 && t[j] >= t[k] - w; j--) { x = v[j, i]; if (n == 0 || x < a) a = x; if (n == 0 || x > b) b = x; s += x; n++ } if (b - a > band) band = b - a; m += (s / n) * (s / n) } exit !(band <= tol * sqrt(m)) }"#

    /// Values that can still drift while the forces on the body have settled.
    static let monitorFiles = "postProcessing/coreFlow_*/*/*.dat postProcessing/opening*/*/*.dat postProcessing/shaftTorque_*/*/*.dat"

    /// Background loop in the VM, in the folder the solver runs in (so it
    /// also works with the working copy, where forces never reach the Mac
    /// before the end). When forces have settled it sets `stopAt writeNow`;
    /// the solver writes that iteration and ends normally. Afterwards
    /// `stopAt endTime` is restored so a continued run is not stopped at once.
    /// Only for fresh runs of cases with `system/kernfield-convergence`.
    static func forceConvergenceWatcher(enabled: Bool) -> (start: String, stop: String) {
        guard enabled else { return ("", "") }
        let config = "system/\(CaseBuilder.forceConvergenceFileName)"
        let convergenceLog = RemoteWorkingCopy.shared(convergenceLogFileName)
        let start = "kf_watch=''; rm -f .kernfield.converged; if [ -f \(config) ]; then "
            + "kf_w=$(awk '$1 == \"window\" {print $2}' \(config)); kf_n=$(awk '$1 == \"minIterations\" {print $2}' \(config)); kf_t=$(awk '$1 == \"tolerance\" {print $2}' \(config)); "
            + "( while sleep 10; do "
            + "kf_f=$(ls -t postProcessing/forceCoeffs1/*/forceCoeffs*.dat postProcessing/forceCoeffs1/*/coefficient*.dat 2>/dev/null | head -n 1); "
            + "[ -n \"$kf_f\" ] || continue; "
            + "if awk -v w=\"$kf_w\" -v n=\"$kf_n\" -v tol=\"$kf_t\" '\(forceConvergenceAwk)' \"$kf_f\"; then "
            + "kf_open=''; for kf_m in \(monitorFiles); do [ -f \"$kf_m\" ] || continue; "
            + "awk -v w=\"$kf_w\" -v tol=\"$kf_t\" '\(monitorConvergenceAwk)' \"$kf_m\" || { kf_open=1; break; }; done; "
            + "[ -z \"$kf_open\" ] || continue; "
            + "sed -i 's/^stopAt[[:space:]].*;/stopAt          writeNow;/' system/controlDict; touch .kernfield.converged; "
            + "echo \"Kernfield: Cd and Cl settled within $kf_t over the last $kf_w iterations at iteration $(awk '!/^#/ && NF {t = $1} END {print t}' \"$kf_f\"); stopping.\" >\(convergenceLog); break; fi; "
            + "done ) & kf_watch=$!; fi;"
        let stop = "if [ -n \"$kf_watch\" ]; then kill \"$kf_watch\" 2>/dev/null; wait \"$kf_watch\" 2>/dev/null; fi; "
            + "if [ -f .kernfield.converged ]; then sed -i 's/^stopAt[[:space:]]*writeNow;/stopAt          endTime;/' system/controlDict; rm -f .kernfield.converged; fi;"
        return (start, stop)
    }

    /// Continued parallel runs reuse the existing decomposition when it is
    /// newer than the mesh and has as many subdomains as this run uses (only
    /// fields of the latest time are decomposed). With the working copy the
    /// processor folders are not carried over, so this falls back to a full
    /// decomposition; a failing field-only decomposition does too.
    static let reuseDecompositionFragment =
        #"{ if [ -f processor0/constant/polyMesh/owner ] && [ "$(ls -d processor[0-9]* 2>/dev/null | wc -l)" -eq "$ranks" ] && [ processor0/constant/polyMesh/owner -nt constant/polyMesh/owner ]; then echo 'Kernfield: reusing the existing decomposition (fields only).' >"$kf_src"/log.decomposePar; decomposePar -fields -latestTime >>"$kf_src"/log.decomposePar 2>&1; else false; fi || decomposePar -latestTime -force >"$kf_src"/log.decomposePar 2>&1; }"#

    /// Fewest mesh cells per MPI rank. Below this, halo exchange and the
    /// decompose/reconstruct steps cost more than the extra cores save
    /// (a 50k-cell mesh on 12 ranks is slower than on 2).
    static let minimumCellsPerRank = 20_000

    /// Caps `$ranks` by the cell count checkMesh reported for this mesh.
    static let rankCapByCellsFragment =
        #"kf_cells=$(awk '/^ *cells:/ {print $2; exit}' "$kf_src"/log.checkMesh 2>/dev/null); "#
        + #"if [ -n "$kf_cells" ] && [ "$kf_cells" -gt 0 ] 2>/dev/null; then kf_maxranks=$((kf_cells / \#(minimumCellsPerRank))); "#
        + #"[ "$kf_maxranks" -lt 1 ] && kf_maxranks=1; [ "$ranks" -gt "$kf_maxranks" ] && ranks=$kf_maxranks; fi;"#

    static func recommendedParallelRanks(availableCores: Int, cells: Int? = nil) -> Int {
        let byCores = min(12, max(1, availableCores > 2 ? availableCores - 2 : availableCores))
        guard let cells, cells > 0 else { return byCores }
        return max(1, min(byCores, cells / minimumCellsPerRank))
    }

    /// Steady external-flow cases ask for a potential-flow start field by
    /// carrying a `potentialFlow` dictionary in fvSolution (CaseBuilder's fast
    /// profile). potentialFoam then replaces the uniform U by a divergence-free
    /// field around the body, so SIMPLE does not start from the continuity
    /// shock of a uniform field cutting through the body.
    ///
    /// Shared `0/U` must stay the uniform input the app wrote: serial runs back
    /// it up and restore it afterwards (also removing the `phi` potentialFoam
    /// writes, which would no longer fit after re-meshing); parallel runs only
    /// touch `processor*/0`. A failing potentialFoam is not fatal: the
    /// solver then starts from the uniform field as before.
    static func potentialFlowFragments(continuing: Bool) -> (serial: String, parallel: String, restore: String) {
        guard !continuing else { return ("", "", "") }
        let wanted = "grep -q '^potentialFlow' system/fvSolution 2>/dev/null && command -v potentialFoam >/dev/null 2>&1"
        let log = RemoteWorkingCopy.shared("log.potentialFoam")
        let serial = "if \(wanted); then cp -p 0/U 0/U.kernfield-uniform; "
            + "potentialFoam >\(log) 2>&1 || { echo 'Kernfield: potentialFoam failed; starting from the uniform field.' >>\(log); cp -p 0/U.kernfield-uniform 0/U; }; fi;"
        let parallel = "if \(wanted); then "
            + "mpirun -np \"$ranks\" potentialFoam -parallel >\(log) 2>&1 || { echo 'Kernfield: potentialFoam failed; starting from the uniform field.' >>\(log); "
            + "decomposePar -time 0 -force >>\"$kf_src\"/log.decomposePar 2>&1; }; fi;"
        let restore = "if [ -f 0/U.kernfield-uniform ]; then mv -f 0/U.kernfield-uniform 0/U; rm -f 0/phi 0/Phi; fi;"
        return (serial, parallel, restore)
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
