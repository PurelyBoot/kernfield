//
//  ComputeQuitStopTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class ComputeQuitStopTests: XCTestCase {
    func testColimaQuitStopsContainerThenOwnProfile() throws {
        let script = try XCTUnwrap(DockerComputeBackend.terminationStopScript(
            docker: "/opt/homebrew/bin/docker", dockerContext: "colima-kernfield",
            container: "kernfield-compute", colima: "/opt/homebrew/bin/colima", colimaProfile: "kernfield"
        ))
        let container = try XCTUnwrap(script.range(of: "stop -t 10 'kernfield-compute'"))
        let profile = try XCTUnwrap(script.range(of: "stop --profile 'kernfield'"))
        XCTAssertLessThan(container.lowerBound, profile.lowerBound)
    }

    func testDockerDesktopIsNeverStoppedAndIdleStateDoesNothing() {
        let desktop = DockerComputeBackend.terminationStopScript(
            docker: "/usr/local/bin/docker", dockerContext: "desktop-linux",
            container: "kernfield-compute", colima: nil, colimaProfile: "kernfield"
        )
        XCTAssertEqual(desktop?.contains("colima"), false)
        XCTAssertNil(DockerComputeBackend.terminationStopScript(
            docker: nil, dockerContext: "desktop-linux", container: "kernfield-compute", colima: nil, colimaProfile: "kernfield"
        ))
    }

    func testStopOnQuitDefaultsToOnAndPersists() throws {
        let defaults = makeTemporaryDefaults("quitStop")
        let settings = ComputeSettings(defaults: defaults)
        XCTAssertTrue(settings.stopEnvironmentOnQuit)
        settings.stopEnvironmentOnQuit = false
        XCTAssertFalse(ComputeSettings(defaults: defaults).stopEnvironmentOnQuit)
    }
}
