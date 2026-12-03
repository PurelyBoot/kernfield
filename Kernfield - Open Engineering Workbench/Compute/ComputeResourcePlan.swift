//
//  ComputeResourcePlan.swift
//  Kernfield - Open Engineering Workbench
//
//  Sizes the managed Linux environment from the Mac it runs on, so a small
//  laptop is not overloaded and a large workstation is not left idle.
//

import Foundation

/// Hardware of the Mac that hosts the compute environment.
struct HostHardware: Equatable, Sendable {
    var logicalCores: Int
    var performanceCores: Int
    var memoryGiB: Double
    var freeDiskGiB: Double?
    var isAppleSilicon: Bool

    static func current() -> HostHardware {
        let info = ProcessInfo.processInfo
        let logical = max(1, info.activeProcessorCount)
        let performance = sysctlInt("hw.perflevel0.physicalcpu") ?? sysctlInt("hw.physicalcpu") ?? logical
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let free = (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage
            .map { Double($0) / 1_073_741_824 }
        #if arch(arm64)
        let appleSilicon = true
        #else
        let appleSilicon = false
        #endif
        return HostHardware(
            logicalCores: logical,
            performanceCores: min(performance, logical),
            memoryGiB: Double(info.physicalMemory) / 1_073_741_824,
            freeDiskGiB: free,
            isAppleSilicon: appleSilicon
        )
    }

    private static func sysctlInt(_ name: String) -> Int? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, value > 0 else { return nil }
        return Int(value)
    }
}

/// CPU, memory and disk given to the managed VM (Multipass, Colima).
struct ComputeResourcePlan: Equatable, Codable, Sendable {
    var cpus: Int
    var memoryGiB: Int
    var diskGiB: Int

    /// Leaves headroom for macOS and the Kernfield UI: one or two cores, at
    /// least 4 GiB RAM and most of the free disk stay with the Mac. Efficiency
    /// cores count half because solvers are throughput bound on P-cores.
    static func recommended(for host: HostHardware) -> ComputeResourcePlan {
        let reserve = host.logicalCores >= 8 ? 2 : 1
        let efficiency = max(0, host.logicalCores - host.performanceCores)
        let cpus = max(2, min(host.logicalCores - reserve, host.performanceCores + efficiency / 2))
        let totalMemory = Int(host.memoryGiB.rounded(.down))
        let memory = max(4, min(totalMemory / 2, totalMemory - 4))
        let disk: Int
        if let free = host.freeDiskGiB {
            disk = max(20, min(100, Int(free * 0.3)))
        } else {
            disk = 40
        }
        return ComputeResourcePlan(cpus: cpus, memoryGiB: memory, diskGiB: disk)
    }

    /// Keeps manual values inside what the Mac can actually provide.
    func clamped(to host: HostHardware) -> ComputeResourcePlan {
        ComputeResourcePlan(
            cpus: min(max(1, cpus), host.logicalCores),
            memoryGiB: min(max(2, memoryGiB), max(2, Int(host.memoryGiB) - 2)),
            diskGiB: min(max(10, diskGiB), 2_000)
        )
    }

    var summary: String {
        L("\(cpus) CPUs · \(memoryGiB) GB RAM · \(diskGiB) GB disk")
    }
}

enum ComputeResourceMode: String, CaseIterable, Identifiable, Sendable {
    case automatic
    case manual

    var id: String { rawValue }
    var title: String { self == .automatic ? L("Automatic") : L("Manual") }
}
