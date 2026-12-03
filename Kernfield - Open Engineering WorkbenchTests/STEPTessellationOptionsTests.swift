//
//  STEPTessellationOptionsTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class STEPTessellationOptionsTests: XCTestCase {
    func testSuggestedUnitScaleDetectsMetres() {
        let metresish = STLBoundingBox(minX: 0, maxX: 3.2, minY: 0, maxY: 1.4, minZ: 0, maxZ: 0.9)
        XCTAssertEqual(STEPTessellationOptions.suggestedUnitScale(for: metresish), 1_000)
    }

    func testSuggestedUnitScaleKeepsMillimetres() {
        let mmish = STLBoundingBox(minX: 0, maxX: 3_200, minY: 0, maxY: 1_400, minZ: 0, maxZ: 900)
        XCTAssertEqual(STEPTessellationOptions.suggestedUnitScale(for: mmish), 1)
    }

    func testPendingOptionsOverrideUnitScaleAndClmax() {
        let pending = PendingSTEPImport(
            sourceURL: URL(fileURLWithPath: "/tmp/car.step"),
            masterURL: URL(fileURLWithPath: "/tmp/car.step"),
            masterRelativePath: "geometry/car.step",
            previewSTLURL: URL(fileURLWithPath: "/tmp/car_preview.stl"),
            previewRelativePath: "geometry/car_preview.stl",
            previewBoundingBox: STLBoundingBox(minX: 0, maxX: 3, minY: 0, maxY: 1, minZ: 0, maxZ: 1),
            previewTriangleCount: 100,
            unitScale: 1000,
            characteristicLengthMaxMillimetres: 0.5,
            preset: .fine
        )
        XCTAssertEqual(pending.options.unitScale, 1000)
        XCTAssertEqual(pending.options.characteristicLengthMaxMillimetres, 0.5)
        XCTAssertEqual(pending.options.minimumElementsPerTwoPi, STEPTessellationOptions.fine.minimumElementsPerTwoPi)
    }

    func testOrphanCleanupPatternOnlyTargetsKernfieldTemporarySTEPCommands() {
        let expression = try! NSRegularExpression(pattern: KernfieldOrphanProcessCleanup.gmshSTEPPattern)
        let kernfieldCommand = "/opt/homebrew/bin/gmsh /tmp/kernfield-step-ABCDE123-1234-ABCD-1234-ABCDE1234567.geo -2"
        let userCommand = "/opt/homebrew/bin/gmsh /Users/me/design.geo -2"
        XCTAssertEqual(expression.numberOfMatches(in: kernfieldCommand, range: NSRange(kernfieldCommand.startIndex..., in: kernfieldCommand)), 1)
        XCTAssertEqual(expression.numberOfMatches(in: userCommand, range: NSRange(userCommand.startIndex..., in: userCommand)), 0)
    }
}
