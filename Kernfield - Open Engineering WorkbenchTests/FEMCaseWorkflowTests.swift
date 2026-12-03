import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class FEMCaseWorkflowTests: XCTestCase {
    private func context(
        hasGeometry: Bool = true, hasMaterial: Bool = true, autoFix: Bool = true,
        hasCase: Bool = false, kind: FEMAnalysisKind = .staticLinear,
        meshQuality: FEMMeshQualityReport.Level? = nil, hasResults: Bool = false
    ) -> FEMCaseWorkflowContext {
        var settings = FEMAnalysisSettings.standard
        settings.autoFixMinZ = autoFix
        settings.analysisKind = kind
        let readiness = FEMValidation.readiness(
            hasGeometry: hasGeometry,
            material: hasMaterial ? EngineeringMaterial(name: "Steel", category: .metals, family: "Steel", densityKgM3: 7850, youngsModulusPa: 210e9, poissonsRatio: 0.3) : nil,
            settings: settings, hasCase: hasCase
        )
        return FEMCaseWorkflowContext(
            readiness: readiness, analysisKind: kind, elementSizeMillimetres: settings.elementSizeMillimetres,
            meshQuality: meshQuality, hasCase: hasCase, hasResults: hasResults, isSolving: false, solveFailed: false
        )
    }

    func testSetupStepsMapToModelSetupAndResolveRememberedSubstep() {
        XCTAssertEqual(FEMCaseStep.allCases.map(\.workbenchStep), [.setup, .setup, .setup, .mesh, .solve, .results])
        XCTAssertEqual(FEMCaseStep.resolve(.setup, setupSubstep: FEMCaseStep.loads.rawValue), .loads)
        XCTAssertEqual(FEMCaseStep.resolve(.setup, setupSubstep: FEMCaseStep.solve.rawValue), .geometry)
        XCTAssertEqual(FEMCaseStep.resolve(.setup, setupSubstep: 99), .geometry)
        XCTAssertEqual(FEMCaseStep.resolve(.results, setupSubstep: 1), .results)
        XCTAssertEqual(FEMCaseStep.allCases.map(\.stepIndex), Array(0..<6))
    }

    func testMissingGeometryBlocksGeometryStep() {
        let ctx = context(hasGeometry: false)
        XCTAssertEqual(ctx.status(for: .geometry), .blocked)
        XCTAssertFalse(ctx.footer(for: .geometry).canContinue)
        XCTAssertNotNil(ctx.footer(for: .geometry).hint)
        XCTAssertEqual(context().status(for: .geometry), .done)
    }

    func testMissingSupportBlocksLoadsStepButModalOnlyWarns() {
        XCTAssertEqual(context(autoFix: false).status(for: .loads), .blocked)
        XCTAssertEqual(context(autoFix: false, kind: .modal).status(for: .loads), .warning)
        XCTAssertTrue(context(autoFix: false, kind: .modal).footer(for: .loads).canContinue)
    }

    func testMaterialAndTransientAnalysisAreCheckedInAnalysisStep() {
        XCTAssertEqual(context(hasMaterial: false).status(for: .analysis), .blocked)
        XCTAssertEqual(context(kind: .dynamicTransient).status(for: .analysis), .blocked)
    }

    func testMeshStepIsPendingUntilCaseExistsAndReflectsQuality() {
        XCTAssertEqual(context().status(for: .mesh), .pending)
        XCTAssertFalse(context().footer(for: .mesh).canContinue)
        XCTAssertEqual(context(hasCase: true, meshQuality: .pass).status(for: .mesh), .done)
        XCTAssertEqual(context(hasCase: true, meshQuality: .warning).status(for: .mesh), .warning)
        XCTAssertEqual(context(hasCase: true, meshQuality: .critical).status(for: .mesh), .blocked)
        XCTAssertTrue(context(hasCase: true).footer(for: .mesh).canContinue)
    }

    func testResultsMarkSolveAndResultsDone() {
        XCTAssertEqual(context(hasCase: true).status(for: .results), .pending)
        let solved = context(hasCase: true, hasResults: true)
        XCTAssertEqual(solved.status(for: .solve), .done)
        XCTAssertEqual(solved.status(for: .results), .done)
    }

    func testWorstOfStatus() {
        XCTAssertEqual(CaseStepCheck.status(of: []), .pending)
        let pass = CaseStepCheck(id: "a", title: "", detail: "", state: .pass)
        let warn = CaseStepCheck(id: "b", title: "", detail: "", state: .warning)
        let fail = CaseStepCheck(id: "c", title: "", detail: "", state: .fail)
        XCTAssertEqual(CaseStepCheck.status(of: [pass]), .done)
        XCTAssertEqual(CaseStepCheck.status(of: [pass, warn]), .warning)
        XCTAssertEqual(CaseStepCheck.status(of: [warn, fail, pass]), .blocked)
    }
}
