import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CCXConvergenceTests: XCTestCase {
    private func line(_ iteration: Int, _ error: Double, target: Double = 1e-6) -> String {
        "iteration= \(iteration), error= \(String(format: "%e", error)), limit=\(String(format: "%e", target))"
    }

    /// Falls one decade every 100 iterations from 1, with upward jumps: the target 1e-6 is met at 600.
    private func falling(to end: Int) -> CCXConvergence {
        var run = CCXConvergence()
        run.append(line: line(0, 0))
        for i in 1...end { run.append(line: line(i, pow(10, -Double(i) / 100) * (i % 3 == 0 ? 1 : 1.3))) }
        return run
    }

    func testTrendFindsTheIterationThatMeetsTheTarget() throws {
        let forecast = try XCTUnwrap(falling(to: 300).forecast)
        XCTAssertEqual(Double(forecast.total), 600, accuracy: 15)
        XCTAssertLessThan(forecast.earliest, forecast.total)
        XCTAssertGreaterThan(forecast.latest, forecast.total)
        XCTAssertNil(falling(to: 40).forecast, "too early for a forecast")
        XCTAssertEqual(falling(to: 300).share, 0.5, accuracy: 0.03)
    }

    func testRemainingTimeUsesTheRecentPace() throws {
        var run = CCXConvergence()
        let start = Date(timeIntervalSince1970: 0)
        run.append(line: line(0, 0))
        var time = 0.0
        for i in 1...300 {
            run.append(line: line(i, pow(10, -Double(i) / 100)))
            time += i <= 150 ? 1 : 2
            run.observe(at: start.addingTimeInterval(time))
        }
        XCTAssertEqual(try XCTUnwrap(run.recentSecondsPerIteration), 2, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(run.averageSecondsPerIteration), 1.5, accuracy: 0.02)
        XCTAssertEqual(try XCTUnwrap(run.seconds(until: 600)), 600, accuracy: 5)
    }

    func testStallAndEndAreRecognised() {
        var run = falling(to: 200)
        for i in 201...390 { run.append(line: line(i, 0.05)) }
        XCTAssertNil(run.stalledIterations)
        for i in 391...450 { run.append(line: line(i, 0.05)) }
        XCTAssertNotNil(run.stalledIterations)
        run.append(line: " Job finished")
        XCTAssertTrue(run.isFinished)
        XCTAssertNil(run.stalledIterations)
        XCTAssertNil(run.forecast)
        XCTAssertTrue(falling(to: 640).isFinished, "the target is reached")
        run.append(line: line(0, 0))
        XCTAssertEqual(run.system, 2)
        XCTAssertTrue(run.samples.isEmpty)
    }

    func testMonitorReadsAGrowingLogWithoutHalfLines() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let text = "Using up to 10 cpu(s)\n\(line(0, 0))\n\(line(1, 0.5))\niteration= 2, error= 4.0"
        try Data(text.utf8).write(to: url)
        var monitor = CCXLogMonitor(url: url)
        monitor.poll()
        XCTAssertEqual(monitor.convergence.samples.map(\.iteration), [1])
        try Data((text + "00000e-01, limit=1.000000e-06\n").utf8).write(to: url)
        monitor.poll()
        XCTAssertEqual(monitor.convergence.samples.last, .init(iteration: 2, error: 0.4))
        XCTAssertFalse(monitor.convergence.isFinished)
    }

    @MainActor func testChartKeepsExtremes() {
        let run = falling(to: 1000)
        let thinned = CCXConvergenceView.thinned(run.samples)
        XCTAssertLessThanOrEqual(thinned.count, 401)
        XCTAssertEqual(thinned.map(\.error).min(), run.samples.map(\.error).min())
        XCTAssertEqual(thinned.map(\.iteration), thinned.map(\.iteration).sorted())
    }
}
