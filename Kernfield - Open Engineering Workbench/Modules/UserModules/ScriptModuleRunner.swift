//
//  ScriptModuleRunner.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum ScriptModuleRunError: LocalizedError, Equatable {
    case notTrusted
    case launchFailed(String)
    case failed(status: Int32, output: String)
    case timedOut(Double)
    case computeNotReady(String)
    case unreadableOutput(String)

    var errorDescription: String? {
        switch self {
        case .notTrusted:
            return L("Allow this module in Settings → Modules before running it.")
        case .launchFailed(let detail):
            return L("The module command could not be started: \(detail)")
        case .failed(let status, let output):
            return L("The module script ended with status \(Int(status)).") + (output.isEmpty ? "" : "\n" + output)
        case .timedOut(let seconds):
            return L("The module script was stopped after \(Int(seconds)) s (timeoutSeconds in module.json).")
        case .computeNotReady(let detail):
            return detail
        case .unreadableOutput(let detail):
            return L("output.json could not be read: \(detail)")
        }
    }
}

/// Everything the script gets in input.json.
struct ScriptModuleInputFile: Codable, Equatable, Sendable {
    struct Geometry: Codable, Equatable, Sendable {
        var stlPath: String
    }

    var module: String
    var inputs: [String: ScriptModuleValue]
    var geometry: Geometry?
    var projectName: String
    var runDirectory: String
}

struct ScriptModuleRunResult: Equatable, Sendable {
    var output: ScriptModuleOutput
    var runDirectory: URL
    /// Last lines the script printed (shown when it wrote no output.json).
    var log: String
}

/// Runs a user module: writes input.json into a fresh run folder, starts the
/// command in the module folder and reads output.json back.
struct ScriptModuleRunner {
    static let inputFileName = "input.json"
    static let outputFileName = "output.json"
    static let logFileName = "log.txt"

    /// GUI apps start with a minimal PATH; add the usual tool locations.
    static let searchPath = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    /// `PROGRESS 0.4 Meshing` → (0.4, "Meshing").
    static func progress(fromLine line: Substring) -> (Double, String)? {
        let parts = line.split(separator: " ", maxSplits: 2)
        guard parts.count >= 2, parts[0] == "PROGRESS", let value = Double(parts[1]) else { return nil }
        return (min(max(value, 0), 1), parts.count > 2 ? String(parts[2]) : "")
    }

    static func environment(input: URL, output: URL, runDirectory: URL, moduleFolder: URL) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath + (env["PATH"].map { ":" + $0 } ?? "")
        env["KERNFIELD_INPUT"] = input.path
        env["KERNFIELD_OUTPUT"] = output.path
        env["KERNFIELD_RUN_DIR"] = runDirectory.path
        env["KERNFIELD_MODULE_DIR"] = moduleFolder.path
        env["PYTHONUNBUFFERED"] = "1"
        return env
    }

    static func writeInput(_ input: ScriptModuleInputFile, to runDirectory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: runDirectory, withIntermediateDirectories: true)
        let url = runDirectory.appendingPathComponent(inputFileName)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(input).write(to: url, options: .atomic)
        return url
    }

    static func readOutput(runDirectory: URL) throws -> ScriptModuleOutput? {
        let url = runDirectory.appendingPathComponent(outputFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        do {
            return try JSONDecoder().decode(ScriptModuleOutput.self, from: data)
        } catch {
            throw ScriptModuleRunError.unreadableOutput(error.localizedDescription)
        }
    }

    // MARK: Mac

    static func runOnMac(
        manifest: ScriptModuleManifest,
        moduleFolder: URL,
        input: ScriptModuleInputFile,
        runDirectory: URL,
        onProgress: @escaping @Sendable (Double, String) -> Void
    ) async throws -> ScriptModuleRunResult {
        let inputURL = try writeInput(input, to: runDirectory)
        let outputURL = runDirectory.appendingPathComponent(outputFileName)
        let logURL = runDirectory.appendingPathComponent(logFileName)
        FileManager.default.createFile(atPath: logURL.path, contents: nil)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = manifest.command
        process.currentDirectoryURL = moduleFolder
        process.environment = environment(input: inputURL, output: outputURL, runDirectory: runDirectory, moduleFolder: moduleFolder)
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        let collector = LineCollector(logURL: logURL, onProgress: onProgress)
        pipe.fileHandleForReading.readabilityHandler = { handle in
            collector.append(handle.availableData)
        }

        let status: Int32 = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Int32, Error>) in
                process.terminationHandler = { finished in
                    continuation.resume(returning: finished.terminationStatus)
                }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: ScriptModuleRunError.launchFailed(error.localizedDescription))
                    return
                }
                let timeout = manifest.timeoutSeconds
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                    if process.isRunning {
                        collector.timedOut = true
                        process.terminate()
                    }
                }
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        collector.append(pipe.fileHandleForReading.readDataToEndOfFile())

        try Task.checkCancellation()
        if collector.timedOut { throw ScriptModuleRunError.timedOut(manifest.timeoutSeconds) }
        let log = collector.tail
        guard status == 0 else { throw ScriptModuleRunError.failed(status: status, output: log) }
        let output = try readOutput(runDirectory: runDirectory)
            ?? ScriptModuleOutput(messages: log.isEmpty ? [L("The script wrote no output.json.")] : [log])
        return ScriptModuleRunResult(output: output, runDirectory: runDirectory, log: log)
    }

    // MARK: Compute container

    /// The module folder and input are staged under the shared case mount,
    /// run there in the container, and the run folder is copied back.
    static func remoteCommand(bootstrap: String, remoteStage: String, command: [String]) -> String {
        let program = command.map(ShellQuoting.quote).joined(separator: " ")
        return """
        \(bootstrap); \
        cd \(ShellQuoting.quote(remoteStage + "/module")) || exit 1; \
        export KERNFIELD_INPUT=\(ShellQuoting.quote(remoteStage + "/run/" + inputFileName)); \
        export KERNFIELD_OUTPUT=\(ShellQuoting.quote(remoteStage + "/run/" + outputFileName)); \
        export KERNFIELD_RUN_DIR=\(ShellQuoting.quote(remoteStage + "/run")); \
        export KERNFIELD_MODULE_DIR=\(ShellQuoting.quote(remoteStage + "/module")); \
        export PYTHONUNBUFFERED=1; \
        \(program) >\(ShellQuoting.quote(remoteStage + "/run/" + logFileName)) 2>&1; \
        status=$?; \
        echo "__KERNFIELD_EXIT__${status}"; \
        tail -n 20 \(ShellQuoting.quote(remoteStage + "/run/" + logFileName)) 2>/dev/null || true; \
        exit $status
        """
    }

    static func runInCompute(
        manifest: ScriptModuleManifest,
        moduleFolder: URL,
        input: ScriptModuleInputFile,
        runDirectory: URL,
        compute: any ComputeBackend,
        settings: ComputeSettings
    ) async throws -> ScriptModuleRunResult {
        guard let mapping = compute.pathMapping ?? settings.pathMapping, !settings.macPath.isEmpty else {
            throw ScriptModuleRunError.computeNotReady(L("Mac/remote mount paths are not configured."))
        }
        let stage = URL(fileURLWithPath: settings.macPath, isDirectory: true)
            .appendingPathComponent("kernfield-modules", isDirectory: true)
            .appendingPathComponent(runDirectory.lastPathComponent, isDirectory: true)
        let fm = FileManager.default
        try? fm.removeItem(at: stage)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        try fm.copyItem(at: moduleFolder, to: stage.appendingPathComponent("module"))
        var staged = input
        guard let remoteStage = mapping.remotePath(forMacPath: stage.path) else {
            throw ScriptModuleRunError.computeNotReady(L("The module stage is not under the shared mount (\(mapping.macRoot))."))
        }
        staged.runDirectory = remoteStage + "/run"
        if let geometry = input.geometry {
            // The STL has to be reachable from the container too.
            let copy = stage.appendingPathComponent("run/geometry.stl")
            try fm.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.copyItem(at: URL(fileURLWithPath: geometry.stlPath), to: copy)
            staged.geometry = .init(stlPath: remoteStage + "/run/geometry.stl")
        }
        _ = try writeInput(staged, to: stage.appendingPathComponent("run"))

        let bootstrapPath = settings.environmentBootstrapPath.isEmpty
            ? ComputeSettings.defaultEnvironmentBootstrapPath
            : settings.environmentBootstrapPath
        let result = try await compute.exec(
            remoteCommand(bootstrap: "source \(ShellQuoting.quote(bootstrapPath))", remoteStage: remoteStage, command: manifest.command),
            workingDirectory: nil
        )
        // Bring the run folder back next to the project exports.
        try fm.createDirectory(at: runDirectory, withIntermediateDirectories: true)
        for item in (try? fm.contentsOfDirectory(at: stage.appendingPathComponent("run"), includingPropertiesForKeys: nil)) ?? [] {
            let target = runDirectory.appendingPathComponent(item.lastPathComponent)
            try? fm.removeItem(at: target)
            try? fm.copyItem(at: item, to: target)
        }
        let log = (try? String(contentsOf: runDirectory.appendingPathComponent(logFileName), encoding: .utf8))
            .map { String($0.suffix(4000)) } ?? result.standardOutput
        guard result.succeeded else {
            throw ScriptModuleRunError.failed(status: 1, output: log)
        }
        let output = try readOutput(runDirectory: runDirectory)
            ?? ScriptModuleOutput(messages: [log.isEmpty ? L("The script wrote no output.json.") : log])
        return ScriptModuleRunResult(output: output, runDirectory: runDirectory, log: log)
    }
}

/// Collects script output into log.txt and reports PROGRESS lines.
private final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var lines: [String] = []
    private let log: FileHandle?
    private let onProgress: @Sendable (Double, String) -> Void
    var timedOut = false

    init(logURL: URL, onProgress: @escaping @Sendable (Double, String) -> Void) {
        log = try? FileHandle(forWritingTo: logURL)
        self.onProgress = onProgress
    }

    deinit { try? log?.close() }

    func append(_ data: Data) {
        guard !data.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        try? log?.write(contentsOf: data)
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0A) {
            let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
            buffer.removeSubrange(buffer.startIndex...newline)
            if let (value, text) = ScriptModuleRunner.progress(fromLine: Substring(line)) {
                onProgress(value, text)
            } else {
                lines.append(line)
                if lines.count > 40 { lines.removeFirst(lines.count - 40) }
            }
        }
    }

    var tail: String {
        lock.lock()
        defer { lock.unlock() }
        let rest = String(decoding: buffer, as: UTF8.self)
        return (lines + (rest.isEmpty ? [] : [rest])).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
