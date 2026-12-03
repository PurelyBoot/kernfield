//
//  KernfieldManagedProcessRegistry.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// Tracks local command-line tools started by Kernfield so closing the app cannot
/// leave an expensive mesher running in the background.
final class KernfieldManagedProcessRegistry {
    static let shared = KernfieldManagedProcessRegistry()

    private var processes: [ObjectIdentifier: Process] = [:]
    private let lock = NSLock()

    func register(_ process: Process) {
        lock.lock()
        defer { lock.unlock() }
        processes[ObjectIdentifier(process)] = process
    }

    func unregister(_ process: Process) {
        lock.lock()
        defer { lock.unlock() }
        processes.removeValue(forKey: ObjectIdentifier(process))
    }

    func terminateAll() {
        lock.lock()
        let running = processes.values.filter(\.isRunning)
        processes.removeAll()
        lock.unlock()
        for process in running {
            process.terminate()
        }
    }
}

enum KernfieldOrphanProcessCleanup {
    /// Only matches Gmsh jobs created from Kernfield's UUID-named temporary
    /// STEP scripts. It deliberately cannot match a normal user Gmsh session.
    static let gmshSTEPPattern = "/gmsh .*kernfield-step-[0-9A-F-]+\\.geo"

    static func terminateOrphanedSTEPJobs() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        process.arguments = ["-TERM", "-f", gmshSTEPPattern]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
}
