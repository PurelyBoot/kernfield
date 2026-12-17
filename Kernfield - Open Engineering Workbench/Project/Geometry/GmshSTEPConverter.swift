//
//  GmshSTEPConverter.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum GmshSTEPConverterError: LocalizedError {
    case gmshNotFound
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .gmshNotFound:
            return L("Gmsh is required to tessellate STEP files. Install with `brew install gmsh`, or ensure Multipass VM “kernfield” has gmsh and the Mac mount is configured in Settings.")
        case .failed(let output):
            return output.isEmpty ? L("Gmsh could not tessellate the STEP file.") : output
        }
    }
}

/// Converts a B-rep STEP master to the derived surface mesh consumed by the
/// current preview, CFD and voxel-FEM pipelines.
enum GmshSTEPConverter {
    /// A STEP import is interactive work. A stalled OCC tessellation should not
    /// consume a core indefinitely or survive a force-quit as an orphan.
    private static let localTessellationTimeout: TimeInterval = 10 * 60

    static func tessellate(
        masterURL: URL,
        outputSTL: URL,
        topologyMeshURL: URL? = nil,
        options: STEPTessellationOptions = .fine
    ) throws {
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
        defer { KernfieldManagedProcessRegistry.shared.unregister(process) }
        let finished = waitForLocalTessellation(process, timeout: localTessellationTimeout)
        try? logHandle.synchronize()
        let output = String(data: (try? Data(contentsOf: logURL)) ?? Data(), encoding: .utf8) ?? ""
        guard finished else {
            throw GmshSTEPConverterError.failed(
                L("Gmsh STEP tessellation exceeded \(Int(localTessellationTimeout / 60)) minutes and was stopped. Try coarser tessellation or simplify/repair the CAD model.")
            )
        }
        guard process.terminationStatus == 0,
              FileManager.default.fileExists(atPath: outputSTL.path) else {
            throw GmshSTEPConverterError.failed(output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        lastLog = output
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
    static func tessellationArguments(geoPath: String) -> [String] {
        [geoPath, "-parse_and_exit", "-v", "3"]
    }

    static func tessellatePreferringLocal(
        masterURL: URL,
        outputSTL: URL,
        topologyMeshURL: URL? = nil,
        options: STEPTessellationOptions
    ) throws {
        do {
            try tessellate(masterURL: masterURL, outputSTL: outputSTL, topologyMeshURL: topologyMeshURL, options: options)
        } catch GmshSTEPConverterError.gmshNotFound {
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
    private static func geoScriptContents(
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
        let fuse = options.fuseBodies ? """
        v() = Volume{:};
        Printf("KERNFIELD_VOLUMES_BEFORE %g", #v());
        If (#v() > 1)
          BooleanUnion{ Volume{v(0)}; Delete; }{ Volume{v({1:#v()-1})}; Delete; }
        EndIf
        w() = Volume{:};
        Printf("KERNFIELD_VOLUMES_AFTER %g", #w());

        """ : ""
        return """
        // Kernfield STEP → STL work mesh
        SetFactory("OpenCASCADE");
        Geometry.OCCScaling = \(format(scale));
        Merge "\(step)";
        \(fuse)
        Mesh.Algorithm = 6;
        Mesh.MeshSizeFromCurvature = 1;
        Mesh.MinimumElementsPerTwoPi = \(format(perTwoPi));
        Mesh.MeshSizeFactor = \(format(factor));
        Mesh.MeshSizeMax = \(format(clMax));
        Mesh.MeshSizeMin = \(format(clMin));
        Mesh.AngleToleranceFacetOverlap = 0.1;

        Mesh 2;
        \(topologySave)
        Save "\(stl)";
        """
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.8g", value)
    }

    /// Wait in short intervals so a time limit can terminate the child process.
    @discardableResult
    private static func waitForLocalTessellation(_ process: Process, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if Date() >= deadline {
                process.terminate()
                process.waitUntilExit()
                return false
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return true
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
