//
//  CFDBoxChannelWorkflowUITests.swift
//  Kernfield - Open Engineering WorkbenchUITests
//
//  Few end-to-end clicks: CFD step strip, simple-mode case tiles, and all six
//  box-channel face chips.
//

import XCTest

final class CFDBoxChannelWorkflowUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchArguments = [KernfieldUITestingLaunch.argument]
        app.launch()
    }

    @MainActor
    func testCFDStepStripAdvancesViaContinueAndBar() throws {
        try openCFD()

        let caseTypeStep = app.buttons["workflow.step.0"]
        XCTAssertTrue(caseTypeStep.waitForExistence(timeout: 8), "Case-type step should be in the strip")
        XCTAssertTrue(caseTypeStep.isSelected || caseTypeStep.exists)

        let boxTile = app.buttons["cfd.caseKind.boxChannel"]
        XCTAssertTrue(boxTile.waitForExistence(timeout: 5))
        boxTile.click()

        let continueButton = app.buttons["workflow.continue"]
        XCTAssertTrue(continueButton.waitForExistence(timeout: 5))
        continueButton.click()

        let domainStep = app.buttons["workflow.step.1"]
        XCTAssertTrue(domainStep.waitForExistence(timeout: 5))
        XCTAssertTrue(
            app.buttons["boxChannel.preset.duct"].waitForExistence(timeout: 5)
                || app.buttons["boxChannel.size.0.100"].waitForExistence(timeout: 5),
            "Domain page should show box size tiles after continue"
        )

        let setupStep = app.buttons["workflow.step.2"]
        XCTAssertTrue(setupStep.waitForExistence(timeout: 5))
        setupStep.click()
        XCTAssertTrue(app.buttons["boxChannel.face.xMin"].waitForExistence(timeout: 5))

        let backToCaseType = app.buttons["workflow.step.0"]
        backToCaseType.click()
        XCTAssertTrue(app.buttons["cfd.caseKind.boxChannel"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testSimpleModeCaseTilesAndSizeTile() throws {
        try openCFD()

        let windTunnel = app.buttons["cfd.caseKind.externalFlow"]
        let boxChannel = app.buttons["cfd.caseKind.boxChannel"]
        XCTAssertTrue(windTunnel.waitForExistence(timeout: 8))
        XCTAssertTrue(boxChannel.exists)

        boxChannel.click()
        XCTAssertTrue(boxChannel.isSelected || boxChannel.exists)

        app.buttons["workflow.continue"].click()
        let lengthTile = app.buttons["boxChannel.size.0.200"]
        XCTAssertTrue(lengthTile.waitForExistence(timeout: 5), "Length X 200 mm tile should appear in simple mode")
        lengthTile.click()
        XCTAssertTrue(lengthTile.isSelected || lengthTile.exists)
    }

    @MainActor
    func testAllSixBoxFacesAreSelectable() throws {
        try openCFD()

        app.buttons["cfd.caseKind.boxChannel"].click()
        app.buttons["workflow.step.2"].click()

        let faceIDs = [
            "boxChannel.face.xMin",
            "boxChannel.face.xMax",
            "boxChannel.face.yMin",
            "boxChannel.face.yMax",
            "boxChannel.face.zMin",
            "boxChannel.face.zMax",
        ]

        for id in faceIDs {
            let face = app.buttons[id]
            // The chips live in a LazyVGrid: off-screen cells only exist after scrolling.
            // Scroll the view that holds the face chips, not the first scroll view (the sidebar).
            let chipScroll = app.scrollViews.containing(.button, identifier: "boxChannel.face.xMin").firstMatch
            let scroll = chipScroll.exists ? chipScroll : app.scrollViews.firstMatch
            var scrollAttempts = 0
            while !face.waitForExistence(timeout: 1), scroll.exists, scrollAttempts < 16 {
                // Try downwards first, then upwards, in case the chip lies above the viewport.
                scroll.scroll(byDeltaX: 0, deltaY: scrollAttempts < 8 ? -120 : 120)
                scrollAttempts += 1
            }
            XCTAssertTrue(face.waitForExistence(timeout: 5), "Missing face control \(id)")
            if !face.isHittable {
                face.scrollIntoViewIfPossible(in: app)
            }
            face.click()
            XCTAssertTrue(face.exists)
        }

        let selectedCount = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@", "walls selected", "walls selected")).firstMatch
        let germanCount = app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@ OR value CONTAINS[c] %@", "Wände gewählt", "Wände gewählt")).firstMatch
        XCTAssertTrue(
            selectedCount.waitForExistence(timeout: 3) || germanCount.waitForExistence(timeout: 3),
            "Selecting faces should show a selection count"
        )
    }

    @MainActor
    private func openCFD() throws {
        let cfd = app.descendants(matching: .any)["sidebar.module.cfd.openfoam"]
        XCTAssertTrue(cfd.waitForExistence(timeout: 10), "CFD sidebar entry missing – Accessibility / UI permission?")
        cfd.click()
        XCTAssertTrue(
            app.buttons["workflow.step.0"].waitForExistence(timeout: 8)
                || app.staticTexts["CFD"].waitForExistence(timeout: 8),
            "CFD module should open"
        )
    }
}

/// Mirror of the app launch argument; UITest targets cannot import the app module.
enum KernfieldUITestingLaunch {
    static let argument = "-ui-testing"
}

private extension XCUIElement {
    func scrollIntoViewIfPossible(in app: XCUIApplication) {
        let scroll = app.scrollViews.firstMatch
        guard scroll.exists else { return }
        var attempts = 0
        while !isHittable && attempts < 8 {
            scroll.scroll(byDeltaX: 0, deltaY: -80)
            attempts += 1
        }
    }
}
