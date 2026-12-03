//
//  ComputeBackendMockTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class ComputeBackendMockTests: XCTestCase {
    func testMultipassSocketFailureOffersStartRecovery() {
        let output = "start failed: cannot connect to the multipass socket"
        XCTAssertTrue(MultipassComputeBackend.isServiceUnavailable(output))
        XCTAssertTrue(MultipassComputeBackend.failureMessage(output, fallback: "").localizedCaseInsensitiveContains("start"))
        XCTAssertFalse(MultipassComputeBackend.isServiceUnavailable("VM kernfield is stopped"))
    }

    func testOnlyVMStartedInThisSessionStopsOnQuit() async throws {
        let defaults = makeTemporaryDefaults("vmOwnership")
        let settings = ComputeSettings(defaults: defaults)
        settings.macPath = ""
        let runner = VMOwnershipRunner(state: "Stopped")
        let backend = MultipassComputeBackend(settings: settings, runner: runner)

        try await backend.start()
        XCTAssertTrue(backend.startedByKernfield)
        await backend.stopOnApplicationTerminationIfOwned()
        XCTAssertEqual(runner.stopCount, 1)
        XCTAssertFalse(backend.startedByKernfield)

        let alreadyRunning = VMOwnershipRunner(state: "Running")
        let existingBackend = MultipassComputeBackend(settings: settings, runner: alreadyRunning)
        try await existingBackend.start()
        XCTAssertFalse(existingBackend.startedByKernfield)
        await existingBackend.stopOnApplicationTerminationIfOwned()
        XCTAssertEqual(alreadyRunning.stopCount, 0)
    }

    func testMockStartStopAndExec() async throws {
        let backend = MockComputeBackend(status: .stopped)

        XCTAssertFalse(backend.status.isReady)
        try await backend.start()
        XCTAssertTrue(backend.status.isReady)

        let result = try await backend.exec("echo hello", workingDirectory: "/tmp")
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(backend.executedCommands, ["echo hello"])

        try await backend.stop()
        XCTAssertFalse(backend.status.isReady)

        do {
            _ = try await backend.exec("should-fail", workingDirectory: nil)
            XCTFail("Expected notReady error")
        } catch let error as ComputeBackendError {
            guard case .notReady = error else {
                return XCTFail("Unexpected error \(error)")
            }
        }
    }

    func testPathMapping() {
        let mapping = ComputePathMapping(
            macRoot: "/Users/me/Cases",
            remoteRoot: "/home/ubuntu/Cases"
        )
        XCTAssertEqual(
            mapping.remotePath(forMacPath: "/Users/me/Cases/wing"),
            "/home/ubuntu/Cases/wing"
        )
        XCTAssertNil(mapping.remotePath(forMacPath: "/elsewhere"))
    }

    func testMountPathSanitizationStripsLineSeparator() {
        let dirty = "/home/ubuntu/Kernfield-mac\u{2028}"
        XCTAssertEqual(
            MultipassComputeBackend.sanitizedPath(dirty),
            "/home/ubuntu/Kernfield-mac"
        )
    }

    func testPreferredMountReconcilesCaseMismatch() {
        let mounts = [
            MultipassMount(
                macPath: "/Users/example/Kernfield",
                remotePath: "/home/ubuntu/Kernfield-mac"
            )
        ]
        let matched = MultipassComputeBackend.preferredMount(
            for: "/Users/example/Kernfield",
            in: mounts
        )
        XCTAssertEqual(matched?.remotePath, "/home/ubuntu/Kernfield-mac")
    }

    func testApplyInfoOverwritesStaleRemotePathCasing() {
        let settings = ComputeSettings(defaults: makeTemporaryDefaults("applyInfo"))
        settings.macPath = "/Users/example/Kernfield"
        settings.remotePath = "/home/ubuntu/kernfield-mac" // wrong case

        let backend = MultipassComputeBackend(settings: settings)
        backend.apply(
            info: MultipassVMInfo(
                name: "kernfield",
                state: "Running",
                mounts: [
                    MultipassMount(
                        macPath: "/Users/example/Kernfield",
                        remotePath: "/home/ubuntu/Kernfield-mac"
                    )
                ]
            )
        )

        XCTAssertEqual(settings.remotePath, "/home/ubuntu/Kernfield-mac")
        XCTAssertEqual(backend.pathMapping?.remoteRoot, "/home/ubuntu/Kernfield-mac")
    }

    func testOpenFOAMAdapterStubsAreNotImplemented() async {
        let backend = MockComputeBackend(status: .running)
        let adapter = OpenFOAMSolverAdapter(compute: backend)
        let project = EngineeringProject.blank(named: "Stub")

        await assertNotImplemented {
            try await adapter.prepareCase(project: project)
        }
        await assertNotImplemented {
            try await adapter.mesh(project: project)
        }
        await assertNotImplemented {
            try await adapter.run(project: project)
        }
    }

    func testMultipassJSONParsing() {
        let json = """
        {
          "info": {
            "openfoam13": {
              "state": "Running",
              "mounts": {
                "/home/ubuntu/Cases": {
                  "source_path": "/Users/me/Cases"
                }
              }
            }
          }
        }
        """
        let info = MultipassComputeBackend.parseVMInfo(from: json)
        XCTAssertEqual(info?.name, "openfoam13")
        XCTAssertEqual(info?.state, "Running")
        XCTAssertEqual(info?.mounts.first?.macPath, "/Users/me/Cases")
        XCTAssertEqual(info?.mounts.first?.remotePath, "/home/ubuntu/Cases")
    }

    func testVMRuntimeMetricsParsing() {
        let metrics = MultipassComputeBackend.parseRuntimeMetrics(
            from: "KERNFIELD_VM|83.4|8120|23968|12|snappyHexMesh|99.8\n",
            now: Date(timeIntervalSince1970: 1)
        )
        XCTAssertEqual(metrics?.cpuPercent, 83.4)
        XCTAssertEqual(metrics?.memoryUsedMiB, 8120)
        XCTAssertEqual(metrics?.coreCount, 12)
        XCTAssertEqual(metrics?.busiestProcess, "snappyHexMesh")
        XCTAssertEqual(metrics?.busiestProcessCPUPercent, 99.8)
    }

    private func assertNotImplemented(_ operation: () async throws -> Void) async {
        do {
            try await operation()
            XCTFail("Expected notImplemented")
        } catch let error as SolverAdapterError {
            guard case .notImplemented = error else {
                return XCTFail("Unexpected SolverAdapterError \(error)")
            }
        } catch {
            XCTFail("Unexpected error \(error)")
        }
    }
}

private final class VMOwnershipRunner: MultipassProcessRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var state: String
    private var stops = 0

    init(state: String) { self.state = state }

    var stopCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return stops
    }

    func runMultipass(arguments: [String], timeoutSeconds: TimeInterval?) -> (output: String, exitCode: Int32) {
        lock.lock()
        defer { lock.unlock() }
        switch arguments.first {
        case "start": state = "Running"
        case "stop": state = "Stopped"; stops += 1
        case "info":
            return ("{\"info\":{\"kernfield\":{\"state\":\"\(state)\",\"mounts\":{}}}}", 0)
        default: break
        }
        return ("", 0)
    }
}
