import Foundation

enum DockerExecutable {
    static func resolve() -> URL? {
        let paths = [
            NSHomeDirectory() + "/.docker/bin/docker",
            "/opt/homebrew/bin/docker", "/usr/local/bin/docker",
            "/Applications/Docker.app/Contents/Resources/bin/docker"
        ]
        return paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }).map { URL(fileURLWithPath: $0) }
    }
}

enum ColimaExecutable {
    static func resolve() -> URL? {
        ["/opt/homebrew/bin/colima", "/usr/local/bin/colima"]
            .first(where: { FileManager.default.isExecutableFile(atPath: $0) })
            .map { URL(fileURLWithPath: $0) }
    }
}

/// Runs commands only in Kernfield's marked container. The same backend
/// serves Docker Desktop and Kernfield's Colima profile; only the Docker
/// context differs.
final class DockerComputeBackend: ComputeBackend {
    var id: String { settings.provider.rawValue }
    var displayName: String { settings.provider.title }
    private(set) var status: ComputeBackendStatus = .unknown
    private(set) var pathMapping: ComputePathMapping?
    private let settings: ComputeSettings
    private var container: String { KernfieldToolchainManager.container }

    init(settings: ComputeSettings) {
        self.settings = settings
        pathMapping = settings.pathMapping
    }

    func refreshStatus() async {
        guard DockerExecutable.resolve() != nil else {
            status = .unavailable(reason: engineMissingMessage)
            return
        }
        let result = await run(["container", "inspect", "-f", "{{index .Config.Labels \"org.kernfield.managed\"}}|{{.State.Running}}", container])
        if result.exitCode != 0 { status = .stopped; return }
        let parts = result.output.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "|")
        guard parts.first == "true" else {
            status = .unavailable(reason: L("The container name is owned by another application."))
            return
        }
        status = parts.last == "true" ? .running : .stopped
    }

    func start() async throws {
        guard DockerExecutable.resolve() != nil else { throw ComputeBackendError.missingToolchain(engineMissingMessage) }
        if settings.provider == .colima {
            try await startColimaProfileIfNeeded()
        }
        let inspect = await run(["container", "inspect", "-f", "{{index .Config.Labels \"org.kernfield.managed\"}}", container])
        guard inspect.exitCode == 0 else { throw ComputeBackendError.notReady(L("Install the Kernfield compute environment in Settings first.")) }
        guard inspect.output.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
            throw ComputeBackendError.notReady(L("The container name is owned by another application."))
        }
        let result = await run(["start", container])
        guard result.exitCode == 0 else { throw ComputeBackendError.executionFailed(result.output) }
        await refreshStatus()
    }

    func stop() async throws {
        guard status.isReady else { return }
        let result = await run(["stop", container])
        guard result.exitCode == 0 else { throw ComputeBackendError.executionFailed(result.output) }
        await refreshStatus()
    }

    static let execEnvironment = ["-e", "OMPI_ALLOW_RUN_AS_ROOT=1", "-e", "OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1"]

    func exec(_ command: String, workingDirectory: String?) async throws -> ComputeExecResult {
        guard status.isReady else { throw ComputeBackendError.notReady(L("Start the Kernfield compute container first.")) }
        let shell = (workingDirectory.map { "cd \(ShellQuoting.quote($0)) && " } ?? "") + command
        // The container runs as root; Open MPI refuses that unless allowed explicitly.
        let result = await run(["exec"] + Self.execEnvironment + [container, "bash", "-lc", shell])
        return .init(exitCode: result.exitCode, standardOutput: result.output)
    }

    func applyMount(macPath: String, remotePath: String) async throws {
        guard !status.isReady else { throw ComputeBackendError.notReady(L("Stop the compute container before changing its mount.")) }
        guard !macPath.isEmpty, remotePath.hasPrefix("/") else { throw ComputeBackendError.notReady(L("Choose an absolute local and container path.")) }
        let owned = await run(["container", "inspect", "-f", "{{index .Config.Labels \"org.kernfield.managed\"}}", container])
        guard owned.exitCode == 0, owned.output.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
            throw ComputeBackendError.notReady(L("Install a Kernfield-owned container first."))
        }
        let image = await run(["image", "inspect", "-f", "{{index .Config.Labels \"org.kernfield.managed\"}}", KernfieldToolchainManager.image])
        guard image.exitCode == 0, image.output.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
            throw ComputeBackendError.notReady(L("The Kernfield compute image is missing or not owned by Kernfield."))
        }
        let removed = await run(["rm", container])
        guard removed.exitCode == 0 else { throw ComputeBackendError.executionFailed(removed.output) }
        let created = await run(["create", "--shm-size", KernfieldToolchainManager.sharedMemorySize, "--name", container,
                                 "--label", "org.kernfield.managed=true"]
                                + KernfieldToolchainManager.containerResourceArguments(settings: settings)
                                + ["--mount", "type=bind,source=\(macPath),target=\(remotePath)",
                                   KernfieldToolchainManager.image])
        guard created.exitCode == 0 else { throw ComputeBackendError.executionFailed(created.output) }
        settings.macPath = macPath
        settings.remotePath = remotePath
        pathMapping = .init(macRoot: macPath, remoteRoot: remotePath)
    }

    /// Stops Kernfield's container and, with Colima, Kernfield's own VM profile.
    /// It runs in a detached shell so quitting does not wait for the VM to shut
    /// down (~10–20 s). Docker Desktop itself is never stopped, and a container
    /// with Kernfield's name that another application owns is left alone.
    func stopOnApplicationTermination() async {
        await refreshStatus()
        let script = Self.terminationStopScript(
            docker: status == .running ? DockerExecutable.resolve()?.path : nil,
            dockerContext: settings.provider.dockerContext,
            container: container,
            colima: settings.provider == .colima ? ColimaExecutable.resolve()?.path : nil,
            colimaProfile: ComputeProvider.colimaProfile
        )
        guard let script else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // The subshell is reparented to launchd and outlives the app. It is not
        // registered with KernfieldManagedProcessRegistry, which kills its
        // processes on quit.
        process.arguments = ["-c", "(\(script)) >/dev/null 2>&1 &"]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
        process.environment = environment
        try? process.run()
        process.waitUntilExit()
    }

    static func terminationStopScript(
        docker: String?,
        dockerContext: String,
        container: String,
        colima: String?,
        colimaProfile: String
    ) -> String? {
        var steps: [String] = []
        if let docker {
            steps.append("\(ShellQuoting.quote(docker)) --context \(ShellQuoting.quote(dockerContext)) stop -t 10 \(ShellQuoting.quote(container))")
        }
        if let colima {
            steps.append("\(ShellQuoting.quote(colima)) stop --profile \(ShellQuoting.quote(colimaProfile))")
        }
        return steps.isEmpty ? nil : steps.joined(separator: "; ")
    }

    /// After a reboot the Colima VM is stopped; start it with its stored size.
    private func startColimaProfileIfNeeded() async throws {
        guard let colima = ColimaExecutable.resolve() else {
            throw ComputeBackendError.missingToolchain(L("Colima is not installed. Use Settings → Install / remove compute tools."))
        }
        let profile = ComputeProvider.colimaProfile
        let status = await Self.runProcess(colima, ["status", "--profile", profile])
        guard status.exitCode != 0 else { return }
        let started = await Self.runProcess(colima, ["start", "--profile", profile])
        guard started.exitCode == 0 else { throw ComputeBackendError.executionFailed(started.output) }
    }

    private var engineMissingMessage: String {
        settings.provider == .colima
            ? L("The Docker CLI for Colima is not installed. Use Settings → Install / remove compute tools.")
            : L("Docker Desktop is not installed.")
    }

    private func run(_ arguments: [String]) async -> (exitCode: Int32, output: String) {
        guard let executable = DockerExecutable.resolve() else { return (127, L("Docker CLI is unavailable.")) }
        return await Self.runProcess(executable, ["--context", settings.provider.dockerContext] + arguments)
    }

    /// Runs a short host command, logging to a file so large output cannot
    /// fill a pipe and block the child process.
    private static func runProcess(_ executable: URL, _ arguments: [String]) async -> (exitCode: Int32, output: String) {
        await Task.detached {
            let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-docker-\(UUID().uuidString).log")
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
            defer { try? FileManager.default.removeItem(at: logURL) }
            do {
                let handle = try FileHandle(forWritingTo: logURL)
                defer { try? handle.close() }
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                // Apps start with a minimal PATH; Colima needs Homebrew's limactl.
                var environment = ProcessInfo.processInfo.environment
                environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (environment["PATH"] ?? "/usr/bin:/bin")
                process.environment = environment
                process.standardOutput = handle
                process.standardError = handle
                try process.run()
                KernfieldManagedProcessRegistry.shared.register(process)
                process.waitUntilExit()
                KernfieldManagedProcessRegistry.shared.unregister(process)
                return (process.terminationStatus, (try? String(contentsOf: logURL, encoding: .utf8)) ?? "")
            } catch { return (1, error.localizedDescription) }
        }.value
    }
}
