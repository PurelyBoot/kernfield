//
//  UndoHistoryTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class UndoHistoryTests: XCTestCase {
    private func makeHistory(_ model: WorkbenchModel) -> UndoHistory {
        UndoHistory(model: model, debounce: .milliseconds(60), settle: .milliseconds(30))
    }

    /// Lets observation callbacks and the debounce run.
    private func settle(_ milliseconds: Int = 250) async throws {
        try await Task.sleep(for: .milliseconds(milliseconds))
    }

    func testSnapshotCapturesAndRestoresInputs() {
        let model = WorkbenchModel()
        let before = WorkbenchInputSnapshot(model: model)
        model.cfdSettings.inletVelocity += 7
        model.femSettings.elementSizeMillimetres += 1
        model.cadDocument.name = "Bracket"
        let after = WorkbenchInputSnapshot(model: model)
        XCTAssertNotEqual(before, after)
        before.apply(to: model)
        XCTAssertEqual(WorkbenchInputSnapshot(model: model), before)
        XCTAssertNotEqual(model.cadDocument.name, "Bracket")
    }

    func testStepTitlesNameTheChangedInput() {
        let model = WorkbenchModel()
        let before = WorkbenchInputSnapshot(model: model)
        var after = before
        after.cfd.inletVelocity += 1
        XCTAssertEqual(before.changeTitle(to: after), "Change inlet velocity")
        after.cfd.writeInterval += 1
        XCTAssertEqual(before.changeTitle(to: after), "Change CFD settings")
        after.fem.elementSizeMillimetres += 1
        XCTAssertEqual(before.changeTitle(to: after), "Change settings")
        var cad = before
        cad.cad.name = "Changed"
        XCTAssertEqual(before.changeTitle(to: cad), "Edit CAD model")
    }

    func testRapidEditsBecomeOneDebouncedStep() async throws {
        let model = WorkbenchModel()
        let history = makeHistory(model)
        let original = model.cfdSettings.inletVelocity
        // Typing "123": three updates in quick succession.
        for value in [1.0, 12.0, 123.0] {
            model.cfdSettings.inletVelocity = value
            try await settle(10)
        }
        XCTAssertTrue(history.undoSteps.isEmpty, "the debounce is still running")
        try await settle()
        XCTAssertEqual(history.undoSteps.count, 1)
        XCTAssertEqual(history.undoTitle, "Change inlet velocity")

        history.undo()
        XCTAssertEqual(model.cfdSettings.inletVelocity, original)
        try await settle()
        XCTAssertTrue(history.undoSteps.isEmpty, "restoring must not record a new step")
        XCTAssertEqual(history.redoSteps.count, 1)
    }

    func testRedoAfterUndoAndNewEditClearsRedo() async throws {
        let model = WorkbenchModel()
        let history = makeHistory(model)
        model.thermalSettings.ambientCelsius = 31
        try await settle()
        model.rocketSettings.chamberPressureBar = 42
        try await settle()
        XCTAssertEqual(history.undoSteps.map(\.title), ["Change ambient temperature", "Change chamber pressure"])

        history.undo()
        history.undo()
        XCTAssertNotEqual(model.thermalSettings.ambientCelsius, 31)
        XCTAssertNotEqual(model.rocketSettings.chamberPressureBar, 42)
        try await settle()

        history.redo()
        XCTAssertEqual(model.thermalSettings.ambientCelsius, 31)
        XCTAssertNotEqual(model.rocketSettings.chamberPressureBar, 42)
        XCTAssertTrue(history.canRedo)
        try await settle()

        model.gearSizingSettings.targetRatio = 3.3
        try await settle()
        XCTAssertFalse(history.canRedo, "a new edit discards the redo branch")
        XCTAssertEqual(history.undoTitle, "Change target ratio")
    }

    func testViewReactionsAfterUndoAreReverted() async throws {
        let model = WorkbenchModel()
        let history = makeHistory(model)
        let original = model.cfdSettings
        model.cfdSettings.inletVelocity = 55
        try await settle()
        history.undo()
        // A view's onChange handler reacting to the restored value.
        model.cfdSettings.turbulenceModel = "Laminar"
        try await settle()
        XCTAssertEqual(model.cfdSettings, original)
        XCTAssertTrue(history.undoSteps.isEmpty)
    }

    func testUndoManagerShowsStepTitles() async throws {
        let model = WorkbenchModel()
        let history = makeHistory(model)
        let manager = UndoManager()
        manager.groupsByEvent = false
        history.attach(manager)
        manager.beginUndoGrouping()
        model.cfdSettings.inletVelocity = 21
        try await settle()
        manager.endUndoGrouping()
        XCTAssertTrue(manager.canUndo)
        XCTAssertEqual(manager.undoActionName, "Change inlet velocity")
        manager.undo()
        XCTAssertNotEqual(model.cfdSettings.inletVelocity, 21)
        XCTAssertTrue(manager.canRedo)
        try await settle()
        manager.redo()
        XCTAssertEqual(model.cfdSettings.inletVelocity, 21)
    }

    func testProjectSwitchClearsHistory() async throws {
        let model = WorkbenchModel()
        let history = makeHistory(model)
        model.cfdSettings.inletVelocity = 9
        try await settle()
        XCTAssertTrue(history.canUndo)

        model.project = EngineeringProject.blank(named: "Other")
        model.resetProjectModuleState()
        try await settle()
        XCTAssertFalse(history.canUndo)
        XCTAssertFalse(history.canRedo)
        XCTAssertNil(history.undo(), "settings of the previous project cannot be restored")
    }
}
