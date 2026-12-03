import Foundation

enum ComputeCapabilityState: String, Sendable {
    case available, missing, unavailable
}

struct ComputeCapability: Identifiable, Sendable {
    var id: String
    var title: String
    var state: ComputeCapabilityState
    var detail: String
}

struct ComputeEnvironmentReport: Sendable {
    var provider: ComputeProvider
    var operatingSystem: String
    var architecture: String
    var logicalCores: Int
    var memoryGiB: Double
    var freeDiskGiB: Double?
    var capabilities: [ComputeCapability]

    var missingRequiredTools: [ComputeToolchainTool] {
        capabilities.compactMap { capability in
            guard capability.state == .missing else { return nil }
            switch capability.id {
            case "multipass": return provider == .multipass ? .multipass : nil
            case "docker": return provider.usesDocker ? .docker : nil
            case "colima": return provider == .colima ? .colima : nil
            case "openfoam": return .openFOAM
            case "gmsh": return .gmsh
            case "ccx": return .calculiX
            default: return nil
            }
        }
    }
}

/// Read-only discovery. It never creates a VM, installs packages, changes an
/// existing environment or starts a solver. The assistant can therefore give a
/// useful first-run recommendation without taking ownership of user setups.
enum ComputeEnvironmentDiscovery {
    static func inspect(settings: ComputeSettings, backend: any ComputeBackend) async -> ComputeEnvironmentReport {
        let process = ProcessInfo.processInfo
        let fileManager = FileManager.default
        let root = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let free = values?.volumeAvailableCapacityForImportantUsage.map { Double($0) / 1_073_741_824 }
        var capabilities: [ComputeCapability] = []

        let multipassPath = MultipassExecutable.resolve()
        capabilities.append(.init(
            id: "multipass", title: L("Managed Linux · Multipass"),
            state: multipassPath == nil ? .missing : .available,
            detail: multipassPath ?? L("Not found on this Mac")
        ))
        let dockerPath = DockerExecutable.resolve()?.path
        capabilities.append(.init(id: "docker", title: L("Docker CLI"), state: dockerPath == nil ? .missing : .available, detail: dockerPath ?? L("Not found")))
        let colimaPath = ColimaExecutable.resolve()?.path
        capabilities.append(.init(id: "colima", title: L("Colima"), state: colimaPath == nil ? .missing : .available, detail: colimaPath ?? L("Not found")))
        for (id, title, candidates) in [
            ("podman", L("Podman"), ["/usr/local/bin/podman", "/opt/homebrew/bin/podman"]),
            ("ssh", L("Remote compute · SSH"), ["/usr/bin/ssh"])
        ] {
            let path = candidates.first(where: { fileManager.isExecutableFile(atPath: $0) })
            capabilities.append(.init(id: id, title: title, state: path == nil ? .missing : .available, detail: path ?? L("Not found")))
        }

        if backend.status.isReady {
            let remoteTools = await inspectRemoteTools(using: backend, bootstrap: settings.environmentBootstrapPath)
            capabilities.append(contentsOf: remoteTools)
        } else {
            capabilities.append(contentsOf: [
                .init(id: "openfoam", title: L("OpenFOAM"), state: .unavailable, detail: L("Start a managed environment to inspect")),
                .init(id: "gmsh", title: "gmsh", state: .unavailable, detail: L("Start a managed environment to inspect")),
                .init(id: "ccx", title: L("CalculiX · ccx"), state: .unavailable, detail: L("Start a managed environment to inspect"))
            ])
        }

        return ComputeEnvironmentReport(
            provider: settings.provider,
            operatingSystem: process.operatingSystemVersionString,
            architecture: architecture(),
            logicalCores: process.activeProcessorCount,
            memoryGiB: Double(process.physicalMemory) / 1_073_741_824,
            freeDiskGiB: free,
            capabilities: capabilities
        )
    }

    private static func inspectRemoteTools(using backend: any ComputeBackend, bootstrap: String) async -> [ComputeCapability] {
        let source = bootstrap.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = source.isEmpty ? "" : "[ -f \(ShellQuoting.quote(source)) ] && . \(ShellQuoting.quote(source)); "
        do {
            let result = try await backend.exec(prefix + "for x in blockMesh simpleFoam gmsh ccx; do command -v \"$x\" >/dev/null && printf '%s:yes\\n' \"$x\" || printf '%s:no\\n' \"$x\"; done", workingDirectory: nil, timeoutSeconds: 12)
            let found = Dictionary(uniqueKeysWithValues: result.standardOutput.split(separator: "\n").compactMap { line -> (String, Bool)? in
                let pair = line.split(separator: ":", maxSplits: 1)
                guard pair.count == 2 else { return nil }
                return (String(pair[0]), pair[1] == "yes")
            })
            return [
                .init(id: "openfoam", title: L("OpenFOAM"), state: found["blockMesh"] == true && found["simpleFoam"] == true ? .available : .missing, detail: found["blockMesh"] == true && found["simpleFoam"] == true ? L("blockMesh and simpleFoam available") : L("blockMesh or simpleFoam missing")),
                .init(id: "gmsh", title: "gmsh", state: found["gmsh"] == true ? .available : .missing, detail: found["gmsh"] == true ? L("Available in compute environment") : L("Missing in compute environment")),
                .init(id: "ccx", title: L("CalculiX · ccx"), state: found["ccx"] == true ? .available : .missing, detail: found["ccx"] == true ? L("Available in compute environment") : L("Missing in compute environment"))
            ]
        } catch {
            return [
                .init(id: "openfoam", title: L("OpenFOAM"), state: .unavailable, detail: error.localizedDescription),
                .init(id: "gmsh", title: "gmsh", state: .unavailable, detail: L("Could not inspect")),
                .init(id: "ccx", title: L("CalculiX · ccx"), state: .unavailable, detail: L("Could not inspect"))
            ]
        }
    }

    private static func architecture() -> String {
        #if arch(arm64)
        return "ARM64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return L("Unknown")
        #endif
    }
}
