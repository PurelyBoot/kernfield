//
//  TutorialAndValidationTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class TutorialAndValidationTests: XCTestCase {
    func testSampleAndReferenceBodiesAreClosedAndOutward() {
        let bodies: [(String, [STLIntegrity.Triangle])] = [
            ("wing", TutorialSample.wing.triangles()),
            ("beam", TutorialSample.beam.triangles()),
            ("cube", CFDValidationCases.cube(edge: 100)),
            ("sphere", CFDValidationCases.sphere(diameter: 100)),
        ]
        for (name, triangles) in bodies {
            XCTAssertTrue(STLIntegrity.check(triangles).isWatertight, "\(name) is not closed")
            XCTAssertGreaterThan(TutorialSample.signedVolume(triangles), 0, "\(name) has inward normals")
        }
        XCTAssertEqual(TutorialSample.signedVolume(TutorialSample.beam.triangles()), 200 * 20 * 20, accuracy: 1e-6)
        XCTAssertEqual(TutorialSample.signedVolume(CFDValidationCases.sphere(diameter: 100)), 4.0 / 3 * .pi * 125_000, accuracy: 4.0 / 3 * .pi * 125_000 * 0.01)
    }

    /// NACA 2412: 12 % thick at ~30 % chord, 2 % camber.
    func testSampleWingHasTheNACAThickness() {
        let triangles = TutorialSample.wing.triangles()
        let points = triangles.flatMap { [$0.0, $0.1, $0.2] }
        let xs = points.map(\.x), zs = points.map(\.z), ys = points.map(\.y)
        XCTAssertEqual((xs.max() ?? 0) - (xs.min() ?? 0), 200, accuracy: 0.5)
        XCTAssertEqual((ys.max() ?? 0) - (ys.min() ?? 0), 600, accuracy: 1e-9)
        let thickness = (zs.max() ?? 0) - (zs.min() ?? 0)
        XCTAssertGreaterThan(thickness, 0.12 * 200)
        XCTAssertLessThan(thickness, 0.12 * 200 + 2 * 0.02 * 200)
    }

    func testTutorialsAreWellFormed() {
        let tutorials = TutorialCatalog.all
        XCTAssertEqual(Set(tutorials.map(\.id)).count, tutorials.count)
        for tutorial in tutorials {
            XCTAssertFalse(tutorial.steps.isEmpty, tutorial.id)
            XCTAssertEqual(Set(tutorial.steps.map(\.id)).count, tutorial.steps.count, tutorial.id)
            for step in tutorial.steps where step.action != nil {
                XCTAssertNotNil(step.actionTitle, "\(tutorial.id).\(step.id) has an action without a title")
            }
        }
    }

    func testTutorialSkipsDoneStepsAndCompletes() {
        let model = WorkbenchModel()
        model.startTutorial("first-steps")
        XCTAssertEqual(model.activeTutorialID, "first-steps")
        XCTAssertEqual(model.tutorialStepIndex, model.projectBundleURL == nil ? 0 : 1)
        model.performTutorialAction(.open(.module("cfd.openfoam")))
        XCTAssertEqual(model.selection, .module("cfd.openfoam"))
        model.performTutorialAction(.femStep(.mesh))
        XCTAssertEqual(model.femStep, .mesh)
        for _ in 0..<10 { model.moveTutorial(by: 1) }
        XCTAssertNil(model.activeTutorialID, "moving past the last step finishes the tutorial")
    }

    func testValidationCaseTolerance() {
        let item = ValidationCase(id: "x", moduleID: "m", title: "t", reference: "r", expected: 1.05, tolerance: 0.15,
                                  unit: "Cd", needsCompute: false) { _ in 1 }
        XCTAssertTrue(item.passes(1.0))
        XCTAssertTrue(item.passes(1.2))
        XCTAssertFalse(item.passes(0.8))
        XCTAssertFalse(item.passes(.nan))
        XCTAssertEqual(Set(ValidationCatalog.all.map(\.id)).count, ValidationCatalog.all.count)
        XCTAssertTrue(ValidationCatalog.all.contains { $0.id == "cfd.cube" })
    }
}
