//
//  CFDInflowVideoOverlayTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import AppKit
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDInflowVideoOverlayTests: XCTestCase {
    private let rampU = """
    FoamFile { class volVectorField; object U; }
    dimensions      [0 1 -1 0 0 0 0];
    internalField   uniform (0 0 0);
    boundaryField
    {
        xmin
        {
            type            uniformFixedValue;
            uniformValue    table ((0 (0 0 0)) (0.5 (20 0 0)));
        }
        xmax
        {
            type            zeroGradient;
        }
    }
    """

    private let constantU = """
    boundaryField
    {
        ymax
        {
            type            fixedValue;
            value           uniform (0 -3 4);
        }
        ymin { type zeroGradient; }
    }
    """

    func testRampFromRestIsReadFromTheInletTable() throws {
        let history = try XCTUnwrap(CFDInflowHistory.parse(uFile: rampU))
        XCTAssertEqual(history.points.count, 2)
        XCTAssertEqual(history.speed(at: 0), 0, accuracy: 1e-12)
        XCTAssertEqual(history.speed(at: 0.25), 10, accuracy: 1e-12)
        XCTAssertEqual(history.speed(at: 0.5), 20, accuracy: 1e-12)
        XCTAssertEqual(history.speed(at: 3), 20, accuracy: 1e-12, "held after the ramp")
        XCTAssertEqual(history.rampEndTime, 0.5, accuracy: 1e-12)
        XCTAssertEqual(history.maximumSpeed, 20, accuracy: 1e-12)
    }

    func testConstantInletGivesItsMagnitude() throws {
        let history = try XCTUnwrap(CFDInflowHistory.parse(uFile: constantU))
        XCTAssertEqual(history.speed(at: 0), 5, accuracy: 1e-12)
        XCTAssertEqual(history.speed(at: 10), 5, accuracy: 1e-12)
        XCTAssertEqual(history.rampEndTime, 0)
    }

    func testCaseWriterRampMatchesParser() throws {
        XCTAssertNil(CFDInflowHistory.parse(uFile: "no boundary"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("0"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try rampU.write(to: dir.appendingPathComponent("0/U"), atomically: true, encoding: .utf8)
        XCTAssertEqual(CFDInflowHistory.fromCase(at: dir.path), CFDInflowHistory.parse(uFile: rampU))
    }

    func testOverlayDrawsLegendAndChartIntoTheFrame() {
        let size = NSSize(width: 640, height: 360)
        let blank = NSImage(size: size)
        blank.lockFocus()
        NSColor.black.setFill()
        NSRect(origin: .zero, size: size).fill()
        let history = CFDInflowHistory.parse(uFile: rampU)
        let legend = ResultsVideoOverlay.Legend(label: "|U|", unit: "m/s", minimum: 0, maximum: 24, style: .sequential)
        ResultsVideoOverlay.draw(in: size, legend: legend, inflow: history, time: 0.3, timeRange: 0...1)
        blank.unlockFocus()
        guard let rep = blank.cgImage(forProposedRect: nil, context: nil, hints: nil).map(NSBitmapImageRep.init(cgImage:)) else {
            return XCTFail("no bitmap")
        }
        func isBlack(_ x: Int, _ y: Int) -> Bool {
            guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return true }
            return c.redComponent + c.greenComponent + c.blueComponent < 0.05
        }
        let w = rep.pixelsWide, h = rep.pixelsHigh
        // Legend panel on the right half-height, chart panel top left (image rows go top-down).
        XCTAssertFalse(isBlack(w - w / 40, h / 2), "colour scale panel missing")
        XCTAssertFalse(isBlack(w / 10, h / 10), "inflow chart panel missing")
        XCTAssertTrue(isBlack(w / 2, h / 2), "centre must stay free for the flow")
    }

    func testTrafficLightCyclesLevels() {
        XCTAssertEqual(WorkbenchExperienceLevel.basic.next, .advanced)
        XCTAssertEqual(WorkbenchExperienceLevel.advanced.next, .expert)
        XCTAssertEqual(WorkbenchExperienceLevel.expert.next, .basic)
    }
}
