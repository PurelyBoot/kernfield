//
//  CFDRunUntilConvergedTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDRunUntilConvergedTests: XCTestCase {
    private func steady(_ iterations: Double) -> CFDAnalysisSettings {
        var s = CFDAnalysisSettings.standard
        s.solver = .simpleFoam
        s.endTimeOrIterations = iterations
        return s
    }

    func testSetCountIsMinimumAndCapIsAutomatic() {
        var s = steady(800)
        XCTAssertTrue(s.continuesUntilConverged)
        XCTAssertEqual(s.iterationLimits.minimum, 800)
        XCTAssertEqual(s.iterationLimits.maximum, 3_200)
        s.endTimeOrIterations = 100
        XCTAssertEqual(s.iterationLimits.maximum, 1_100, "at least 1000 iterations headroom")
        s.maximumIterations = 5_000
        XCTAssertEqual(s.iterationLimits.maximum, 5_000)
        s.maximumIterations = 50
        XCTAssertEqual(s.iterationLimits.maximum, 100, "never below the minimum")
    }

    func testOffOrTransientKeepsTheOldEarlyStop() {
        var s = steady(800)
        s.runUntilConverged = false
        XCTAssertEqual(s.iterationLimits.minimum, Double(CaseBuilder.forceConvergenceMinIterations))
        XCTAssertEqual(s.iterationLimits.maximum, 800)
        var t = steady(800)
        t.solver = .pimpleFoam
        XCTAssertFalse(t.continuesUntilConverged)
    }

    func testRunStartRewritesWatcherMinimumOnlyInSteadyCases() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let system = dir.appendingPathComponent("system")
        try FileManager.default.createDirectory(at: system, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try CaseBuilder.updateForceConvergenceMinimum(casePath: dir.path, minIterations: 900)
        XCTAssertFalse(FileManager.default.fileExists(atPath: system.appendingPathComponent(CaseBuilder.forceConvergenceFileName).path),
                       "cases without a watcher file get none")

        let file = system.appendingPathComponent(CaseBuilder.forceConvergenceFileName)
        try CaseBuilder.forceConvergenceText().write(to: file, atomically: true, encoding: .utf8)
        try CaseBuilder.updateForceConvergenceMinimum(casePath: dir.path, minIterations: 900)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("minIterations 900"))
        XCTAssertTrue(text.contains("window \(CaseBuilder.forceConvergenceWindow)"))
        XCTAssertTrue(CaseBuilder.forceConvergenceText(minIterations: 10).contains("minIterations \(CaseBuilder.forceConvergenceWindow)"))
    }

    func testSettingsRoundTripAndOldProjectsDefaultOn() throws {
        var s = steady(500)
        s.runUntilConverged = false
        s.maximumIterations = 2_000
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(CFDAnalysisSettings.self, from: data)
        XCTAssertFalse(back.runUntilConverged)
        XCTAssertEqual(back.maximumIterations, 2_000)

        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        json.removeValue(forKey: "runUntilConverged")
        json.removeValue(forKey: "maximumIterations")
        let old = try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(old.runUntilConverged)
        XCTAssertEqual(old.maximumIterations, 0)
    }
}
