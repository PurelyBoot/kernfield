//
//  ModuleCaseWorkflowTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  The shared case scaffold derives back/continue targets and the slide
//  direction from `stepIndex`. These checks keep every module's step model
//  consistent with that contract.
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class ModuleCaseWorkflowTests: XCTestCase {
    private func assertConsistent<Step: CaseWorkflowStep & CaseIterable>(
        _ type: Step.Type, file: StaticString = #filePath, line: UInt = #line
    ) {
        let steps = Array(type.allCases)
        XCTAssertGreaterThan(steps.count, 1, file: file, line: line)
        for (position, step) in steps.enumerated() {
            XCTAssertEqual(step.stepIndex, position, "\(step) has a step index out of order", file: file, line: line)
            XCTAssertFalse(step.stepTitle.isEmpty, file: file, line: line)
            XCTAssertFalse(step.stepSystemImage.isEmpty, file: file, line: line)
        }
        XCTAssertEqual(Set(steps.map(\.id)).count, steps.count, "Step ids must be unique", file: file, line: line)
    }

    func testEveryModuleStepModelMatchesTheScaffoldContract() {
        assertConsistent(FEMCaseStep.self)
        assertConsistent(ThermalWorkbenchStep.self)
        assertConsistent(TopologyOptimizationWorkbenchStep.self)
        assertConsistent(GenerativeDesignWorkbenchStep.self)
        assertConsistent(PropulsionWorkbenchStep.self)
    }

    func testStepStatusIsWorstOfItsChecks() {
        let pass = CaseStepCheck(id: "a", title: "A", detail: "", state: .pass)
        let warn = CaseStepCheck(id: "b", title: "B", detail: "", state: .warning)
        let fail = CaseStepCheck(id: "c", title: "C", detail: "", state: .fail)
        XCTAssertEqual(CaseStepCheck.status(of: []), .pending)
        XCTAssertEqual(CaseStepCheck.status(of: [pass]), .done)
        XCTAssertEqual(CaseStepCheck.status(of: [pass, warn]), .warning)
        XCTAssertEqual(CaseStepCheck.status(of: [warn, fail, pass]), .blocked)
    }
}
