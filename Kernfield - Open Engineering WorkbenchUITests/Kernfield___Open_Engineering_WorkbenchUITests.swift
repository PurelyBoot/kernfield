//
//  Kernfield___Open_Engineering_WorkbenchUITests.swift
//  Kernfield - Open Engineering WorkbenchUITests
//

import XCTest

final class KernfieldUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    @MainActor
    func testLaunchShowsKernfieldShell() throws {
        let app = XCUIApplication()
        app.launchArguments = [KernfieldUITestingLaunch.argument]
        app.launch()

        let project = app.staticTexts["Untitled Project"]
        let projectDE = app.staticTexts["Unbenanntes Projekt"]
        XCTAssertTrue(
            project.waitForExistence(timeout: 8) || projectDE.waitForExistence(timeout: 8),
            "Shell should show the default project title"
        )
        XCTAssertTrue(
            app.descendants(matching: .any)["sidebar.module.cfd.openfoam"].waitForExistence(timeout: 5)
                || app.staticTexts["CFD"].exists
        )
    }

    @MainActor
    func testLaunchPerformance() throws {
        measure(metrics: [XCTApplicationLaunchMetric()]) {
            let app = XCUIApplication()
            app.launchArguments = [KernfieldUITestingLaunch.argument]
            app.launch()
        }
    }
}
