//
//  ExperienceLevelTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import AppKit
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class ExperienceLevelTests: XCTestCase {
    func testLevelSurvivesARestart() {
        let defaults = makeTemporaryDefaults()
        for level in WorkbenchExperienceLevel.allCases {
            WorkbenchExperienceSettings(defaults: defaults).level = level
            XCTAssertEqual(WorkbenchExperienceSettings(defaults: defaults).level, level)
        }
    }

    /// Tests share the bundle identifier of the app and once reset the level.
    func testTestsLeaveTheUsersLevelAlone() {
        let key = "Kernfield.workspace.experienceLevel"
        let before = UserDefaults.standard.string(forKey: key)
        let settings = WorkbenchExperienceSettings()
        settings.level = settings.level.next
        XCTAssertEqual(UserDefaults.standard.string(forKey: key), before)
    }

    func testOnlyTheCurrentLampIsColoured() throws {
        for (index, level) in WorkbenchExperienceLevel.allCases.enumerated() {
            let image = ExperienceTrafficLight.lamps(level)
            XCTAssertFalse(image.isTemplate, "a template image would lose its colours")
            let data = try XCTUnwrap(image.tiffRepresentation)
            let bitmap = try XCTUnwrap(NSBitmapImageRep(data: data))
            let scale = Double(bitmap.pixelsWide) / Double(image.size.width)
            for lamp in 0..<3 {
                let x = Int((5.5 + 12 * Double(lamp)) * scale)
                let color = try XCTUnwrap(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
                XCTAssertEqual(color.saturationComponent > 0.4, lamp == index, "\(level) lamp \(lamp)")
            }
        }
    }
}
