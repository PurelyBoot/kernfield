//
//  ComputeToolchainPreflightTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class ComputeToolchainPreflightTests: XCTestCase {
    func testPreflightStartsStoppedComputeBeforeCheckingMount() async throws {
        let settings = ComputeSettings(defaults: makeTemporaryDefaults("preflightStart"))
        settings.macPath = "/tmp/kernfield-cases"
        settings.remotePath = "/home/ubuntu/kernfield-cases"
        let backend = MockComputeBackend(status: .stopped, pathMapping: settings.pathMapping)
        backend.execHandler = { _, _ in
            ComputeExecResult(exitCode: 0, standardOutput: "OK:root\n")
        }

        try await ComputeToolchainPreflight(compute: backend, settings: settings).ensureSharedMount()
        XCTAssertTrue(backend.status.isReady)
    }

    func testGuideContainsInstallHints() {
        let gmsh = ComputeToolchainGuide.help(for: [.gmsh])
        XCTAssertTrue(gmsh.message.contains("apt install -y gmsh"))
        XCTAssertTrue(gmsh.title.contains("gmsh"))

        let multi = ComputeToolchainGuide.help(for: [.multipass, .openFOAM])
        XCTAssertTrue(multi.message.contains("brew install --cask multipass") || multi.message.contains("canonical.com/multipass"))
        XCTAssertTrue(multi.message.contains("blockMesh"))
    }

    func testGmshFailedWithMissingCaseIsMountNotMissingBinary() {
        let message = """
        gmsh failed.
        Log: /tmp/kernfield-cases/Benchy/log.gmsh
        bash: line 1: cd: /home/ubuntu/kernfield-cases/Benchy: No such file or directory
        """
        XCTAssertTrue(ComputeToolchainGuide.looksLikeMountFailure(message))
        XCTAssertFalse(ComputeToolchainGuide.looksLikeMissingBinary(message))

        let settings = ComputeSettings(defaults: makeTemporaryDefaults("mountHelp"))
        settings.provider = .multipass
        settings.macPath = "/tmp/kernfield-cases"
        settings.remotePath = "/home/ubuntu/kernfield-cases"
        let help = ComputeToolchainGuide.presentation(
            for: .executionFailed(message),
            settings: settings,
            liveMounts: [
                MultipassMount(macPath: "/Users/me/Kernfield", remotePath: "/home/ubuntu/Kernfield-mac")
            ]
        )
        XCTAssertEqual(help?.title, "Shared mount missing")
        XCTAssertTrue(help?.message.contains("Kernfield-mac") == true)
        XCTAssertFalse(help?.title.contains("gmsh") == true)
    }

    func testKernfieldProgressNotesAreNotMountFailures() {
        let output = """
        Kernfield: could not create a working copy on the VM disk; working in the case folder directly.
        mpirun has detected an attempt to run as root.
        """
        XCTAssertFalse(ComputeToolchainGuide.looksLikeMountFailure(output))
        XCTAssertTrue(ComputeToolchainGuide.looksLikeMountFailure("Checking the shared mount failed"))
    }

    func testContainerMountHelpDoesNotSuggestMultipass() {
        let settings = ComputeSettings(defaults: makeTemporaryDefaults("mountHelp"))
        settings.provider = .colima
        settings.macPath = "/tmp/kernfield-cases"
        settings.remotePath = "/workspace"
        let help = ComputeToolchainGuide.presentation(
            for: .executionFailed("bash: line 1: cd: /workspace/case: No such file or directory"),
            settings: settings
        )
        XCTAssertEqual(help?.title, "Shared mount missing")
        XCTAssertFalse(help?.message.contains("multipass mount") == true)
        XCTAssertTrue(help?.message.contains("Install / repair") == true)
    }

    func testPreflightDetectsMissingGmsh() async throws {
        let settings = ComputeSettings()
        settings.macPath = "/tmp/kernfield-cases"
        settings.remotePath = "/home/ubuntu/kernfield-cases"
        let backend = MockComputeBackend(status: .running, pathMapping: settings.pathMapping)
        backend.execHandler = { command, _ in
            if command.contains("MISSING:root") || command.contains("-d") {
                return ComputeExecResult(exitCode: 0, standardOutput: "OK:root\nOK:case\n")
            }
            return ComputeExecResult(exitCode: 0, standardOutput: "MISSING:gmsh\n")
        }

        let preflight = ComputeToolchainPreflight(compute: backend, settings: settings)
        do {
            try await preflight.ensureRemoteTools([.gmsh], casePath: "/tmp/kernfield-cases/Benchy")
            XCTFail("Expected missing gmsh to throw")
        } catch let error as ComputeBackendError {
            guard case .missingToolchain(let message) = error else {
                return XCTFail("Expected missingToolchain, got \(error)")
            }
            XCTAssertTrue(message.contains("gmsh"))
            XCTAssertTrue(message.contains("apt install"))
        }
    }

    func testPreflightDetectsMissingRemoteRoot() async throws {
        let settings = ComputeSettings()
        settings.macPath = "/tmp/kernfield-cases"
        settings.remotePath = "/home/ubuntu/kernfield-cases"
        let backend = MockComputeBackend(status: .running, pathMapping: settings.pathMapping)
        backend.execHandler = { _, _ in
            ComputeExecResult(exitCode: 0, standardOutput: "MISSING:root\n")
        }

        let preflight = ComputeToolchainPreflight(compute: backend, settings: settings)
        do {
            try await preflight.ensureSharedMount()
            XCTFail("Expected missing mount to throw")
        } catch let error as ComputeBackendError {
            guard case .notReady(let message) = error else {
                return XCTFail("Expected notReady, got \(error)")
            }
            XCTAssertTrue(message.localizedCaseInsensitiveContains("mount"))
            XCTAssertTrue(message.contains("/home/ubuntu/kernfield-cases"))
        }
    }

    func testPreflightPassesWhenToolsPresent() async throws {
        let settings = ComputeSettings()
        settings.macPath = "/tmp/kernfield-cases"
        settings.remotePath = "/home/ubuntu/kernfield-cases"
        let backend = MockComputeBackend(status: .running, pathMapping: settings.pathMapping)
        backend.execHandler = { command, _ in
            if command.contains("-d") {
                return ComputeExecResult(exitCode: 0, standardOutput: "OK:root\n")
            }
            return ComputeExecResult(exitCode: 0, standardOutput: "OK:gmsh\nOK:ccx\n")
        }
        let preflight = ComputeToolchainPreflight(compute: backend, settings: settings)
        try await preflight.ensureRemoteTools([.gmsh, .calculiX])
    }
}
