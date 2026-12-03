//
//  Kernfield___Open_Engineering_WorkbenchTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class KernfieldSmokeTests: XCTestCase {
    func testBlankProjectHasStableDefaults() {
        let project = EngineeringProject.blank(named: "Smoke")
        XCTAssertEqual(project.name, "Smoke")
        XCTAssertTrue(project.geometryReferences.isEmpty)
        XCTAssertTrue(project.analyses.isEmpty)
    }
}
