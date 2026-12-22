//
//  MultipassComputeBackend.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import Darwin

/// Load of this Mac, used for the compute status (and as the only telemetry
/// for container providers, whose VM Kernfield does not query).
struct HostRuntimeMetrics: Equatable, Sendable {
    var memoryUsedFraction: Double
    var memoryUsedGiB: Double = 0
    var memoryTotalGiB: Double = 0
    /// Share of all cores busy since the previous sample; nil on the first sample.
    var cpuPercent: Double? = nil
    var logicalCores: Int = ProcessInfo.processInfo.activeProcessorCount
    var sampledAt: Date
    /// Cumulative CPU ticks (busy, total) for the next delta.
    var cpuTicks: (busy: UInt64, total: UInt64)? = nil

    static func == (lhs: HostRuntimeMetrics, rhs: HostRuntimeMetrics) -> Bool {
        lhs.memoryUsedFraction == rhs.memoryUsedFraction && lhs.cpuPercent == rhs.cpuPercent && lhs.sampledAt == rhs.sampledAt
    }

    static func sample(previous: HostRuntimeMetrics? = nil) -> HostRuntimeMetrics {
        let total = ProcessInfo.processInfo.physicalMemory
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &stats) { statsPointer in
            statsPointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, intPointer, &count)
            }
        }
        var metrics = HostRuntimeMetrics(memoryUsedFraction: 0, sampledAt: Date())
        if result == KERN_SUCCESS, total > 0 {
            let pageSize = UInt64(vm_kernel_page_size)
            let freeBytes = UInt64(stats.free_count + stats.inactive_count) * pageSize
            let usedFraction = min(1, max(0, 1 - min(1, Double(freeBytes) / Double(total))))
            metrics.memoryUsedFraction = usedFraction
            metrics.memoryTotalGiB = Double(total) / 1_073_741_824
            metrics.memoryUsedGiB = usedFraction * metrics.memoryTotalGiB
        }
        if let ticks = cpuTicks() {
            metrics.cpuTicks = ticks
            if let old = previous?.cpuTicks, ticks.total > old.total {
                let busy = Double(ticks.busy &- old.busy)
                metrics.cpuPercent = min(100, max(0, 100 * busy / Double(ticks.total - old.total)))
            }
        }
        return metrics
    }

    /// Host-wide CPU ticks from HOST_CPU_LOAD_INFO (all cores summed).
    private static func cpuTicks() -> (busy: UInt64, total: UInt64)? {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &load) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let user = UInt64(load.cpu_ticks.0), system = UInt64(load.cpu_ticks.1)
        let idle = UInt64(load.cpu_ticks.2), nice = UInt64(load.cpu_ticks.3)
        return (user + system + nice, user + system + idle + nice)
    }
}

struct MultipassMount: Equatable, Identifiable, Sendable {
    var macPath: String
    var remotePath: String

    var id: String { "\(macPath)|\(remotePath)" }
}

struct MultipassVMInfo: Equatable, Sendable {
    var name: String
    var state: String
    var mounts: [MultipassMount]
}

/// Lightweight in-guest telemetry for the Compute status UI.
struct MultipassVMRuntimeMetrics: Equatable, Sendable {
    var cpuPercent: Double
    var memoryUsedMiB: Double
    var memoryTotalMiB: Double
    var coreCount: Int
    var busiestProcess: String
    var busiestProcessCPUPercent: Double
    var sampledAt: Date

    var memoryFraction: Double {
        guard memoryTotalMiB > 0 else { return 0 }
        return min(1, max(0, memoryUsedMiB / memoryTotalMiB))
    }
}

final class MultipassComputeBackend: ComputeBackend {
    let id = "multipass"
    let displayName = L("Multipass VM")

    private(set) var status: ComputeBackendStatus = .unknown
    private(set) var pathMapping: ComputePathMapping?
    private(set) var lastInfo: MultipassVMInfo?
    private(set) var lastRawOutput: String = ""
    private(set) var operationProgress: Double = 0
    private(set) var operationDetail: String = ""
    private(set) var runtimeMetrics: MultipassVMRuntimeMetrics?
    private(set) var runtimeMetricsError: String?
    private(set) var startedByKernfield = false

    private let settings: ComputeSettings
    private let runner: MultipassProcessRunning

    init(settings: ComputeSettings, runner: MultipassProcessRunning = MultipassProcessRunner()) {
        self.settings = settings
        self.runner = runner
        if let mapping = settings.pathMapping {
            pathMapping = mapping
        }
    }

    static func failureMessage(_ output: String, fallback: String) -> String {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if isServiceUnavailable(text) {
            return L("The Multipass system service is unreachable. The VM mount could not yet be checked. Kernfield attempts to restore the service when starting the VM; macOS may request an administrator password.") + "\n" + text
        }
        return text.isEmpty ? fallback : text
    }

    static func isServiceUnavailable(_ output: String) -> Bool {
        output.localizedCaseInsensitiveContains("cannot connect to the multipass socket")
    }

    func refreshStatus() async {
        let vmName = settings.vmName
        let result = await Task.detached { [runner] in
            runner.runMultipass(arguments: ["info", vmName, "--format", "json"])
        }.value

        lastRawOutput = result.output

        guard result.exitCode == 0 else {
            status = .unavailable(reason: Self.failureMessage(result.output, fallback: L("multipass info failed.")))
            settings.lastKnownState = "unavailable"
            return
        }

        if let info = Self.parseVMInfo(from: result.output) {
            apply(info: info)
        } else {
            status = .error(message: L("Could not parse multipass info JSON."))
        }
    }

    func start() async throws {
        await refreshStatus()
        let wasRunning = status.isReady
        status = .starting
        operationProgress = 0.08
        if Self.isServiceUnavailable(lastRawOutput) {
            operationDetail = L("Restoring Multipass system service…")
            do {
                try await Self.bootstrapSystemService()
            } catch {
                status = .error(message: error.localizedDescription)
                operationDetail = error.localizedDescription
                throw error
            }
            for attempt in 0..<8 {
                await refreshStatus()
                if !Self.isServiceUnavailable(lastRawOutput) { break }
                if attempt < 7 { try? await Task.sleep(nanoseconds: 250_000_000) }
            }
            guard !Self.isServiceUnavailable(lastRawOutput) else {
                let message = Self.failureMessage(lastRawOutput, fallback: L("Multipass service is still unavailable."))
                status = .error(message: message)
                operationDetail = message
                throw ComputeBackendError.notReady(message)
            }
            status = .starting
        }
        operationDetail = L("Requesting multipass start…")

        let vmName = settings.vmName
        try await runLongOperation(kind: "start", arguments: ["start", vmName])
        if !wasRunning { startedByKernfield = true }
        await refreshStatus()
        if status.isReady, !settings.macPath.isEmpty, !settings.remotePath.isEmpty {
            // Keep the configured working folder mounted after a VM restart.
            try await applyMount(macPath: settings.macPath, remotePath: settings.remotePath)
        }
        if status.isReady { try await waitUntilReachable() }
        operationProgress = 1
        operationDetail = L("VM start finished.")
    }

    /// "Running" does not mean that commands get through: for some seconds after
    /// a start, `multipass exec` can fail with "No route to host".
    private func waitUntilReachable(attempts: Int = 30) async throws {
        let vmName = settings.vmName
        var output = ""
        for attempt in 0..<attempts {
            let probe = await Task.detached { [runner] in
                runner.runMultipass(arguments: ["exec", vmName, "--", "true"], timeoutSeconds: 10)
            }.value
            if probe.exitCode == 0 { return }
            output = probe.output
            if attempt < attempts - 1 { try await Task.sleep(nanoseconds: 1_000_000_000) }
        }
        throw ComputeBackendError.notReady(Self.failureMessage(output, fallback: L("Multipass VM is not running.")))
    }

    /// Only called while starting the VM (from Start or a requested analysis).
    /// launchd owns the privileged daemon; macOS presents any administrator prompt.
    private static func bootstrapSystemService() async throws {
        let result = await Task.detached { () -> (Int32, String) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = [
                "-e",
                "do shell script \"/bin/launchctl bootstrap system /Library/LaunchDaemons/com.canonical.multipassd.plist\" with administrator privileges"
            ]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do {
                try process.run()
                let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                return (process.terminationStatus, output)
            } catch {
                return (-1, error.localizedDescription)
            }
        }.value
        guard result.0 == 0 else {
            throw ComputeBackendError.executionFailed(
                L("The Multipass system service could not be started.")
                    + (result.1.isEmpty ? "" : "\n" + result.1)
            )
        }
    }

    func stop() async throws {
        status = .stopping
        operationProgress = 0.1
        operationDetail = L("Requesting multipass stop…")

        let vmName = settings.vmName
        try await runLongOperation(kind: "stop", arguments: ["stop", vmName])
        startedByKernfield = false
        await refreshStatus()
        operationProgress = 1
        operationDetail = L("VM stop finished.")
    }

    /// An already-running VM may belong to the user or another tool. Only stop
    /// the VM automatically when this backend started it during this app session.
    func stopOnApplicationTerminationIfOwned() async {
        guard startedByKernfield else { return }
        try? await stop()
    }

    /// Replaces only the selected target inside the VM, leaving unrelated mounts alone.
    /// The caller owns the chosen host/guest paths; this method makes them real in Multipass.
    func applyMount(macPath: String, remotePath: String) async throws {
        let source = Self.sanitizedPath(macPath)
        let target = Self.sanitizedPath(remotePath)
        guard source.hasPrefix("/"), target.hasPrefix("/") else {
            throw ComputeBackendError.notReady(L("Mount paths must be absolute paths."))
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: source, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ComputeBackendError.notReady(L("Mac mount folder does not exist: \(source)"))
        }

        await refreshStatus()
        guard status.isReady else {
            throw ComputeBackendError.notReady(L("Start the Multipass VM before changing its mount."))
        }

        let vmName = settings.vmName
        let activeSolverCheck = await Task.detached { [runner] in
            runner.runMultipass(arguments: [
                "exec", vmName, "--", "bash", "-lc",
                "ps -eo comm= | grep -E '^(stdbuf|mpirun|mpiexec|ccx[^ ]*|gmsh[^ ]*|simpleFoam|pimpleFoam|potentialFoam|blockMesh|snappyHexMesh|surfaceFeatureExtract|decomposePar|reconstructPar|foamToVTK|checkMesh)$' || true"
            ])
        }.value
        guard activeSolverCheck.exitCode == 0 else {
            throw ComputeBackendError.executionFailed(
                activeSolverCheck.output.isEmpty
                    ? L("Could not verify whether a solver is still using the VM mount.")
                    : activeSolverCheck.output
            )
        }
        if !activeSolverCheck.output.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw ComputeBackendError.notReady(
                L("Cannot change the VM mount while a solver is running (\(activeSolverCheck.output.trimmingCharacters(in: .whitespacesAndNewlines))). Let the run finish or cancel it first; the current local case is preserved.")
            )
        }

        let currentAtTarget = lastInfo?.mounts.first(where: {
            Self.sanitizedPath($0.remotePath) == target
        })
        operationProgress = 0.15
        operationDetail = L("Updating VM mount and file permissions…")
        if currentAtTarget != nil {
            let unmount = await Task.detached { [runner] in
                runner.runMultipass(arguments: ["umount", "\(vmName):\(target)"])
            }.value
            lastRawOutput = unmount.output
            guard unmount.exitCode == 0 else {
                throw ComputeBackendError.executionFailed(
                    unmount.output.isEmpty ? L("multipass umount failed for \(target).") : unmount.output
                )
            }
        }

        operationProgress = 0.58
        operationDetail = L("Mounting case folder for the ubuntu user…")
        // The Mac account owns the shared files. Map it to Multipass's ubuntu
        // account so ccx can create logs and result files in the mounted case.
        let uidMap = "\(getuid()):1000"
        let gidMap = "\(getgid()):1000"
        let mount = await Task.detached { [runner] in
            runner.runMultipass(arguments: [
                "mount", "--uid-map", uidMap, "--uid-map", "0:0",
                "--gid-map", gidMap, "--gid-map", "0:0",
                source, "\(vmName):\(target)"
            ])
        }.value
        lastRawOutput = mount.output
        guard mount.exitCode == 0 else {
            throw ComputeBackendError.executionFailed(
                mount.output.isEmpty ? L("multipass mount failed for \(source).") : mount.output
            )
        }

        settings.macPath = source
        settings.remotePath = target
        await refreshStatus()
        guard let mounted = lastInfo?.mounts.first(where: {
            Self.sanitizedPath($0.macPath) == source && Self.sanitizedPath($0.remotePath) == target
        }) else {
            throw ComputeBackendError.executionFailed(L("Multipass did not report the new mount after applying it."))
        }
        pathMapping = ComputePathMapping(macRoot: mounted.macPath, remoteRoot: mounted.remotePath)
        operationProgress = 1
        operationDetail = L("Mounted \(source) in the VM.")
    }

    /// Clears leftover start/stop banners so mesh/solver progress is not overwritten.
    func clearOperationPresentation() {
        operationDetail = ""
        operationProgress = 0
    }

    /// Samples CPU/RAM and the busiest in-guest process without touching solver logs.
    func refreshRuntimeMetrics() async {
        guard status.isReady else {
            runtimeMetrics = nil
            runtimeMetricsError = nil
            return
        }
        let vmName = settings.vmName
        let script = """
        read _ u n s i w irq sirq st g gn < /proc/stat; total1=$((u+n+s+i+w+irq+sirq+st)); idle1=$((i+w)); sleep 1; read _ u n s i w irq sirq st g gn < /proc/stat; total2=$((u+n+s+i+w+irq+sirq+st)); idle2=$((i+w)); dt=$((total2-total1)); di=$((idle2-idle1)); cpu=$(awk -v dt=\"$dt\" -v di=\"$di\" 'BEGIN {if (dt>0) printf \"%.1f\", 100*(dt-di)/dt; else print \"0.0\"}'); mem=$(free -m | awk '/^Mem:/ {print $3 \"|\" $2}'); cores=$(nproc); proc=$(ps -eo comm=,%cpu= --sort=-%cpu | awk 'NR==1 {print $1 \"|\" $2}'); printf 'KERNFIELD_VM|%s|%s|%s|%s\\n' \"$cpu\" \"$mem\" \"$cores\" \"$proc\"
        """
        let result = await Task.detached { [runner] in
            runner.runMultipass(arguments: ["exec", vmName, "--", "bash", "-lc", script], timeoutSeconds: 12)
        }.value
        guard result.exitCode == 0, let metrics = Self.parseRuntimeMetrics(from: result.output) else {
            runtimeMetrics = nil
            runtimeMetricsError = result.exitCode == 0 ? L("VM load response could not be read.") : L("VM load request failed.")
            return
        }
        runtimeMetrics = metrics
        runtimeMetricsError = nil
    }

    func exec(_ command: String, workingDirectory: String?) async throws -> ComputeExecResult {
        try await exec(command, workingDirectory: workingDirectory, timeoutSeconds: nil)
    }

    func exec(_ command: String, workingDirectory: String?, timeoutSeconds: TimeInterval?) async throws -> ComputeExecResult {
        guard status.isReady else {
            throw ComputeBackendError.notReady(L("Multipass VM is not running."))
        }

        let vmName = settings.vmName
        var remoteCommand = command
        if let workingDirectory, !workingDirectory.isEmpty {
            remoteCommand = "cd \(ShellQuoting.quote(workingDirectory)) && \(command)"
        }

        let timeout = timeoutSeconds
        let result = await Task.detached { [runner] in
            runner.runMultipass(
                arguments: ["exec", vmName, "--", "bash", "-lc", remoteCommand],
                timeoutSeconds: timeout
            )
        }.value

        // Never retain multi‑MB OpenFOAM logs in the app process.
        lastRawOutput = Self.truncatedOutput(result.output, maxCharacters: 8_192)

        if result.exitCode == 124, let timeoutSeconds {
            throw ComputeBackendError.timedOut(
                L("multipass exec timed out after \(Int(timeoutSeconds))s.\n\(Self.truncatedOutput(result.output, maxCharacters: 2_000))")
            )
        }

        return ComputeExecResult(
            exitCode: result.exitCode,
            standardOutput: Self.truncatedOutput(result.output, maxCharacters: 32_768)
        )
    }

    func exec(_ command: String, workingDirectory: String?, timeoutSeconds: TimeInterval) async throws -> ComputeExecResult {
        try await exec(command, workingDirectory: workingDirectory, timeoutSeconds: Optional(timeoutSeconds))
    }

    static func truncatedOutput(_ text: String, maxCharacters: Int) -> String {
        guard text.count > maxCharacters else { return text }
        return "…\n" + String(text.suffix(maxCharacters))
    }

    private func runLongOperation(kind: String, arguments: [String]) async throws {
        let runner = self.runner
        let commandTask = Task.detached {
            runner.runMultipass(arguments: arguments)
        }

        let progressTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                tick += 1
                self.operationProgress = min(0.92, 0.1 + Double(tick) * 0.04)
                await self.refreshStatus()
                let state = self.settings.lastKnownState.isEmpty ? "…" : self.settings.lastKnownState
                self.operationDetail = L("Waiting for multipass \(kind)… (\(state))")
                if self.status.isReady && kind == "start" {
                    self.operationProgress = max(self.operationProgress, 0.85)
                }
            }
        }

        let result = await commandTask.value
        progressTask.cancel()

        lastRawOutput = result.output
        guard result.exitCode == 0 else {
            let message = Self.failureMessage(result.output, fallback: L("multipass \(kind) failed."))
            status = .error(message: message)
            operationDetail = message
            throw ComputeBackendError.executionFailed(message)
        }
    }

    func apply(info: MultipassVMInfo) {
        lastInfo = info
        settings.lastKnownState = info.state

        let normalized = info.state.lowercased()
        if normalized.contains("running") {
            status = .running
        } else if normalized.contains("stopped") {
            status = .stopped
        } else if normalized.contains("start") || normalized == "unknown" {
            // Multipass reports Unknown while a VM is booting.
            if status != .starting && status != .stopping {
                status = .unknown
            }
        } else {
            status = .unknown
        }

        let mounts = info.mounts.map { mount in
            MultipassMount(
                macPath: Self.sanitizedPath(mount.macPath),
                remotePath: Self.sanitizedPath(mount.remotePath)
            )
        }

        if mounts.isEmpty {
            pathMapping = settings.pathMapping
        } else if let matched = Self.preferredMount(for: settings.macPath, in: mounts) {
            // Prefer the live Multipass mount. Linux paths are case-sensitive; stale
            // Settings (e.g. kernfield-mac vs Kernfield-mac) break `cd` in the VM.
            settings.macPath = matched.macPath
            settings.remotePath = matched.remotePath
            pathMapping = ComputePathMapping(macRoot: matched.macPath, remoteRoot: matched.remotePath)
        } else if settings.macPath.isEmpty, let first = mounts.first {
            settings.macPath = first.macPath
            settings.remotePath = first.remotePath
            pathMapping = ComputePathMapping(macRoot: first.macPath, remoteRoot: first.remotePath)
        } else {
            pathMapping = settings.pathMapping
        }
    }

    /// Strip invisible/control characters that sometimes contaminate mount targets
    /// (e.g. U+2028 LINE SEPARATOR pasted into `multipass mount …`).
    static func sanitizedPath(_ path: String) -> String {
        let cleaned = path.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar)
                && scalar != "\u{2028}"
                && scalar != "\u{2029}"
                && scalar != "\u{FEFF}"
        }
        return String(String.UnicodeScalarView(cleaned))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func preferredMount(for macPath: String, in mounts: [MultipassMount]) -> MultipassMount? {
        let needle = sanitizedPath(macPath)
        guard !needle.isEmpty else { return mounts.first }

        if let exact = mounts.first(where: {
            sanitizedPath($0.macPath).caseInsensitiveCompare(needle) == .orderedSame
        }) {
            return exact
        }

        // Settings Mac root may be a parent/child of the live mount source.
        return mounts.first(where: { mount in
            let source = sanitizedPath(mount.macPath)
            return needle.hasPrefix(source + "/") || source.hasPrefix(needle + "/")
        })
    }

    static func parseVMInfo(from output: String) -> MultipassVMInfo? {
        guard let data = output.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let info = root["info"] as? [String: Any] else {
            return nil
        }

        for (name, value) in info {
            guard let details = value as? [String: Any] else { continue }
            let state = details["state"] as? String ?? ""
            var mounts: [MultipassMount] = []

            if let mountDict = details["mounts"] as? [String: Any] {
                for (targetPath, mountValue) in mountDict {
                    guard let mount = mountValue as? [String: Any],
                          let sourcePath = mount["source_path"] as? String,
                          !sourcePath.isEmpty else {
                        continue
                    }
                    mounts.append(
                        MultipassMount(
                            macPath: sanitizedPath(sourcePath),
                            remotePath: sanitizedPath(targetPath)
                        )
                    )
                }
            }

            mounts.sort { $0.macPath.localizedCaseInsensitiveCompare($1.macPath) == .orderedAscending }
            return MultipassVMInfo(name: name, state: state, mounts: mounts)
        }

        return nil
    }

    static func parseRuntimeMetrics(from output: String, now: Date = Date()) -> MultipassVMRuntimeMetrics? {
        guard let line = output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("KERNFIELD_VM|") }) else {
            return nil
        }
        let fields = line.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard fields.count >= 7,
              let cpu = Double(fields[1]),
              let used = Double(fields[2]),
              let total = Double(fields[3]),
              let cores = Int(fields[4]),
              let busiestCPU = Double(fields[6]) else { return nil }
        return MultipassVMRuntimeMetrics(
            cpuPercent: cpu,
            memoryUsedMiB: used,
            memoryTotalMiB: total,
            coreCount: cores,
            busiestProcess: fields[5],
            busiestProcessCPUPercent: busiestCPU,
            sampledAt: now
        )
    }
}

protocol MultipassProcessRunning: Sendable {
    func runMultipass(arguments: [String], timeoutSeconds: TimeInterval?) -> (output: String, exitCode: Int32)
}

extension MultipassProcessRunning {
    func runMultipass(arguments: [String]) -> (output: String, exitCode: Int32) {
        runMultipass(arguments: arguments, timeoutSeconds: nil)
    }
}

struct MultipassProcessRunner: MultipassProcessRunning {
    /// Soft cap so a runaway remote command cannot balloon the Mac process.
    var maxCapturedBytes: Int = 512_000

    func runMultipass(arguments: [String], timeoutSeconds: TimeInterval?) -> (output: String, exitCode: Int32) {
        guard let executable = MultipassExecutable.resolve() else {
            return (
                L("multipass was not found. Install Multipass or ensure it exists at /usr/local/bin/multipass or /opt/homebrew/bin/multipass."),
                127
            )
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments

        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = MultipassExecutable.enrichedPATH()
        process.environment = environment

        // Separate pipes + concurrent reads avoid the classic waitUntilExit deadlock
        // when multipass writes a lot of progress text to stdout/stderr.
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutHandle = stdoutPipe.fileHandleForReading
        let stderrHandle = stderrPipe.fileHandleForReading
        let maxBytes = maxCapturedBytes

        do {
            try process.run()
            KernfieldManagedProcessRegistry.shared.register(process)
            defer { KernfieldManagedProcessRegistry.shared.unregister(process) }

            let group = DispatchGroup()
            var stdoutData = Data()
            var stderrData = Data()

            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                stdoutData = Self.readCapped(from: stdoutHandle, maxBytes: maxBytes)
                group.leave()
            }

            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                stderrData = Self.readCapped(from: stderrHandle, maxBytes: maxBytes)
                group.leave()
            }

            if let timeoutSeconds, timeoutSeconds > 0 {
                let deadline = DispatchTime.now() + timeoutSeconds
                while process.isRunning {
                    if DispatchTime.now() > deadline {
                        process.terminate()
                        // Give pipes a moment to drain after SIGTERM.
                        _ = group.wait(timeout: .now() + 2)
                        let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
                        let stderr = String(data: stderrData, encoding: .utf8) ?? ""
                        let combined = [stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n")
                        let message = L("Timed out after \(Int(timeoutSeconds))s.\n\(combined)")
                        return (message, 124)
                    }
                    Thread.sleep(forTimeInterval: 0.2)
                }
                group.wait()
            } else {
                process.waitUntilExit()
                group.wait()
            }

            let stdout = String(data: stdoutData, encoding: .utf8) ?? ""
            let stderr = String(data: stderrData, encoding: .utf8) ?? ""
            let combined: String
            if stdout.isEmpty {
                combined = stderr
            } else if stderr.isEmpty {
                combined = stdout
            } else {
                combined = stdout + "\n" + stderr
            }
            return (combined, process.terminationStatus)
        } catch {
            return (error.localizedDescription, -1)
        }
    }

    /// Reads a pipe but keeps only the trailing `maxBytes` (discards the head).
    static func readCapped(from handle: FileHandle, maxBytes: Int) -> Data {
        var ring = Data()
        var truncated = false
        while true {
            let chunk = handle.readData(ofLength: 65_536)
            if chunk.isEmpty { break }
            ring.append(chunk)
            if ring.count > maxBytes {
                truncated = true
                ring = ring.suffix(maxBytes)
            }
        }
        if truncated {
            var prefix = Data("…[output truncated]\n".utf8)
            prefix.append(ring)
            return prefix
        }
        return ring
    }
}
