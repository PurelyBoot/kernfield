import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class KernfieldToolchainManagerTests: XCTestCase {
    func testDockerDesktopInstallerUsesTerminalStatusHandshake() {
        let script = InteractiveDockerDesktopInstaller.commandScript(
            resultPath: "/tmp/kernfield test/result",
            logPath: "/tmp/kernfield test/install.log"
        )
        XCTAssertTrue(script.hasPrefix("#!/bin/zsh"))
        XCTAssertTrue(script.contains("brew install --cask docker-desktop"))
        XCTAssertTrue(script.contains("trap finish EXIT"))
        XCTAssertTrue(script.contains("print -r -- success >"))
        XCTAssertTrue(script.contains("'/tmp/kernfield test/result'"))
    }

    func testDockerPlanUsesOwnedImageAndPreservesProjectData() {
        let defaults = makeTemporaryDefaults("toolchainManager")
        let settings = ComputeSettings(defaults: defaults)
        settings.provider = .docker
        settings.macPath = "/tmp/Kernfield cases"
        settings.remotePath = "/workspace"
        let install = KernfieldToolchainManager.installationScript(settings: settings)
        let remove = KernfieldToolchainManager.uninstallScript(settings: settings)
        XCTAssertTrue(install.contains("openfoam13"))
        XCTAssertTrue(install.contains("--label org.kernfield.managed=true"))
        XCTAssertTrue(install.contains("'/tmp/Kernfield cases'"))
        XCTAssertTrue(remove.contains("org.kernfield.managed"))
        XCTAssertFalse(remove.contains("rm -rf '/tmp/Kernfield cases'"))
        XCTAssertFalse(remove.contains("brew uninstall"))
    }

    func testColimaPlanUsesOwnProfileContextAndResources() {
        let defaults = makeTemporaryDefaults("toolchainManager")
        let settings = ComputeSettings(defaults: defaults)
        settings.provider = .colima
        settings.macPath = "/tmp/Kernfield cases"
        settings.remotePath = "/workspace"
        settings.resourceMode = .manual
        settings.manualCPUs = 6
        settings.manualMemoryGiB = 12
        settings.manualDiskGiB = 60
        let host = HostHardware(logicalCores: 10, performanceCores: 8, memoryGiB: 32, freeDiskGiB: 500, isAppleSilicon: true)
        let install = KernfieldToolchainManager.installationScript(settings: settings, host: host)
        XCTAssertTrue(install.contains("--profile kernfield --cpu 6 --memory 12 --disk 60"))
        XCTAssertTrue(install.contains("--vm-type vz"))
        XCTAssertFalse(install.contains("rosetta"), "OpenFOAM 13 has native arm64 packages")
        XCTAssertFalse(install.contains("linux/amd64"))
        XCTAssertTrue(install.contains("kernfield-compute:13-native"))
        XCTAssertTrue(install.contains("--shm-size 2g"), "MPI needs more than Docker's 64 MB /dev/shm")
        XCTAssertTrue(install.contains("OMPI_ALLOW_RUN_AS_ROOT=1"))
        XCTAssertTrue(DockerComputeBackend.execEnvironment.contains("OMPI_ALLOW_RUN_AS_ROOT_CONFIRM=1"))
        XCTAssertTrue(install.contains("DOCKER_CONTEXT=colima-kernfield"))
        XCTAssertFalse(install.contains("--cpus 6"), "Colima sizes the VM; the container itself is not limited.")
        let remove = KernfieldToolchainManager.uninstallScript(settings: settings)
        XCTAssertTrue(remove.contains("colima delete --profile kernfield"))
        XCTAssertFalse(remove.contains("--profile default"))
    }

    func testMultipassLaunchIsSizedFromPlan() {
        let defaults = makeTemporaryDefaults("toolchainManager")
        let settings = ComputeSettings(defaults: defaults)
        settings.provider = .multipass
        settings.resourceMode = .manual
        settings.manualCPUs = 4
        settings.manualMemoryGiB = 8
        settings.manualDiskGiB = 40
        let host = HostHardware(logicalCores: 8, performanceCores: 4, memoryGiB: 16, freeDiskGiB: 200, isAppleSilicon: false)
        let install = KernfieldToolchainManager.installationScript(settings: settings, host: host)
        XCTAssertTrue(install.contains("--cpus 4 --memory 8G --disk 40G"))
    }

    func testRecommendedResourcesLeaveHeadroomOnSmallAndLargeMacs() {
        let air = ComputeResourcePlan.recommended(for: HostHardware(logicalCores: 8, performanceCores: 4, memoryGiB: 8, freeDiskGiB: 100, isAppleSilicon: true))
        XCTAssertEqual(air.cpus, 6)
        XCTAssertEqual(air.memoryGiB, 4)
        XCTAssertEqual(air.diskGiB, 30)
        let studio = ComputeResourcePlan.recommended(for: HostHardware(logicalCores: 24, performanceCores: 16, memoryGiB: 128, freeDiskGiB: 2_000, isAppleSilicon: true))
        XCTAssertEqual(studio.cpus, 20)
        XCTAssertEqual(studio.memoryGiB, 64)
        XCTAssertEqual(studio.diskGiB, 100)
        let tiny = ComputeResourcePlan.recommended(for: HostHardware(logicalCores: 2, performanceCores: 2, memoryGiB: 4, freeDiskGiB: nil, isAppleSilicon: false))
        XCTAssertEqual(tiny.cpus, 2)
        XCTAssertEqual(tiny.memoryGiB, 4)
    }

    func testManualResourcesAreClampedToHost() {
        let host = HostHardware(logicalCores: 8, performanceCores: 4, memoryGiB: 16, freeDiskGiB: 100, isAppleSilicon: true)
        let plan = ComputeResourcePlan(cpus: 64, memoryGiB: 64, diskGiB: 1).clamped(to: host)
        XCTAssertEqual(plan, ComputeResourcePlan(cpus: 8, memoryGiB: 14, diskGiB: 10))
    }

    func testMultipassRemovalRequiresOwnershipMarker() {
        let defaults = makeTemporaryDefaults("toolchainManager")
        let settings = ComputeSettings(defaults: defaults)
        settings.provider = .multipass
        let script = KernfieldToolchainManager.uninstallScript(settings: settings)
        XCTAssertTrue(script.contains("/etc/kernfield-managed"))
        XCTAssertFalse(script.contains("multipass purge"))
        XCTAssertFalse(script.contains("rm -rf"))
    }
}
