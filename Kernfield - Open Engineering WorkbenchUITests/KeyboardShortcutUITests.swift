//
//  KeyboardShortcutUITests.swift
//  Kernfield - Open Engineering WorkbenchUITests
//
//  Keyboard walkthrough: ⇧⌘C and the CAD menu reach the studio, a click
//  into a text field keeps keyboard focus, and CAD sketch tool shortcuts
//  (⌃⇧L/R/C/A/D/F/⌫) never swallow text typed into a field.
//

import XCTest

final class KeyboardShortcutUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Launches, opens the CAD studio with ⇧⌘C and optionally starts an XY
    /// sketch through the CAD menu (English or German UI).
    @MainActor
    private func launchCADStudio(startSketch: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = [KernfieldUITestingLaunch.argument]
        app.launch()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10), "Main window missing")

        app.typeKey("c", modifierFlags: [.command, .shift])

        let cadMenu = app.menuBars.menuBarItems["CAD"]
        XCTAssertTrue(cadMenu.waitForExistence(timeout: 8), "CAD menu missing")
        let sketchXY = cadMenu.menus.menuItems.matching(
            NSPredicate(format: "title IN %@", ["Sketch on XY Plane", "Skizze auf XY-Ebene"])
        ).firstMatch
        let deadline = Date().addingTimeInterval(10)
        repeat {
            cadMenu.click()
            if sketchXY.waitForExistence(timeout: 1), sketchXY.isEnabled { break }
            app.typeKey(.escape, modifierFlags: [])
        } while Date() < deadline
        XCTAssertTrue(sketchXY.isEnabled, "CAD studio did not become active after ⇧⌘C")
        if startSketch { sketchXY.click() } else { app.typeKey(.escape, modifierFlags: []) }
        return app
    }

    @MainActor
    private func typeIntoNameField(of app: XCUIApplication) -> String {
        let named = app.textFields["cad.studio.name"]
        let nameField = named.waitForExistence(timeout: 2) ? named : app.textFields.firstMatch
        XCTAssertTrue(nameField.waitForExistence(timeout: 8), "CAD name field missing")
        nameField.click()
        XCTAssertEqual(nameField.value(forKey: "hasKeyboardFocus") as? Bool, true,
                       "Clicking a text field must give it keyboard focus")
        app.typeKey("a", modifierFlags: .command)
        app.typeText("Card frame")
        // Plain ⌫ must edit text; sketch delete is ⌃⇧⌫ and must not fire here.
        app.typeKey(.delete, modifierFlags: [])
        return nameField.value as? String ?? ""
    }

    /// Regression: a window-wide tap gesture used to clear focus right after
    /// every click, so no text field in the detail area accepted typing.
    @MainActor
    func testClickIntoTextFieldKeepsKeyboardFocus() throws {
        let app = launchCADStudio(startSketch: false)
        XCTAssertEqual(typeIntoNameField(of: app), "Card fram")
    }

    /// Typing a name containing the tool letters and Backspace while sketching
    /// must edit the text, not switch tools or delete geometry.
    @MainActor
    func testSketchToolLettersDoNotStealTextFieldInput() throws {
        let app = launchCADStudio(startSketch: true)
        XCTAssertEqual(typeIntoNameField(of: app), "Card fram",
                       "Single-key CAD shortcuts swallowed text input")
    }
}
