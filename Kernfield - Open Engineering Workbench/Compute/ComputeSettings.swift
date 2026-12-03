//
//  ComputeSettings.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation
import Observation

enum ComputeProvider: String, CaseIterable, Identifiable, Sendable {
    /// Ubuntu VM managed by Multipass (OpenFOAM 13 packages exist for amd64 and arm64).
    case multipass
    /// Container in Docker Desktop.
    case docker
    /// Container in a Kernfield-owned Colima VM (free, open source; native arm64 on Apple silicon).
    case colima

    var id: String { rawValue }

    var title: String {
        switch self {
        case .multipass: return L("Multipass VM")
        case .docker: return L("Docker Desktop container")
        case .colima: return L("Colima container")
        }
    }

    /// Docker CLI-based providers share `DockerComputeBackend`.
    var usesDocker: Bool { self != .multipass }

    /// Docker context of the engine. Colima names it after its profile.
    var dockerContext: String { self == .colima ? "colima-\(Self.colimaProfile)" : "desktop-linux" }

    /// Colima profile owned by Kernfield; never the user's default profile.
    static let colimaProfile = "kernfield"

    /// Whether Kernfield sizes the environment itself. Docker Desktop keeps
    /// its own VM size, so only the container's CPU share is limited there.
    var sizesVirtualMachine: Bool { self != .docker }

    /// Recommended provider for this Mac.
    static func recommended(for host: HostHardware) -> ComputeProvider {
        host.isAppleSilicon ? .colima : .multipass
    }
}

/// User-facing compute configuration (VM / mounts). Belongs to the compute layer, not CFD UI.
@Observable
final class ComputeSettings {
    enum Keys {
        static let vmName = "Kernfield.compute.vmName"
        static let macPath = "Kernfield.compute.macPath"
        static let archivePath = "Kernfield.compute.archivePath"
        static let remotePath = "Kernfield.compute.remotePath"
        static let lastKnownState = "Kernfield.compute.lastKnownState"
        static let environmentBootstrapPath = "Kernfield.compute.environmentBootstrapPath"
        static let provider = "Kernfield.compute.provider"
        static let resourceMode = "Kernfield.compute.resourceMode"
        static let manualCPUs = "Kernfield.compute.manualCPUs"
        static let manualMemoryGiB = "Kernfield.compute.manualMemoryGiB"
        static let manualDiskGiB = "Kernfield.compute.manualDiskGiB"
        static let usesVMLocalWorkingCopy = "Kernfield.compute.usesVMLocalWorkingCopy"
        static let stopEnvironmentOnQuit = "Kernfield.compute.stopEnvironmentOnQuit"
    }

    static let defaultVMName = "kernfield"
    static let defaultEnvironmentBootstrapPath = "/opt/openfoam13/etc/bashrc"
    private let defaultsStore: UserDefaults

    var vmName: String {
        didSet { defaultsStore.set(vmName, forKey: Keys.vmName) }
    }

    var macPath: String {
        didSet { defaultsStore.set(macPath, forKey: Keys.macPath) }
    }

    var remotePath: String {
        didSet { defaultsStore.set(remotePath, forKey: Keys.remotePath) }
    }

    /// Persistent storage for completed cases; active solver files stay on local storage.
    var archivePath: String {
        didSet { defaultsStore.set(archivePath, forKey: Keys.archivePath) }
    }

    var lastKnownState: String {
        didSet { defaultsStore.set(lastKnownState, forKey: Keys.lastKnownState) }
    }

    /// Optional shell file sourced before solver commands (e.g. OpenFOAM bashrc). Empty = auto.
    var environmentBootstrapPath: String {
        didSet { defaultsStore.set(environmentBootstrapPath, forKey: Keys.environmentBootstrapPath) }
    }
    var provider: ComputeProvider { didSet { defaultsStore.set(provider.rawValue, forKey: Keys.provider) } }

    /// Automatic sizing from the Mac's hardware, or the manual values below.
    var resourceMode: ComputeResourceMode { didSet { defaultsStore.set(resourceMode.rawValue, forKey: Keys.resourceMode) } }
    var manualCPUs: Int { didSet { defaultsStore.set(manualCPUs, forKey: Keys.manualCPUs) } }
    var manualMemoryGiB: Int { didSet { defaultsStore.set(manualMemoryGiB, forKey: Keys.manualMemoryGiB) } }
    var manualDiskGiB: Int { didSet { defaultsStore.set(manualDiskGiB, forKey: Keys.manualDiskGiB) } }

    /// Mesh and solve OpenFOAM cases in a copy on the VM's own disk and copy
    /// only changed files back (see RemoteWorkingCopy). On by default.
    var usesVMLocalWorkingCopy: Bool {
        didSet { defaultsStore.set(usesVMLocalWorkingCopy, forKey: Keys.usesVMLocalWorkingCopy) }
    }

    /// Stop Kernfield's own compute container / VM when the app quits, so it
    /// does not keep CPU and memory reserved in the background. On by default.
    var stopEnvironmentOnQuit: Bool {
        didSet { defaultsStore.set(stopEnvironmentOnQuit, forKey: Keys.stopEnvironmentOnQuit) }
    }

    /// Resources applied when Kernfield creates or repairs its environment.
    func effectiveResources(for host: HostHardware = .current()) -> ComputeResourcePlan {
        switch resourceMode {
        case .automatic:
            return ComputeResourcePlan.recommended(for: host)
        case .manual:
            return ComputeResourcePlan(cpus: manualCPUs, memoryGiB: manualMemoryGiB, diskGiB: manualDiskGiB).clamped(to: host)
        }
    }

    var pathMapping: ComputePathMapping? {
        guard !macPath.isEmpty, !remotePath.isEmpty else { return nil }
        return ComputePathMapping(macRoot: macPath, remoteRoot: remotePath)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaultsStore = defaults
        vmName = defaults.string(forKey: Keys.vmName) ?? Self.defaultVMName
        macPath = defaults.string(forKey: Keys.macPath) ?? ""
        remotePath = defaults.string(forKey: Keys.remotePath) ?? "/home/ubuntu/kernfield-workspace"
        archivePath = defaults.string(forKey: Keys.archivePath) ?? defaults.string(forKey: Keys.macPath) ?? ""
        lastKnownState = defaults.string(forKey: Keys.lastKnownState) ?? ""
        let storedBootstrap = defaults.string(forKey: Keys.environmentBootstrapPath)
        if let storedBootstrap, !storedBootstrap.isEmpty {
            environmentBootstrapPath = storedBootstrap
        } else {
        environmentBootstrapPath = Self.defaultEnvironmentBootstrapPath
        }
        let host = HostHardware.current()
        provider = defaults.string(forKey: Keys.provider).flatMap(ComputeProvider.init(rawValue:))
            ?? ComputeProvider.recommended(for: host)
        resourceMode = ComputeResourceMode(rawValue: defaults.string(forKey: Keys.resourceMode) ?? "") ?? .automatic
        let recommended = ComputeResourcePlan.recommended(for: host)
        let storedCPUs = defaults.integer(forKey: Keys.manualCPUs)
        let storedMemory = defaults.integer(forKey: Keys.manualMemoryGiB)
        let storedDisk = defaults.integer(forKey: Keys.manualDiskGiB)
        manualCPUs = storedCPUs > 0 ? storedCPUs : recommended.cpus
        manualMemoryGiB = storedMemory > 0 ? storedMemory : recommended.memoryGiB
        manualDiskGiB = storedDisk > 0 ? storedDisk : recommended.diskGiB
        usesVMLocalWorkingCopy = defaults.object(forKey: Keys.usesVMLocalWorkingCopy) as? Bool ?? true
        stopEnvironmentOnQuit = defaults.object(forKey: Keys.stopEnvironmentOnQuit) as? Bool ?? true
    }
}
