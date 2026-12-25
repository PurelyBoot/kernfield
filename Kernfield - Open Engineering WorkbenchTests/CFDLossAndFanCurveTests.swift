//
//  CFDLossAndFanCurveTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDLossAndFanCurveTests: XCTestCase {
    /// Plane Poiseuille flow in a unit cube: u = 4·z·(1−z), Δp = 10 Pa over its length.
    /// The lost power is Q·Δp = 2/3 · 10 W, spread evenly along the flow.
    func testLostPowerIsFlowTimesPressureDrop() throws {
        var volume = FieldVolumeTests.cube(24) { 10 * (1 - $0.x) }
        let p = volume.fields[0].values
        volume.fields = []
        let u = volume.points.map { 4 * $0.z * (1 - $0.z) }, zero = [Float](repeating: 0, count: u.count)
        var state = ResultsState(name: "flow")
        state.volumeFields = [("p", p), ("Ux", u), ("Uy", zero), ("Uz", zero)].map { ResultsField(id: $0.0, title: "", unit: "", values: $0.1) }
        var d = ResultsDataset(source: ResultsSource(kind: .cfd, path: "", name: "", modifiedAt: .now), volume: volume,
                               surface: FieldSurface(points: [], indices: []), states: [state])
        d.flow = .init(direction: .plusX, up: .plusZ, speed: 1, density: 1.2)
        d.addVortexFields()
        let last = try XCTUnwrap(d.lostPower.last)
        XCTAssertEqual(last.x, 1000, accuracy: 1e-3)
        XCTAssertEqual(last.y, 20 / 3, accuracy: 0.05)
        XCTAssertEqual(try XCTUnwrap(d.lostPower.first { $0.x > 499 }).y, 10 / 3, accuracy: 0.2)
        let loss = try XCTUnwrap(d.states[0].volumeFields.first { $0.id == "loss" })
        let middle = try XCTUnwrap(volume.points.indices.min { simd_distance(volume.points[$0], SIMD3(0.5, 0.5, 0.5)) < simd_distance(volume.points[$1], SIMD3(0.5, 0.5, 0.5)) })
        XCTAssertEqual(loss.values[middle], 10, accuracy: 0.2)
    }

    func testFanCurveReadsDataSheetNumbersAndMeetsTheDuct() throws {
        let curve = CFDFanCurve(text: "Flow; Pressure\n0; 100\n360; 100\n1080 40,0\n1440\t0\n", unit: .cubicMetresPerHour)
        XCTAssertEqual(curve.points, [SIMD2(0, 100), SIMD2(0.1, 100), SIMD2(0.3, 40), SIMD2(0.4, 0)])
        // Duct 10 Pa at 0.1 m³/s, quadratic: 1000·Q² = 100 − 300·(Q − 0.1) → Q = 0.2405.
        let point = try XCTUnwrap(CFDFanCurve.operatingPoint(curve.points, flow: 0.1, loss: 10, exponent: 2))
        let expected = (-300 + (90_000.0 + 4 * 1000 * 130).squareRoot()) / 2000
        XCTAssertEqual(point.x, expected, accuracy: 1e-6)
        XCTAssertEqual(point.y, 1000 * expected * expected, accuracy: 1e-3)
        XCTAssertNil(CFDFanCurve.operatingPoint([SIMD2(0, 5), SIMD2(0.01, 4)], flow: 0.1, loss: 10, exponent: 2))
        XCTAssertNil(CFDFanCurve.operatingPoint([], flow: 0.1, loss: 10, exponent: 2))
    }

    /// A curve with a hump crosses three times; the machine settles at the last one.
    func testTheStableCrossingIsTaken() throws {
        let hump = [SIMD2(0.0, 20.0), SIMD2(0.05, 0.5), SIMD2(0.2, 60.0), SIMD2(0.3, 0.0)]
        XCTAssertGreaterThan(try XCTUnwrap(CFDFanCurve.operatingPoint(hump, flow: 0.1, loss: 10, exponent: 2)).x, 0.2)
    }
}
