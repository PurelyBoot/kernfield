//
//  STEPImportJob.swift
//  Kernfield - Open Engineering Workbench
//
//  Progress, cancellation and resource limits of a STEP import. A full
//  vehicle assembly (hundreds of MB, 100 000+ B-rep faces) keeps Gmsh busy
//  for minutes: the import must run off the main thread, report what it is
//  doing, be cancellable and stop with a clear message instead of leaving an
//  empty view.
//

import Darwin
import Foundation

/// Thread-safe cancellation token shared between the UI and a running import.
/// `cancel()` terminates the attached Gmsh process immediately.
final class STEPImportCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let running = process
        lock.unlock()
        if let running, running.isRunning { running.terminate() }
    }

    /// Registers the external process a cancel has to stop. A cancel that
    /// arrived before the process started stops it right away.
    func attach(_ process: Process) {
        lock.lock()
        self.process = process
        let stopNow = cancelled
        lock.unlock()
        if stopNow, process.isRunning { process.terminate() }
    }

    func detach() {
        lock.lock()
        process = nil
        lock.unlock()
    }

    func throwIfCancelled() throws {
        if isCancelled { throw GeometryImportError.cancelled }
    }
}

enum STEPImportPhase: String, Equatable, Sendable {
    case copying, readingCAD, selectingParts, healing, meshingCurves, meshingSurfaces, writingMesh, loadingMesh, mappingFaces

    var title: String {
        switch self {
        case .copying: return L("Copying STEP into the project")
        case .readingCAD: return L("Reading CAD assembly")
        case .selectingParts: return L("Applying part selection and mirror plane")
        case .healing: return L("Preparing CAD geometry")
        case .meshingCurves: return L("Meshing edges")
        case .meshingSurfaces: return L("Meshing surfaces")
        case .writingMesh: return L("Writing mesh")
        case .loadingMesh: return L("Loading mesh")
        case .mappingFaces: return L("Mapping CAD faces")
        }
    }
}

struct STEPImportProgress: Equatable, Sendable {
    var phase: STEPImportPhase
    /// Completion inside the phase (0…1); nil while it cannot be estimated.
    var fraction: Double?
    /// Assembly parts read so far (Gmsh prints one label per named shape).
    var partsRead: Int = 0
    /// Physical memory of the Gmsh process.
    var memoryBytes: UInt64 = 0

    var detail: String {
        var parts: [String] = []
        if let fraction { parts.append("\(Int((fraction * 100).rounded())) %") }
        if partsRead > 0 { parts.append(String(format: L("%d parts read"), partsRead)) }
        if memoryBytes > 0 {
            parts.append(String(format: L("Gmsh memory %@"), ByteCountFormatter.string(fromByteCount: Int64(memoryBytes), countStyle: .memory)))
        }
        return parts.joined(separator: " · ")
    }
}

/// Size limits that keep a huge assembly from exhausting the Mac.
enum STEPImportLimits {
    /// Gmsh is stopped above this physical footprint (60 % of RAM, at least 4 GB).
    static func gmshMemoryLimitBytes(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory) -> UInt64 {
        max(physicalMemory / 10 * 6, 4 << 30)
    }

    /// Wall-clock limit for one tessellation; reading a large STEP alone takes
    /// minutes, so the limit grows with the file (10 min + 4 s per MB).
    static func tessellationTimeout(forSTEPBytes bytes: Int64) -> TimeInterval {
        10 * 60 + Double(max(bytes, 0)) / 1_000_000 * 4
    }

    /// From this STEP size on the import counts as a large assembly: coarser
    /// default quality, no CAD-face catalog by default.
    static let largeAssemblyBytes: Int64 = 100_000_000

    /// Above this triangle count the face catalog (vertex matching against the
    /// Gmsh topology) needs several GB and minutes; it is skipped.
    static let faceCatalogMaximumTriangles = 2_500_000

    /// Work meshes above this many triangles are refused with a message: they
    /// exceed what the preview and the solvers handle sensibly.
    static let maximumWorkMeshTriangles = 40_000_000

    /// The 3D preview shows at most this many triangles and decimates larger meshes.
    static let previewTriangleBudget = 2_000_000

    /// Binary STL triangle count from its header, without reading the whole file.
    static func binarySTLTriangleCount(at url: URL) -> Int? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 84), header.count == 84,
              let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber else { return nil }
        let count = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self) }
        let littleEndian = Int(UInt32(littleEndian: count))
        return 84 + littleEndian * 50 == size.intValue ? littleEndian : nil
    }

    /// A STEP file ends with ENDSEC and END-ISO-10303-21. Without either, an
    /// export or download stopped early; the readers would only report a syntax
    /// error after minutes. Reads the first and last few KB.
    static func requireCompleteSTEP(at url: URL) throws {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? handle.close() }
        let window: UInt64 = 65_536
        guard let head = try? handle.read(upToCount: 1024), head.range(of: Data("ISO-10303-21".utf8)) != nil,
              let size = try? handle.seekToEnd(),
              (try? handle.seek(toOffset: size > window ? size - window : 0)) != nil,
              let tail = try? handle.readToEnd() else { return }
        // The header section has its own ENDSEC, so small files need the end of DATA.
        let body = tail.range(of: Data("DATA".utf8), options: .backwards).map { tail[$0.upperBound...] } ?? tail
        guard body.range(of: Data("ENDSEC".utf8)) == nil, body.range(of: Data("END-ISO-10303-21".utf8)) == nil else { return }
        throw GeometryImportError.incompleteSTEP(name: url.lastPathComponent, bytes: Int64(size))
    }

    static func fileSize(_ url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path)[.size]) as? NSNumber)?.int64Value ?? 0
    }
}

/// Follows a Gmsh log while it is written and derives the import phase.
/// Feed it the new bytes of each poll; partial lines are kept until complete.
struct GmshLogProgressMonitor: Sendable {
    private(set) var progress = STEPImportProgress(phase: .readingCAD)
    /// Lines the Kernfield .geo prints itself ("KERNFIELD_VOLUMES_BEFORE 24").
    private(set) var markers: [String] = []
    /// Gmsh warnings and errors (damaged surfaces of the CAD model).
    private(set) var problemCount = 0
    private var remainder = ""

    mutating func consume(_ text: String) {
        let combined = remainder + text
        var lines = combined.split(separator: "\n", omittingEmptySubsequences: false)
        remainder = lines.isEmpty ? "" : String(lines.removeLast())
        for line in lines { handle(line) }
    }

    private mutating func handle(_ line: Substring) {
        if line.contains(" - Label '") {
            progress.partsRead += 1
            return
        }
        if line.contains("KERNFIELD_") {
            markers.append(String(line))
            // OCC (DRAWEXE) script phases; it prints no percentages.
            if line.contains("KERNFIELD_PHASE read") {
                progress.phase = .readingCAD
            } else if line.contains("KERNFIELD_PHASE select") {
                progress.phase = .selectingParts
            } else if line.contains("KERNFIELD_PHASE mesh") {
                progress.phase = .meshingSurfaces
                progress.fraction = nil
            } else if line.contains("KERNFIELD_PHASE write") {
                progress.phase = .writingMesh
            }
            return
        }
        if line.hasPrefix("Warning") || line.hasPrefix("Error") {
            problemCount += 1
            return
        }
        if line.contains("Meshing 1D...") {
            progress.phase = .meshingCurves
            progress.fraction = 0
        } else if line.contains("Meshing 2D...") {
            progress.phase = .meshingSurfaces
            progress.fraction = 0
        } else if line.contains("Writing '") {
            progress.phase = .writingMesh
            progress.fraction = nil
        } else if line.contains("Healing") || line.contains("Fixing") {
            if progress.phase == .readingCAD { progress.phase = .healing }
        } else if let percent = Self.percent(in: line) {
            if line.contains("Meshing curve") {
                progress.phase = .meshingCurves
                progress.fraction = percent
            } else if line.contains("Meshing surface") {
                progress.phase = .meshingSurfaces
                progress.fraction = percent
            }
        }
    }

    /// "Info    : [ 40%] Meshing surface 12 (…)" → 0.4
    static func percent(in line: Substring) -> Double? {
        guard let open = line.firstIndex(of: "["),
              let close = line[open...].firstIndex(of: "%") else { return nil }
        let number = line[line.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
        guard let value = Double(number), (0...100).contains(value) else { return nil }
        return value / 100
    }
}

enum ProcessMemory {
    /// Physical footprint of a child process in bytes (0 if unavailable).
    static func footprint(pid: pid_t) -> UInt64 {
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        return result == 0 ? info.ri_phys_footprint : 0
    }
}
