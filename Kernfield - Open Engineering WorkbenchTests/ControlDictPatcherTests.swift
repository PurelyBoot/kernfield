//
//  ControlDictPatcherTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class ControlDictPatcherTests: XCTestCase {
    func testUpdateTimingRewritesEndTimeAndWriteInterval() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldControlDict-\(UUID().uuidString)", isDirectory: true)
        let system = root.appendingPathComponent("system", isDirectory: true)
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let controlDict = system.appendingPathComponent("controlDict")
        try """
        endTime         500;
        writeInterval   50;

        functions
        {
            forceCoeffs1
            {
                writeInterval   1;
            }
        }
        """.write(to: controlDict, atomically: true, encoding: .utf8)

        try ControlDictPatcher.updateTiming(casePath: root.path, endTime: 80, writeInterval: 20)
        let updated = try String(contentsOf: controlDict, encoding: .utf8)
        XCTAssertTrue(updated.contains("endTime         80;"))
        XCTAssertTrue(updated.contains("writeInterval   20;"))
        XCTAssertTrue(updated.contains("writeInterval   1;"), "Nested forceCoeffs writeInterval must stay 1")
    }

    func testWriteIntervalIsClampedToEndTime() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldControlDict-\(UUID().uuidString)", isDirectory: true)
        let system = root.appendingPathComponent("system", isDirectory: true)
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let controlDict = system.appendingPathComponent("controlDict")
        try """
        endTime         500;
        writeInterval   50;
        """.write(to: controlDict, atomically: true, encoding: .utf8)

        try ControlDictPatcher.updateTiming(casePath: root.path, endTime: 40, writeInterval: 100)
        let updated = try String(contentsOf: controlDict, encoding: .utf8)
        XCTAssertTrue(updated.contains("endTime         40;"))
        XCTAssertTrue(updated.contains("writeInterval   40;"))
    }
}

final class OpenFOAMNumberFormattingTests: XCTestCase {
    func testNumbersHaveNoPaddingAndNoGroupingSeparator() {
        XCTAssertEqual(OpenFOAMNumberFormatting.formatOpenFOAMNumber(80), "80")
        XCTAssertEqual(OpenFOAMNumberFormatting.formatOpenFOAMNumber(2_000), "2000")
        XCTAssertEqual(OpenFOAMNumberFormatting.formatOpenFOAMNumber(0.125), "0.125")
        XCTAssertEqual(OpenFOAMNumberFormatting.formatOpenFOAMNumber(-1.5), "-1.5")
    }
}
