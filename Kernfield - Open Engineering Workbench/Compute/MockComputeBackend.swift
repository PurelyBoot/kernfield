//
//  MockComputeBackend.swift
//  Kernfield - Open Engineering Workbench
//

import Foundation

/// In-memory backend for unit tests and UI previews (no Multipass).
final class MockComputeBackend: ComputeBackend {
    let id: String
    let displayName: String

    private(set) var status: ComputeBackendStatus
    private(set) var pathMapping: ComputePathMapping?
    private(set) var executedCommands: [String] = []

    var execHandler: ((String, String?) throws -> ComputeExecResult)?

    init(
        id: String = "mock",
        displayName: String = L("Mock Compute"),
        status: ComputeBackendStatus = .stopped,
        pathMapping: ComputePathMapping? = ComputePathMapping(
            macRoot: "/tmp/kernfield-cases",
            remoteRoot: "/home/ubuntu/kernfield-cases"
        )
    ) {
        self.id = id
        self.displayName = displayName
        self.status = status
        self.pathMapping = pathMapping
    }

    func refreshStatus() async {
        // Status is controlled by start/stop in the mock.
    }

    func start() async throws {
        status = .running
    }

    func stop() async throws {
        status = .stopped
    }

    func exec(_ command: String, workingDirectory: String?) async throws -> ComputeExecResult {
        executedCommands.append(command)
        if let execHandler {
            return try execHandler(command, workingDirectory)
        }
        guard status.isReady else {
            throw ComputeBackendError.notReady(L("Mock backend is not running."))
        }
        return ComputeExecResult(exitCode: 0, standardOutput: "ok")
    }

    func exec(_ command: String, workingDirectory: String?, timeoutSeconds: TimeInterval) async throws -> ComputeExecResult {
        _ = timeoutSeconds
        return try await exec(command, workingDirectory: workingDirectory)
    }
}
