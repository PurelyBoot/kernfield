//
//  CalculiXSolverPipeline.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

struct CalculiXSolverPipeline {
    var compute: any ComputeBackend
    var settings: ComputeSettings
    /// Zero means: use the VM core count but leave two cores responsive.
    var solverThreads: Int = 0
    var heartbeatNanoseconds: UInt64 = 1_000_000_000

    static let solverBinary = "ccx"
    static let jobName = CalculiXCaseBuilder.jobName

    static func pidFileName() -> String {
        ".kernfield.\(solverBinary).pid"
    }

    static func logFileName() -> String {
        "log.\(solverBinary)"
    }

    func run(
        casePath: String,
        onConvergence: (@MainActor (CCXConvergence) -> Void)? = nil,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws {
        let mapping = try resolvedMapping()
        let remoteCase = try remoteCasePath(casePath: casePath, mapping: mapping)
        let logName = Self.logFileName()
        let pidName = Self.pidFileName()
        let localLogURL = URL(fileURLWithPath: casePath).appendingPathComponent(logName)

        await onProgress(L("Starting \(Self.solverBinary)…"), 0.08)

        let remoteCommand = Self.remoteSolverCommand(
            remoteCase: remoteCase,
            jobName: Self.jobName,
            logFileName: logName,
            pidFileName: pidName,
            solverThreads: solverThreads
        )

        let heartbeat = Task.detached(priority: .utility) {
            var tick = 0
            let startedAt = Date()
            var monitor = CCXLogMonitor(url: localLogURL)
            var published = CCXConvergence()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard !Task.isCancelled else { return }
                tick += 1
                monitor.poll()
                let convergence = monitor.convergence
                let elapsed = L("elapsed \(ComputeProgressETA.formatDuration(Date().timeIntervalSince(startedAt)))")
                guard let last = convergence.samples.last else {
                    // A direct solver reports no progress, so no percentage or remaining time is made up.
                    let hint = Self.ccxProgressHint(logURL: localLogURL, tick: tick)
                    await onProgress("\(Self.solverBinary) · \(hint) · \(elapsed)", 0.1)
                    continue
                }
                if convergence != published {
                    published = convergence
                    await onConvergence?(convergence)
                }
                if convergence.isFinished {
                    await onProgress(L("\(Self.solverBinary) · equations solved, calculating results · \(elapsed)"), 0.92)
                } else {
                    await onProgress(
                        L("\(Self.solverBinary) · iteration \(last.iteration) · \(convergence.remainingText) · \(elapsed)"),
                        0.1 + 0.8 * convergence.share
                    )
                }
            }
        }

        do {
            let result = try await compute.exec(remoteCommand, workingDirectory: nil)
            heartbeat.cancel()

            if result.succeeded {
                let missing = Self.missingSolverArtifacts(casePath: casePath, jobName: Self.jobName)
                guard missing.isEmpty else {
                    let tail = await Task.detached {
                        OpenFOAMMeshPipeline.readLogTail(at: localLogURL, maxBytes: 16_384)
                    }.value
                    let output = [tail, result.standardOutput]
                        .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                        .joined(separator: "\n")
                    throw ComputeBackendError.executionFailed(
                        L("\(Self.solverBinary) returned exit code 0, but its shared case is missing or has empty output: \(missing.joined(separator: ", ")). The result is not counted as a successful solve. Check that the VM case path points to this mounted case.\n\(OpenFOAMMeshPipeline.compactFailureOutput(output))")
                    )
                }
                await onProgress("\(Self.solverBinary) finished.", 1)
                return
            }

            let tail = await Task.detached {
                OpenFOAMMeshPipeline.readLogTail(at: localLogURL, maxBytes: 16_384)
            }.value
            let failureDetail = Self.failureDetail(exitCode: result.exitCode, output: result.standardOutput)
            throw ComputeBackendError.executionFailed(
                L("\(Self.solverBinary) failed (exit \(result.exitCode)).\(failureDetail)\nLog: \(localLogURL.path)\n\(OpenFOAMMeshPipeline.compactFailureOutput(tail.isEmpty ? result.standardOutput : tail))")
            )
        } catch {
            heartbeat.cancel()
            throw error
        }
    }

    func cancel(casePath: String) async throws {
        let mapping = try resolvedMapping()
        let remoteCase = try remoteCasePath(casePath: casePath, mapping: mapping)
        let command = Self.remoteCancelCommand(
            remoteCase: remoteCase,
            solver: Self.solverBinary,
            pidFileName: Self.pidFileName()
        )
        _ = try await compute.exec(command, workingDirectory: nil)
    }

    static func remoteSolverCommand(
        remoteCase: String,
        jobName: String,
        logFileName: String,
        pidFileName: String,
        solverThreads: Int = 0
    ) -> String {
        let requestedThreads = max(0, solverThreads)
        return """
        command -v \(solverBinary) >/dev/null 2>&1 || { echo 'ccx not found — install CalculiX (ccx) on the kernfield VM'; exit 127; }; \
        cd \(ShellQuoting.quote(remoteCase)) || exit 1; \
        test -f \(ShellQuoting.quote("\(jobName).inp")) || { echo 'job.inp missing — run mesh first'; exit 1; }; \
        rm -f \(ShellQuoting.quote(logFileName)) \(ShellQuoting.quote(pidFileName)); \
        available_threads=$(nproc 2>/dev/null || echo 1); \
        requested_threads=\(requestedThreads); \
        if [ "$requested_threads" -le 0 ]; then requested_threads=$((available_threads>2 ? available_threads-2 : 1)); fi; \
        if [ "$requested_threads" -gt "$available_threads" ]; then requested_threads=$available_threads; fi; \
        export OMP_NUM_THREADS="$requested_threads"; \
        \(threadEnvironmentFragment) \
        echo "Kernfield: CalculiX requested $OMP_NUM_THREADS OpenMP thread(s) of $available_threads available." >\(ShellQuoting.quote(logFileName)); \
        \(fasterDirectSolverFragment(inputFile: "\(jobName).inp", logFileName: logFileName)) \
        \(safeEquationSolverFragment(inputFile: "\(jobName).inp", logFileName: logFileName)) \
        stdbuf -oL -eL \(solverBinary) \(ShellQuoting.quote(jobName)) >>\(ShellQuoting.quote(logFileName)) 2>&1 & \
        echo $! >\(ShellQuoting.quote(pidFileName)); \
        wait $(cat \(ShellQuoting.quote(pidFileName))); \
        status=$?; \
        rm -f \(ShellQuoting.quote(pidFileName)); \
        echo "__KERNFIELD_EXIT__${status}"; \
        tail -n 20 \(ShellQuoting.quote(logFileName)) 2>/dev/null || true; \
        exit $status
        """
    }

    /// CalculiX sizes each phase from its own variables before it falls back
    /// to OMP_NUM_THREADS (stiffness assembly, result recovery, and the
    /// multithreaded SPOOLES/PARDISO factorisation). Setting all of them makes
    /// every phase use the requested threads regardless of how the
    /// distribution's ccx was built, instead of one core for some phases.
    static let threadEnvironmentVariables = [
        "NUMBER_OF_CPUS",
        "CCX_NPROC_STIFFNESS",
        "CCX_NPROC_RESULTS",
        "CCX_NPROC_EQUATION_SOLVER",
        "MKL_NUM_THREADS",
    ]

    static var threadEnvironmentFragment: String {
        "export " + threadEnvironmentVariables.map { "\($0)=\"$requested_threads\"" }.joined(separator: " ") + ";"
    }

    /// The Ubuntu ccx is linked with SPOOLES only. When the environment's ccx
    /// links PaStiX or Intel MKL (PARDISO), plain direct steps use those
    /// faster, multithreaded factorisations instead; steps that already chose
    /// the iterative solver for memory reasons stay as they are.
    static func fasterDirectSolverFragment(inputFile: String, logFileName: String) -> String {
        let input = ShellQuoting.quote(inputFile)
        let log = ShellQuoting.quote(logFileName)
        return "kf_ccx_libs=$(ldd \"$(command -v \(solverBinary))\" 2>/dev/null); kf_direct=''; "
            + "if printf '%s' \"$kf_ccx_libs\" | grep -qi pastix; then kf_direct=PASTIX; "
            + "elif printf '%s' \"$kf_ccx_libs\" | grep -qiE 'mkl|pardiso'; then kf_direct=PARDISO; fi; "
            + "if [ -n \"$kf_direct\" ]; then sed -i -e \"s/^\\*STATIC[[:space:]]*$/*STATIC, SOLVER=$kf_direct/\" -e \"s/^\\*FREQUENCY[[:space:]]*$/*FREQUENCY, SOLVER=$kf_direct/\" \(input); "
            + "echo \"Kernfield: ccx links $kf_direct; direct steps use it instead of SPOOLES.\" >>\(log); fi;"
    }

    /// The multithreaded SPOOLES factorisation returns wrong results on arm64
    /// without any message: the same cantilever deck gave 2.2, 10, 97 and 100 mm
    /// instead of 132.9 mm with 8 threads, a buckling factor of 0.97 instead of
    /// 5.41. One thread is exact, and so are the threaded stiffness assembly,
    /// result recovery and iterative solver. Needs `kf_direct` from
    /// `fasterDirectSolverFragment`.
    static func safeEquationSolverFragment(inputFile: String, logFileName: String) -> String {
        "case \"$(uname -m)\" in aarch64|arm64) "
            + "if [ -z \"$kf_direct\" ] && ! grep -qiE '^\\*.*SOLVER[[:space:]]*=[[:space:]]*ITERATIVE' \(ShellQuoting.quote(inputFile)); then "
            + "export CCX_NPROC_EQUATION_SOLVER=1; "
            + "echo 'Kernfield: SPOOLES factorises on one core, because its multithreaded version is unreliable on ARM.' >>\(ShellQuoting.quote(logFileName)); fi;; esac;"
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
        pkill -TERM -f \(ShellQuoting.quote(solver)) 2>/dev/null || true; \
        sleep 1; \
        pkill -KILL -f \(ShellQuoting.quote(solver)) 2>/dev/null || true; \
        echo cancelled
        """
    }

    static func missingSolverArtifacts(casePath: String, jobName: String) -> [String] {
        ["\(jobName).frd", logFileName()].filter { name in
            let url = URL(fileURLWithPath: casePath).appendingPathComponent(name)
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let size = attributes[.size] as? NSNumber else { return true }
            return size.intValue <= 0
        }
    }

    static func failureDetail(exitCode: Int32, output: String) -> String {
        let wasKilled = exitCode == 137 || output.contains("__KERNFIELD_EXIT__137")
        guard wasKilled else { return "" }
        return L(" The solver was killed during execution. If the VM ran out of memory, use a coarser mesh (for example 2 mm instead of 1 mm), regenerate job.inp, and try again. Large generated meshes now use CalculiX's iterative solver.")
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

    /// Prefer CalculiX step / increment lines; fall back to generic log heartbeat.
    /// Never read the whole log — full `String(contentsOf:)` over sshfs stalls ccx and freezes the UI.
    nonisolated static func ccxProgressHint(logURL: URL, tick: Int) -> String {
        let tail = OpenFOAMMeshPipeline.readLogTail(at: logURL, maxBytes: 8_192)
        if !tail.isEmpty {
            let lines = tail.split(whereSeparator: \.isNewline).map(String.init)
            for line in lines.reversed() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.localizedCaseInsensitiveContains("increment")
                    || trimmed.localizedCaseInsensitiveContains("step")
                    || trimmed.localizedCaseInsensitiveContains("factor=")
                    || trimmed.localizedCaseInsensitiveContains("using up to") {
                    let short = trimmed.count > 72 ? String(trimmed.prefix(72)) + "…" : trimmed
                    return short
                }
            }
        }
        return OpenFOAMMeshPipeline.logHeartbeatHint(at: logURL, tick: tick)
    }
}
