//
//  CaseLaunchSummaryTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  The launch summary above every module's start step lists what is still
//  missing in the earlier steps and jumps to the matching input.
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

private enum DemoStep: Int, CaseIterable, CaseWorkflowStep {
    case setup, details, run, results
    var id: Int { rawValue }
    var stepIndex: Int { rawValue }
    var stepTitle: String { "\(self)" }
    var stepSystemImage: String { "circle" }
}

final class CaseLaunchSummaryTests: XCTestCase {
    private func check(_ id: String, _ state: CaseStepCheck.State, focus: String? = nil) -> CaseStepCheck {
        CaseStepCheck(id: id, title: id, detail: "\(id) detail", state: state, focus: focus)
    }

    func testCollectsFailuresAndWarningsOfEarlierStepsInWorkflowOrder() {
        let checks: [DemoStep: [CaseStepCheck]] = [
            .setup: [check("mode", .pass), check("geometry", .fail)],
            .details: [check("material", .fail), check("loads", .warning)],
            .run: [check("solver", .fail)],
            .results: [check("result", .fail)]
        ]
        let readiness = CaseLaunchReadiness(steps: Array(DemoStep.allCases.reversed()), launchStep: .run,
                                            checks: { checks[$0] ?? [] })
        XCTAssertEqual(readiness.missing.map(\.check.id), ["geometry", "material"])
        XCTAssertEqual(readiness.missing.map(\.step), [.setup, .details])
        XCTAssertEqual(readiness.warnings.map(\.check.id), ["loads"])
        XCTAssertFalse(readiness.isReady)
        XCTAssertEqual(readiness.status, .blocked)
        XCTAssertEqual(readiness.nextIssue?.check.id, "geometry")
    }

    func testRepeatedCheckIsListedOnceAtItsFirstStep() {
        // Rocket repeats the engine validation on several steps.
        let shared = check("pc", .fail, focus: "sizing")
        let readiness = CaseLaunchReadiness(steps: DemoStep.allCases, launchStep: .results,
                                            checks: { $0 == .setup ? [] : [shared] })
        XCTAssertEqual(readiness.missing.count, 1)
        XCTAssertEqual(readiness.missing.first?.step, .details)
        XCTAssertEqual(readiness.missing.first?.check.focusAnchor, "sizing")
    }

    func testReadyStatesAndHeadlines() {
        let ready = CaseLaunchReadiness(steps: DemoStep.allCases, launchStep: .run, checks: { _ in [self.check("ok", .pass)] })
        XCTAssertTrue(ready.isReady)
        XCTAssertEqual(ready.status, .done)
        XCTAssertNil(ready.nextIssue)
        XCTAssertFalse(ready.headline.isEmpty)

        let doubtful = CaseLaunchReadiness(steps: DemoStep.allCases, launchStep: .run,
                                           checks: { $0 == .setup ? [self.check("loads", .warning)] : [] })
        XCTAssertTrue(doubtful.isReady, "Warnings must not block the start")
        XCTAssertEqual(doubtful.status, .warning)

        let one = CaseLaunchReadiness(missing: [CaseLaunchIssue(step: DemoStep.setup, check: check("a", .fail))])
        let two = CaseLaunchReadiness(missing: [CaseLaunchIssue(step: DemoStep.setup, check: check("a", .fail)),
                                                CaseLaunchIssue(step: DemoStep.details, check: check("b", .fail))])
        XCTAssertNotEqual(one.headline, two.headline)
        XCTAssertNotEqual(ready.subtitle, one.subtitle)
    }

    func testNoIssuesBeforeTheFirstStep() {
        let readiness = CaseLaunchReadiness(steps: DemoStep.allCases, launchStep: .setup,
                                            checks: { _ in [self.check("x", .fail)] })
        XCTAssertTrue(readiness.missing.isEmpty)
        XCTAssertTrue(readiness.warnings.isEmpty)
    }

    func testFocusAnchorDefaultsToCheckID() {
        XCTAssertEqual(check("material", .fail).focusAnchor, "material")
        XCTAssertEqual(check("supports", .fail, focus: "loadsAndSupports").focusAnchor, "loadsAndSupports")
        XCTAssertEqual(CaseInputAnchor.viewID("mesh"), "case-input.mesh")
    }

    func testExternalAnchorsOpenTheOwningSidebarItem() {
        XCTAssertEqual(CaseExternalInput.sidebarItem(for: CaseExternalInput.geometry), .geometry)
        XCTAssertEqual(CaseExternalInput.sidebarItem(for: CaseExternalInput.materials), .materials)
        XCTAssertEqual(CaseExternalInput.sidebarItem(for: CaseExternalInput.fem), .module("fem.calculix"))
        XCTAssertNil(CaseExternalInput.sidebarItem(for: "material"))
    }

    func testFEMReadinessItemsJumpToTheirInputs() {
        XCTAssertEqual(FEMCaseWorkflowContext.inputAnchor(forReadinessID: "supports"), "loadsAndSupports")
        XCTAssertEqual(FEMCaseWorkflowContext.inputAnchor(forReadinessID: "loads"), "loadsAndSupports")
        XCTAssertEqual(FEMCaseWorkflowContext.inputAnchor(forReadinessID: "case"), "mesh")
        XCTAssertEqual(FEMCaseWorkflowContext.inputAnchor(forReadinessID: "material"), "material")

        // An empty FEM case lists the missing part before the start of Solve.
        let context = FEMCaseWorkflowContext(
            readiness: FEMValidation.readiness(hasGeometry: false, material: nil, settings: FEMAnalysisSettings.standard, hasCase: false),
            analysisKind: .staticLinear, elementSizeMillimetres: 2, meshQuality: nil,
            hasCase: false, hasResults: false, isSolving: false, solveFailed: false)
        let readiness = CaseLaunchReadiness(steps: FEMCaseStep.allCases, launchStep: .solve, checks: context.checks(for:))
        XCTAssertEqual(readiness.missing.first?.step, .geometry)
        XCTAssertEqual(readiness.missing.first?.check.focusAnchor, "geometry")
        XCTAssertTrue(readiness.missing.contains { $0.check.id == "case" && $0.step == .mesh && $0.check.focusAnchor == "mesh" })
    }

    func testThermalValidationItemsJumpToTheirInputs() {
        XCTAssertEqual(ThermalModuleView.inputAnchor(forCheckID: "bodies", isField: false), "bodies")
        XCTAssertEqual(ThermalModuleView.inputAnchor(forCheckID: "anchoring", isField: false), "bodies")
        XCTAssertEqual(ThermalModuleView.inputAnchor(forCheckID: "anchoring", isField: true), "surfaces")
        XCTAssertEqual(ThermalModuleView.inputAnchor(forCheckID: "stress", isField: true), "surfaces")
        XCTAssertEqual(ThermalModuleView.inputAnchor(forCheckID: "material", isField: true), "material")
        XCTAssertEqual(ThermalModuleView.inputAnchor(forCheckID: "time", isField: true), "time")
    }

    func testThermalTimeCheckBelongsToSetup() {
        var settings = ThermalAnalysisSettings.standard
        settings.mode = .transientField
        settings.durationSeconds = 1
        settings.timeStepSeconds = 2

        XCTAssertTrue(ThermalModuleView.validationChecks(settings, for: .setup).contains { $0.id == "time" && $0.state == .fail })
        XCTAssertFalse(ThermalModuleView.validationChecks(settings, for: .network).contains { $0.id == "time" })
    }
}
