//
//  GmshSTEPConverter.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum GmshSTEPConverterError: LocalizedError {
    case gmshNotFound
    case failed(String)
    case timedOut(minutes: Int)
    case memoryLimitExceeded(limitBytes: UInt64)
    case crashed(signal: Int32, problems: Int)

    var errorDescription: String? {
        switch self {
        case .gmshNotFound:
            return L("Gmsh is required to tessellate STEP files. Install with `brew install gmsh`, or ensure Multipass VM “kernfield” has gmsh and the Mac mount is configured in Settings.")
        case .failed(let output):
            return output.isEmpty ? L("Gmsh could not tessellate the STEP file.") : output
        case .timedOut(let minutes):
            return String(format: L("Gmsh STEP tessellation exceeded %d minutes and was stopped. Try coarser tessellation or simplify/repair the CAD model."), minutes)
        case .crashed(let signal, let problems):
            return String(
                format: L("Gmsh crashed while meshing (signal %d) after reporting %d damaged surfaces or edges in the CAD model. Try another quality, or repair the model or export fewer parts."),
                signal, problems
            )
        case .memoryLimitExceeded(let limit):
            return String(
                format: L("Gmsh needed more than %@ of memory and was stopped so the Mac stays usable. Choose a coarser quality, or export only the parts you need (e.g. without fasteners and welding jigs) as a smaller STEP."),
                ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .memory)
            )
        }
    }
}

/// Converts a B-rep STEP master to the derived surface mesh consumed by the
/// current preview, CFD and voxel-FEM pipelines.
enum GmshSTEPConverter {
    /// A STEP import is interactive work. A stalled OCC tessellation should not
    /// consume a core indefinitely or survive a force-quit as an orphan; the
    /// limit grows with the file because reading a vehicle assembly alone
    /// takes minutes (`STEPImportLimits.tessellationTimeout`).
    static func tessellate(
        masterURL: URL,
        outputSTL: URL,
        topologyMeshURL: URL? = nil,
        options: STEPTessellationOptions = .fine,
        cancellation: STEPImportCancellation? = nil,
        progress: (@Sendable (STEPImportProgress) -> Void)? = nil,
        memoryLimitBytes: UInt64 = STEPImportLimits.gmshMemoryLimitBytes()
    ) throws {
        try cancellation?.throwIfCancelled()
        let executable = try gmshExecutable()
        let geoURL = try writeGeoScript(masterURL: masterURL, outputSTL: outputSTL, topologyMeshURL: topologyMeshURL, options: options)
        defer { try? FileManager.default.removeItem(at: geoURL) }

        let process = Process()
        process.executableURL = executable
        process.arguments = tessellationArguments(geoPath: geoURL.path)
        let logURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-gmsh-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        let logHandle = try FileHandle(forWritingTo: logURL)
        process.standardOutput = logHandle
        process.standardError = logHandle
        defer {
            try? logHandle.close()
            try? FileManager.default.removeItem(at: logURL)
        }
        try process.run()
        KernfieldManagedProcessRegistry.shared.register(process)
        cancellation?.attach(process)
        defer {
            cancellation?.detach()
            KernfieldManagedProcessRegistry.shared.unregister(process)
        }
        let timeout = STEPImportLimits.tessellationTimeout(forSTEPBytes: STEPImportLimits.fileSize(masterURL))
        let outcome = waitForLocalTessellation(
            process, timeout: timeout, logURL: logURL, memoryLimitBytes: memoryLimitBytes,
            cancellation: cancellation, progress: progress
        )
        try? logHandle.synchronize()
        let output = Self.logTail(logURL)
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
        guard process.terminationStatus == 0,
              FileManager.default.fileExists(atPath: outputSTL.path) else {
            throw GmshSTEPConverterError.failed(output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        lastLog = (outcome.markers + [output]).joined(separator: "\n")
    }

    /// Bounding box of a STEP in its own units (no meshing), to find the unit
    /// scale against an existing work mesh.
    static func boundingBox(masterURL: URL) throws -> (min: SIMD3<Double>, max: SIMD3<Double>) {
        let executable = try gmshExecutable()
        let geoURL = FileManager.default.temporaryDirectory.appendingPathComponent("kernfield-bbox-\(UUID().uuidString).geo")
        defer { try? FileManager.default.removeItem(at: geoURL) }
        let step = masterURL.path.replacingOccurrences(of: "\\", with: "\\\\")
        try """
        SetFactory("OpenCASCADE");
        Geometry.OCCImportLabels = 0;
        Geometry.OCCScaling = 1;
        Merge "\(step)";
        Printf("KERNFIELD_BBOX %.10g %.10g %.10g %.10g %.10g %.10g", General.MinX, General.MinY, General.MinZ, General.MaxX, General.MaxY, General.MaxZ);
        Exit;
        """.write(to: geoURL, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = executable
        process.arguments = [geoURL.path, "-parse_and_exit", "-nopopup", "-v", "3"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard let line = text.split(whereSeparator: \.isNewline).first(where: { $0.contains("KERNFIELD_BBOX") }) else {
            throw GmshSTEPConverterError.failed(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let values = line.split(separator: " ").compactMap { Double($0) }
        guard values.count == 6 else { throw GmshSTEPConverterError.failed(String(line)) }
        return (SIMD3(values[0], values[1], values[2]), SIMD3(values[3], values[4], values[5]))
    }

    /// Log of the last local tessellation (body counts of a fusion, warnings).
    nonisolated(unsafe) static var lastLog = ""

    /// "KERNFIELD_VOLUMES_BEFORE 24" … "AFTER 1" from a fused tessellation.
    static func fusedVolumeCounts(fromLog log: String) -> (before: Int, after: Int)? {
        func value(_ key: String) -> Int? {
            log.split(whereSeparator: \.isNewline).compactMap { line -> Int? in
                guard let range = line.range(of: key) else { return nil }
                return Int(Double(line[range.upperBound...].trimmingCharacters(in: .whitespaces)) ?? -1)
            }.last
        }
        guard let before = value("KERNFIELD_VOLUMES_BEFORE"), let after = value("KERNFIELD_VOLUMES_AFTER") else { return nil }
        return (before, after)
    }

    /// Uses Gmsh in the configured Multipass VM when this Mac has no local Gmsh.
    static func tessellateInConfiguredVM(
        masterURL: URL,
        outputSTL: URL,
        topologyMeshURL: URL? = nil,
        options: STEPTessellationOptions = .fine
    ) throws {
        let settings = ComputeSettings()
        guard let mapping = settings.pathMapping,
              let multipass = MultipassExecutable.resolve() else {
            throw GmshSTEPConverterError.gmshNotFound
        }
        let sourceRoot = URL(fileURLWithPath: mapping.macRoot, isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: sourceRoot.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw GmshSTEPConverterError.failed(L("Configured VM mount is unavailable: \(mapping.macRoot)"))
        }

        let staging = sourceRoot.appendingPathComponent(".kernfield-step-import-\(UUID().uuidString)", isDirectory: true)
        let input = staging.appendingPathComponent("input.step")
        let output = staging.appendingPathComponent("output.stl")
        let topology = staging.appendingPathComponent("topology.msh")
        let geo = staging.appendingPathComponent("tessellate.geo")
        defer { try? FileManager.default.removeItem(at: staging) }
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: masterURL, to: input)
        guard let remoteInput = mapping.remotePath(forMacPath: input.path),
              let remoteOutput = mapping.remotePath(forMacPath: output.path),
              let remoteGeo = mapping.remotePath(forMacPath: geo.path) else {
            throw GmshSTEPConverterError.failed(L("STEP staging path is outside the configured VM mount."))
        }

        let script = geoScriptContents(
            stepPath: remoteInput,
            stlPath: remoteOutput,
            topologyMeshPath: topologyMeshURL == nil ? nil : mapping.remotePath(forMacPath: topology.path),
            options: options
        )
        try script.write(to: geo, atomically: true, encoding: .utf8)

        _ = run(executable: multipass, arguments: ["start", settings.vmName])
        let command = (["gmsh"] + tessellationArguments(geoPath: remoteGeo)).map(ShellQuoting.quote).joined(separator: " ")
        let result = run(executable: multipass, arguments: ["exec", settings.vmName, "--", "bash", "-lc", command])
        guard result.status == 0, FileManager.default.fileExists(atPath: output.path) else {
            throw GmshSTEPConverterError.failed(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if FileManager.default.fileExists(atPath: outputSTL.path) {
            try FileManager.default.removeItem(at: outputSTL)
        }
        try FileManager.default.copyItem(at: output, to: outputSTL)
        if let topologyMeshURL, FileManager.default.fileExists(atPath: topology.path) {
            try FileManager.default.copyItem(at: topology, to: topologyMeshURL)
        }
    }

    /// The .geo meshes once (`Mesh 2`) and saves both the topology .msh and the
    /// STL itself. `-2 -o` here would mesh a second time after the script and
    /// overwrite the STL with a different triangulation, so the face catalog
    /// built from the .msh would no longer match the work mesh.
    /// Verbosity 4 prints the "Meshing surface" progress lines the import shows.
    static func tessellationArguments(geoPath: String) -> [String] {
        [geoPath, "-parse_and_exit", "-v", "4"]
    }

    static func tessellatePreferringLocal(
        masterURL: URL,
        outputSTL: URL,
        topologyMeshURL: URL? = nil,
        options: STEPTessellationOptions,
        cancellation: STEPImportCancellation? = nil,
        progress: (@Sendable (STEPImportProgress) -> Void)? = nil
    ) throws {
        // Vehicle-size assemblies: OpenCASCADE's own mesher is ~10× faster
        // than Gmsh here and does not crash on damaged faces.
        if OCCSTEPTessellator.shouldUse(
            forSTEPBytes: STEPImportLimits.fileSize(masterURL), options: options, topologyRequested: topologyMeshURL != nil
        ), OCCSTEPTessellator.drawExecutable() != nil {
            try OCCSTEPTessellator.tessellate(
                masterURL: masterURL, outputSTL: outputSTL, options: options,
                cancellation: cancellation, progress: progress
            )
            return
        }
        do {
            try tessellate(
                masterURL: masterURL, outputSTL: outputSTL, topologyMeshURL: topologyMeshURL, options: options,
                cancellation: cancellation, progress: progress
            )
        } catch GmshSTEPConverterError.gmshNotFound {
            try cancellation?.throwIfCancelled()
            try tessellateInConfiguredVM(masterURL: masterURL, outputSTL: outputSTL, topologyMeshURL: topologyMeshURL, options: options)
        }
    }

    private static func writeGeoScript(
        masterURL: URL,
        outputSTL: URL,
        topologyMeshURL: URL? = nil,
        options: STEPTessellationOptions
    ) throws -> URL {
        let geoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("kernfield-step-\(UUID().uuidString).geo")
        let script = geoScriptContents(
            stepPath: masterURL.path,
            stlPath: outputSTL.path,
            topologyMeshPath: topologyMeshURL?.path,
            options: options
        )
        try script.write(to: geoURL, atomically: true, encoding: .utf8)
        return geoURL
    }

    /// Gmsh .geo: scale on read, curvature-based sizing, then surface mesh → STL.
    static func geoScriptContents(
        stepPath: String,
        stlPath: String,
        topologyMeshPath: String? = nil,
        options: STEPTessellationOptions
    ) -> String {
        let scale = max(options.unitScale, 1e-12)
        let clMax = max(options.characteristicLengthMaxMillimetres, 1e-6)
        let clMin = max(clMax / 6, 1e-6)
        let factor = max(options.meshSizeFactor, 1e-6)
        let perTwoPi = max(options.minimumElementsPerTwoPi, 4)
        // Escape backslashes for Gmsh string literals on Windows-ish paths; macOS paths are fine.
        let step = stepPath.replacingOccurrences(of: "\\", with: "\\\\")
        let stl = stlPath.replacingOccurrences(of: "\\", with: "\\\\")
        let topologySave = topologyMeshPath.map { path in
            "Mesh.SaveAll = 1; Mesh.Binary = 0; Mesh.MshFileVersion = 4.1; Save \"\(path.replacingOccurrences(of: "\\", with: "\\\\"))\";"
        } ?? ""
        // Sizes relative to the assembly: a draft of a whole vehicle stays a
        // few hundred thousand triangles whatever unit the CAD file uses.
        let sizing: String
        if let divisions = options.relativeSizeDivisions {
            // General.MinX… stay at ±1e100 for some vehicle assemblies (an
            // unbounded entity), so the box is taken over the solids.
            sizing = """
            kfMin() = {1e300, 1e300, 1e300};
            kfMax() = {-1e300, -1e300, -1e300};
            kfVolumes() = Volume{:};
            For kfI In {0:#kfVolumes()-1}
              kfBox() = BoundingBox Volume{kfVolumes(kfI)};
              If (Abs(kfBox(0)) < 1e30 && Abs(kfBox(3)) < 1e30)
                For kfJ In {0:2}
                  kfMin(kfJ) = Min(kfMin(kfJ), kfBox(kfJ));
                  kfMax(kfJ) = Max(kfMax(kfJ), kfBox(kfJ + 3));
                EndFor
              EndIf
            EndFor
            kfDiagonal = Sqrt((kfMax(0) - kfMin(0))^2 + (kfMax(1) - kfMin(1))^2 + (kfMax(2) - kfMin(2))^2);
            If (#kfVolumes() == 0 || kfDiagonal <= 0 || kfDiagonal > 1e30)
              BoundingBox;
              kfDiagonal = Sqrt((General.MaxX - General.MinX)^2 + (General.MaxY - General.MinY)^2 + (General.MaxZ - General.MinZ)^2);
            EndIf
            If (kfDiagonal <= 0 || kfDiagonal > 1e30)
              kfDiagonal = \(format(clMax * max(divisions, 1)));
            EndIf
            Printf("KERNFIELD_DIAGONAL %g", kfDiagonal);
            Mesh.MeshSizeMax = kfDiagonal / \(format(max(divisions, 1)));
            Mesh.MeshSizeMin = kfDiagonal / \(format(max(divisions, 1) * 8));
            """
        } else {
            sizing = """
            Mesh.MeshSizeMax = \(format(clMax));
            Mesh.MeshSizeMin = \(format(clMin));
            """
        }
        let fuse = options.fuseBodies ? """
        v() = Volume{:};
        Printf("KERNFIELD_VOLUMES_BEFORE %g", #v());
        If (#v() > 1)
          BooleanUnion{ Volume{v(0)}; Delete; }{ Volume{v({1:#v()-1})}; Delete; }
        EndIf
        w() = Volume{:};
        Printf("KERNFIELD_VOLUMES_AFTER %g", #w());

        """ : ""
        // The STL is binary (an ASCII STL of a vehicle is several GB and slow
        // to parse). Gmsh stays single-threaded: its parallel 2D mesher crashed
        // (SIGSEGV) on damaged faces of a vehicle assembly. Part names (XDE labels) are
        // not used by Kernfield, and reading them takes a vehicle assembly from
        // about 3 to well over 12 minutes, so they are skipped.
        return """
        // Kernfield STEP → STL work mesh
        SetFactory("OpenCASCADE");
        Geometry.OCCImportLabels = 0;
        Geometry.OCCScaling = \(format(scale));
        Merge "\(step)";
        \(fuse)
        Mesh.Algorithm = 6;
        Mesh.MeshSizeFromCurvature = 1;
        Mesh.MinimumElementsPerTwoPi = \(format(perTwoPi));
        Mesh.MeshSizeFactor = \(format(factor));
        \(sizing)
        Mesh.AngleToleranceFacetOverlap = 0.1;

        Mesh 2;
        \(topologySave)
        Mesh.Binary = 1;
        Save "\(stl)";
        """
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.8g", value)
    }

    enum WaitOutcome: Equatable { case finished, cancelled, timedOut, memoryLimitExceeded }

    /// Waits in short intervals so a cancel, the time limit or the memory
    /// limit can stop the child process; reports progress from its log.
    static func waitForLocalTessellation(
        _ process: Process,
        timeout: TimeInterval,
        logURL: URL,
        memoryLimitBytes: UInt64,
        cancellation: STEPImportCancellation?,
        progress: (@Sendable (STEPImportProgress) -> Void)?
    ) -> (result: WaitOutcome, markers: [String], problems: Int) {
        let deadline = Date().addingTimeInterval(timeout)
        var monitor = GmshLogProgressMonitor()
        let reader = try? FileHandle(forReadingFrom: logURL)
        defer { try? reader?.close() }
        var lastReport = Date.distantPast
        func readLog() {
            if let reader, let data = try? reader.readToEnd(), !data.isEmpty {
                monitor.consume(String(decoding: data, as: UTF8.self))
            }
        }
        func stop(_ outcome: WaitOutcome) -> (result: WaitOutcome, markers: [String], problems: Int) {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            return (outcome, monitor.markers, monitor.problemCount)
        }
        while process.isRunning {
            if cancellation?.isCancelled == true { return stop(.cancelled) }
            if Date() >= deadline { return stop(.timedOut) }
            let memory = ProcessMemory.footprint(pid: process.processIdentifier)
            if memory > memoryLimitBytes { return stop(.memoryLimitExceeded) }
            if Date().timeIntervalSince(lastReport) >= 0.5 {
                readLog()
                var snapshot = monitor.progress
                snapshot.memoryBytes = memory
                progress?(snapshot)
                lastReport = Date()
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        process.waitUntilExit()
        readLog()
        monitor.consume("\n")
        return (cancellation?.isCancelled == true ? .cancelled : .finished, monitor.markers, monitor.problemCount)
    }

    /// Last part of a Gmsh log: errors are at its end, and the log of a large
    /// assembly (one line per part) can be many MB.
    static func logTail(_ url: URL, maximumBytes: Int = 64 * 1024) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > UInt64(maximumBytes) ? size - UInt64(maximumBytes) : 0)
        let data = (try? handle.readToEnd()) ?? Data()
        let text = String(decoding: data, as: UTF8.self)
        // Drop the label lines of the parts; they carry no diagnosis.
        return text.split(whereSeparator: \.isNewline)
            .filter { !$0.contains(" - Label '") }
            .suffix(40)
            .joined(separator: "\n")
    }

    private static func run(executable: String, arguments: [String]) -> (status: Int32, output: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            process.waitUntilExit()
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (process.terminationStatus, output)
        } catch {
            return (1, error.localizedDescription)
        }
    }

    private static func gmshExecutable() throws -> URL {
        var candidates = [
            "/opt/homebrew/bin/gmsh",
            "/usr/local/bin/gmsh",
            "/Applications/Gmsh.app/Contents/MacOS/gmsh",
            "/usr/bin/gmsh"
        ]
        if let brewPrefix = brewPrefix() {
            candidates.insert("\(brewPrefix)/bin/gmsh", at: 0)
        }
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            for dir in path.split(separator: ":") {
                candidates.append("\(dir)/gmsh")
            }
        }
        let urls = candidates.map(URL.init(fileURLWithPath:))
        if let executable = urls.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            return executable
        }
        throw GmshSTEPConverterError.gmshNotFound
    }

    private static func brewPrefix() -> String? {
        for brew in ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"] {
            guard FileManager.default.isExecutableFile(atPath: brew) else { continue }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: brew)
            process.arguments = ["--prefix", "gmsh"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { continue }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                if let text, !text.isEmpty { return text }
            } catch {
                continue
            }
        }
        return nil
    }
}
