//
//  OCCSTEPTessellator.swift
//  Kernfield - Open Engineering Workbench
//
//  Tessellates large STEP assemblies with OpenCASCADE's own mesher
//  (BRepMesh_IncrementalMesh) through DRAWEXE, which Homebrew installs
//  together with Gmsh. Measured on a 400 MB vehicle assembly (4 500 solids,
//  400 000 faces): Gmsh needs more than 12 minutes just to read it with part
//  labels, ~3 minutes without, and then crashed in its 2D mesher on damaged
//  faces; OCC reads and tessellates the same file in ~95 s and skips the
//  damaged faces instead of crashing.
//

import Foundation

enum OCCSTEPTessellator {
    /// DRAWEXE of the OpenCASCADE that Homebrew installs with Gmsh.
    static func drawExecutable(fileManager: FileManager = .default) -> URL? {
        var candidates = [
            "/opt/homebrew/opt/opencascade/bin/DRAWEXE",
            "/usr/local/opt/opencascade/bin/DRAWEXE",
            "/opt/homebrew/bin/DRAWEXE",
            "/usr/local/bin/DRAWEXE"
        ]
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            candidates += path.split(separator: ":").map { "\($0)/DRAWEXE" }
        }
        return candidates.map(URL.init(fileURLWithPath:)).first { fileManager.isExecutableFile(atPath: $0.path) }
    }

    /// Large assemblies go through OCC when it is installed; fusing bodies
    /// (a Gmsh boolean) and the CAD-face catalog (Gmsh topology) stay on Gmsh.
    static func shouldUse(forSTEPBytes bytes: Int64, options: STEPTessellationOptions, topologyRequested: Bool) -> Bool {
        bytes >= STEPImportLimits.largeAssemblyBytes && !options.fuseBodies && !topologyRequested
    }

    /// Linear and angular deflection for BRepMesh from Kernfield's quality
    /// options. BRepMesh controls the chord error instead of an edge length:
    /// a fifth of the target edge length, and the angle follows "elements per
    /// 2π". The import preview (OCC is only used for assemblies ≥ 100 MB, read
    /// in millimetres) uses 4 mm / 30°: 4.6 M triangles for a whole vehicle;
    /// a relative deflection gave more (5.4 M) for the same look.
    static func deflection(for options: STEPTessellationOptions) -> (linear: Double, angularDegrees: Double) {
        if options.relativeSizeDivisions != nil { return (4, 30) }
        let angular = 360 / max(options.minimumElementsPerTwoPi, 4)
        let linear = max(options.characteristicLengthMaxMillimetres * options.meshSizeFactor / 5, 0.005)
        return (linear, min(max(angular, 5), 45))
    }

    /// DRAW (Tcl) script: read, scale, mesh, write a binary STL. The
    /// `KERNFIELD_PHASE` lines drive the progress display.
    static func scriptContents(stepPath: String, stlPath: String, options: STEPTessellationOptions) -> String {
        let (linear, angular) = deflection(for: options)
        let scale = max(options.unitScale, 1e-12)
        let scaling = abs(scale - 1) < 1e-12 ? "" : "tscale s 0 0 0 \(format(scale))\n"
        return """
        pload MODELING DATAEXCHANGE
        puts "KERNFIELD_PHASE read"
        testreadstep {\(stepPath)} s
        \(scaling)puts "KERNFIELD_PHASE mesh"
        incmesh s \(format(linear)) -a \(format(angular)) -parallel
        puts "KERNFIELD_PHASE write"
        writestl s {\(stlPath)} 1
        puts "KERNFIELD_PHASE done"
        exit

        """
    }

    static func tessellate(
        masterURL: URL,
        outputSTL: URL,
        options: STEPTessellationOptions,
        cancellation: STEPImportCancellation? = nil,
        progress: (@Sendable (STEPImportProgress) -> Void)? = nil,
        memoryLimitBytes: UInt64 = STEPImportLimits.gmshMemoryLimitBytes()
    ) throws {
        try cancellation?.throwIfCancelled()
        guard let executable = drawExecutable() else { throw GmshSTEPConverterError.gmshNotFound }
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-occ-\(UUID().uuidString).tcl")
        try scriptContents(stepPath: masterURL.path, stlPath: outputSTL.path, options: options)
            .write(to: scriptURL, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: scriptURL) }
        let logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-occ-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)
        defer {
            try? logHandle.close()
            try? FileManager.default.removeItem(at: logURL)
        }
        try? FileManager.default.removeItem(at: outputSTL)

        let process = Process()
        process.executableURL = executable
        process.arguments = ["-b", "-f", scriptURL.path]
        process.standardOutput = logHandle
        process.standardError = logHandle
        // After a Tcl error DRAW leaves batch mode and waits for commands on
        // stdin; with no input it exits instead of hanging.
        process.standardInput = FileHandle.nullDevice
        try process.run()
        KernfieldManagedProcessRegistry.shared.register(process)
        cancellation?.attach(process)
        defer {
            cancellation?.detach()
            KernfieldManagedProcessRegistry.shared.unregister(process)
        }
        let timeout = STEPImportLimits.tessellationTimeout(forSTEPBytes: STEPImportLimits.fileSize(masterURL))
        let outcome = GmshSTEPConverter.waitForLocalTessellation(
            process, timeout: timeout, logURL: logURL, memoryLimitBytes: memoryLimitBytes,
            cancellation: cancellation, progress: progress
        )
        try? logHandle.synchronize()
        let output = GmshSTEPConverter.logTail(logURL)
        switch outcome.result {
        case .finished: break
        case .cancelled:
            try? FileManager.default.removeItem(at: outputSTL)
            throw GeometryImportError.cancelled
        case .timedOut:
            try? FileManager.default.removeItem(at: outputSTL)
            throw GmshSTEPConverterError.timedOut(minutes: Int(timeout / 60))
        case .memoryLimitExceeded:
            try? FileManager.default.removeItem(at: outputSTL)
            throw GmshSTEPConverterError.memoryLimitExceeded(limitBytes: memoryLimitBytes)
        }
        if process.terminationReason == .uncaughtSignal {
            try? FileManager.default.removeItem(at: outputSTL)
            throw GmshSTEPConverterError.crashed(signal: process.terminationStatus, problems: outcome.problems)
        }
        guard outcome.markers.contains(where: { $0.contains("KERNFIELD_PHASE done") }),
              STEPImportLimits.binarySTLTriangleCount(at: outputSTL).map({ $0 > 0 }) == true else {
            try? FileManager.default.removeItem(at: outputSTL)
            let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GmshSTEPConverterError.failed(
                detail.isEmpty ? L("OpenCASCADE could not tessellate the STEP file.") : detail
            )
        }
        GmshSTEPConverter.lastLog = (outcome.markers + [output]).joined(separator: "\n")
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.6g", value)
    }
}
