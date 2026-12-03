//
//  ComputeBackend.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

enum ComputeBackendStatus: Equatable, Sendable {
    case unknown
    case unavailable(reason: String)
    case stopped
    case starting
    case running
    case stopping
    case error(message: String)

    var isReady: Bool {
        if case .running = self { return true }
        return false
    }
}

struct ComputePathMapping: Equatable, Sendable {
    var macRoot: String
    var remoteRoot: String

    func remotePath(forMacPath macPath: String) -> String? {
        let mac = macRoot.hasSuffix("/") ? String(macRoot.dropLast()) : macRoot
        let remote = remoteRoot.hasSuffix("/") ? String(remoteRoot.dropLast()) : remoteRoot
        guard !mac.isEmpty else { return nil }

        var path = macPath
        if path.hasSuffix("/") { path = String(path.dropLast()) }
        guard path == mac || path.hasPrefix(mac + "/") else { return nil }
        let relative = String(path.dropFirst(mac.count))
        return remote + relative
    }
}

struct ComputeExecResult: Equatable, Sendable {
    var exitCode: Int32
    var standardOutput: String

    nonisolated var succeeded: Bool { exitCode == 0 }
}

enum ComputeBackendError: LocalizedError, Equatable {
    case notImplemented(String)
    case notReady(String)
    case executionFailed(String)
    case timedOut(String)
    case missingToolchain(String)

    var errorDescription: String? {
        switch self {
        case .notImplemented(let detail):
            return detail
        case .notReady(let detail):
            return detail
        case .executionFailed(let detail):
            return detail
        case .timedOut(let detail):
            return detail
        case .missingToolchain(let detail):
            return detail
        }
    }
}

/// Abstraction over where solvers run (local VM, remote host, future HPC).
protocol ComputeBackend: AnyObject {
    var id: String { get }
    var displayName: String { get }
    var status: ComputeBackendStatus { get }
    var pathMapping: ComputePathMapping? { get }
    /// Optional progress surfaced by managed backends. Native/remote backends
    /// may leave the default presentation in place.
    var operationProgress: Double { get }
    var operationDetail: String { get }

    func refreshStatus() async
    func start() async throws
    func stop() async throws
    func exec(_ command: String, workingDirectory: String?) async throws -> ComputeExecResult
    /// Same as `exec`, but fails with `timedOut` if the process exceeds `timeoutSeconds`.
    func exec(_ command: String, workingDirectory: String?, timeoutSeconds: TimeInterval) async throws -> ComputeExecResult
    func clearOperationPresentation()
    /// Mount management is specific to managed-VM backends. Other backends use
    /// their own workspace strategy and retain the default unsupported result.
    func applyMount(macPath: String, remotePath: String) async throws
}

extension ComputeBackend {
    var operationProgress: Double { 0 }
    var operationDetail: String { "" }

    func exec(_ command: String, workingDirectory: String?, timeoutSeconds: TimeInterval) async throws -> ComputeExecResult {
        // Default: ignore timeout (backends that support it override).
        _ = timeoutSeconds
        return try await exec(command, workingDirectory: workingDirectory)
    }

    func clearOperationPresentation() {}

    func applyMount(macPath: String, remotePath: String) async throws {
        _ = macPath; _ = remotePath
        throw ComputeBackendError.notImplemented(L("This compute backend does not manage shared VM mounts."))
    }
}
