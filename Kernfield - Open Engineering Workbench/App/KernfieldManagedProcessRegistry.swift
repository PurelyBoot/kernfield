//
//  KernfieldManagedProcessRegistry.swift
//  Kernfield - Open Engineering Workbench
//

import Darwin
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
    /// OpenCASCADE (DRAWEXE) tessellation of large assemblies, same rule.
    static let occSTEPPattern = "DRAWEXE .*kernfield-occ-[0-9A-F-]+\\.tcl"

    /// Stops matching jobs whose Kernfield has gone (re-parented to launchd).
    /// A job of another running Kernfield instance, or of a parallel test
    /// host, keeps its parent and is left alone.
    static func terminateOrphanedSTEPJobs() {
        for pattern in [gmshSTEPPattern, occSTEPPattern] {
            for pid in matchingProcessIDs(pattern) where isOrphan(pid) {
                kill(pid, SIGTERM)
            }
        }
    }

    static func matchingProcessIDs(_ pattern: String) -> [pid_t] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-f", pattern]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .compactMap { pid_t($0.trimmingCharacters(in: .whitespaces)) }
    }

    static func isOrphan(_ pid: pid_t) -> Bool {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
        return info.pbi_ppid == 1
    }
}
