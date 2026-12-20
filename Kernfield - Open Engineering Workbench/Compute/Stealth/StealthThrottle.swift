//
//  StealthThrottle.swift
//  Kernfield - Open Engineering Workbench
//
//  Applies the regulator's CPU share to the environment the solvers run in.
//  OpenFOAM and CalculiX run inside a Linux container or VM, not as Mac
//  processes, so the throttle acts there:
//
//  • Docker Desktop / Colima: a live CPU quota on Kernfield's container
//    (`docker update --cpus`). The kernel's CFS scheduler enforces it; nothing
//    restarts, and running solves simply proceed more slowly.
//  • Multipass: a duty cycle inside the VM. Solver processes are paused with
//    SIGSTOP and resumed with SIGCONT, a few seconds each, never killed.
//
//  Both are undone completely when stealth mode ends, before Kernfield quits,
//  and (after a crash) on the next launch.
//

import Foundation

/// What the throttle last changed, persisted so it can be undone after a crash.
struct StealthPendingRestore: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case docker, multipass }
    var kind: Kind
    /// Docker context, or the Multipass VM name.
    var target: String
    var container: String?
    /// The container's own `NanoCpus` before throttling (0 = unlimited).
    var originalNanoCPUs: Int64?
    /// CPUs the engine offers; used to lift the quota when it was unlimited.
    var engineCPUs: Double?
}

enum StealthThrottlePlan {
    /// Process names (Linux `comm`, max. 15 characters) of compute-heavy
    /// tools. MPI launchers (`mpirun`, `orted`, `prterun`) keep running so
    /// they never see a stalled child; only the ranks themselves pause.
    static let solverProcessPattern =
        "^(foamRun|foamMultiRun|simpleFoam|pimpleFoam|potentialFoam|icoFoam|buoyant|rhoSimpleFoam|rhoPimpleFoam|"
        + "blockMesh|snappyHexMesh|surfaceFeature|extrudeMesh|decomposePar|reconstructPar|redistributePar|"
        + "checkMesh|foamToVTK|ccx|gmsh)"

    /// CPU limit for `docker update --cpus`, rounded to 0.05 CPUs.
    static func dockerCPULimit(share: Double, baseCPUs: Double) -> Double {
        let base = max(0.1, baseCPUs)
        let raw = min(1, max(0, share)) * base
        let rounded = (raw * 20).rounded() / 20
        return min(base, max(0.1, rounded))
    }

    static func cpuArgument(_ cpus: Double) -> String {
        String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), cpus)
    }

    /// `docker update` invocations that undo the throttle exactly. An
    /// originally unlimited container gets the full engine first, then its
    /// quota removed (`--cpus 0` would leave the last limit in place).
    static func dockerRestoreArguments(container: String, originalNanoCPUs: Int64, engineCPUs: Double) -> [[String]] {
        if originalNanoCPUs > 0 {
            return [["update", "--cpus", cpuArgument(Double(originalNanoCPUs) / 1e9), container]]
        }
        return [
            ["update", "--cpus", cpuArgument(max(0.1, engineCPUs)), container],
            ["update", "--cpu-quota", "-1", container],
        ]
    }

    /// Running and paused seconds per duty-cycle period.
    static func dutyCycle(share: Double, period: TimeInterval) -> (run: TimeInterval, pause: TimeInterval) {
        let share = min(1, max(0, share))
        let run = (period * share * 10).rounded() / 10
        return (run, max(0, period - run))
    }

    static func multipassSignalCommand(_ signal: String) -> String {
        "pkill -\(signal) \(ShellQuoting.quote(solverProcessPattern)) 2>/dev/null; true"
    }
}

/// Runs short host commands (docker, multipass) with a timeout.
enum StealthCommandRunner {
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 20) async -> (exitCode: Int32, output: String) {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            var environment = ProcessInfo.processInfo.environment
            environment["PATH"] = MultipassExecutable.enrichedPATH(pathEnvironment: environment["PATH"])
            process.environment = environment
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do { try process.run() } catch { return (127, error.localizedDescription) }
            KernfieldManagedProcessRegistry.shared.register(process)
            defer { KernfieldManagedProcessRegistry.shared.unregister(process) }
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            // The commands print a few lines at most, far below a pipe's buffer.
            let data = (try? pipe.fileHandleForReading.readToEnd()) ?? Data()
            return (process.terminationStatus, String(decoding: data, as: UTF8.self))
        }.value
    }
}

/// Live CPU quota on Kernfield's Docker container.
final class DockerStealthThrottle {
    let docker: String
    let context: String
    let container: String
    private var original: (nano: Int64, engine: Double)?
    private var appliedCPUs: Double?

    init(docker: String, context: String, container: String) {
        self.docker = docker
        self.context = context
        self.container = container
    }

    var appliedCPULimit: Double? { appliedCPUs }

    /// Applies `share`; returns the restore record on the first change.
    func apply(share: Double) async -> StealthPendingRestore? {
        var record: StealthPendingRestore?
        if original == nil {
            let inspect = await run(["container", "inspect", "-f", "{{.HostConfig.NanoCpus}}", container])
            let info = await run(["info", "-f", "{{.NCPU}}"])
            guard inspect.exitCode == 0, info.exitCode == 0,
                  let nano = Int64(inspect.output.trimmingCharacters(in: .whitespacesAndNewlines)),
                  let engine = Double(info.output.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            original = (nano, engine)
            record = StealthPendingRestore(kind: .docker, target: context, container: container,
                                           originalNanoCPUs: nano, engineCPUs: engine)
        }
        guard let original else { return record }
        let base = original.nano > 0 ? Double(original.nano) / 1e9 : original.engine
        let cpus = StealthThrottlePlan.dockerCPULimit(share: share, baseCPUs: base)
        guard cpus != appliedCPUs else { return record }
        let result = await run(["update", "--cpus", StealthThrottlePlan.cpuArgument(cpus), container])
        if result.exitCode == 0 { appliedCPUs = cpus }
        return record
    }

    func restore() async {
        guard let original else { return }
        await Self.restore(docker: docker, context: context, container: container,
                           originalNanoCPUs: original.nano, engineCPUs: original.engine)
        self.original = nil
        appliedCPUs = nil
    }

    static func restore(docker: String, context: String, container: String, originalNanoCPUs: Int64, engineCPUs: Double) async {
        for arguments in StealthThrottlePlan.dockerRestoreArguments(container: container, originalNanoCPUs: originalNanoCPUs, engineCPUs: engineCPUs) {
            _ = await StealthCommandRunner.run(docker, ["--context", context] + arguments)
        }
    }

    private func run(_ arguments: [String]) async -> (exitCode: Int32, output: String) {
        await StealthCommandRunner.run(docker, ["--context", context] + arguments)
    }
}

/// Duty cycle (SIGSTOP/SIGCONT) on solver processes inside the Multipass VM.
final class MultipassStealthThrottle {
    let multipass: String
    let vmName: String
    static let period: TimeInterval = 10
    private var share = 1.0
    private var cycleTask: Task<Void, Never>?

    init(multipass: String, vmName: String) {
        self.multipass = multipass
        self.vmName = vmName
    }

    var currentShare: Double { share }

    func apply(share newShare: Double) -> StealthPendingRestore? {
        share = newShare
        guard cycleTask == nil else { return nil }
        cycleTask = Task { [weak self] in await self?.cycle() }
        return StealthPendingRestore(kind: .multipass, target: vmName)
    }

    func restore() async {
        // Wait for the cycle to finish its own SIGCONT, so a SIGSTOP still in
        // flight cannot land after the final resume below.
        let task = cycleTask
        cycleTask = nil
        task?.cancel()
        await task?.value
        await Self.resume(multipass: multipass, vmName: vmName)
    }

    static func resume(multipass: String, vmName: String) async {
        _ = await StealthCommandRunner.run(multipass, ["exec", vmName, "--", "bash", "-c", StealthThrottlePlan.multipassSignalCommand("CONT")])
    }

    private func cycle() async {
        while !Task.isCancelled {
            let phases = StealthThrottlePlan.dutyCycle(share: share, period: Self.period)
            if phases.pause < 0.2 {
                try? await Task.sleep(for: .seconds(Self.period))
                continue
            }
            try? await Task.sleep(for: .seconds(phases.run))
            guard !Task.isCancelled else { break }
            _ = await signal("STOP")
            try? await Task.sleep(for: .seconds(phases.pause))
            // Resume even when cancelled, so nothing stays paused.
            _ = await signal("CONT")
        }
    }

    private func signal(_ name: String) async -> Int32 {
        await StealthCommandRunner.run(multipass, ["exec", vmName, "--", "bash", "-c", StealthThrottlePlan.multipassSignalCommand(name)]).exitCode
    }
}
