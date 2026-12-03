//
//  CFDStreamlineIntegratorTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class CFDStreamlineIntegratorTests: XCTestCase {
    func testHighSpeedUniformFlowProducesRibbons() {
        // Full-scale aircraft: |U|~200 m/s on a ~400 m domain. The old
        // `delta = stepLen * velocity` exited the box in one step.
        var points: [SIMD3<Float>] = []
        var velocities: [SIMD3<Float>] = []
        for iy in 0..<40 {
            for ix in 0..<40 {
                let x = Float(ix) * 10 - 200
                let y = Float(iy) * 10 - 200
                points.append(SIMD3(x, y, 0))
                velocities.append(SIMD3(0, 200, 0)) // +Y freestream
            }
        }
        let field = VTKVolumeVelocityField(points: points, velocities: velocities)
        var integrator = CFDStreamlineIntegrator()
        integrator.stepLengthFraction = 0.0025
        integrator.maxSteps = 400
        integrator.maxSampleDistance = 30
        integrator.freestreamSpeed = 200
        integrator.freestreamDirection = SIMD3(0, 1, 0)

        let seeds = (0..<12).map { i -> SIMD3<Float> in
            SIMD3(Float(i) * 8 - 44, -180, 0)
        }
        let set = integrator.integrate(field: field, seeds: seeds)
        XCTAssertFalse(set.isEmpty, "Expected streamlines to survive high-|U| geometric stepping")
        XCTAssertGreaterThan(set.lines.count, 5)
        XCTAssertGreaterThan(set.points.count, 80)
    }

    func testLegendShowsSuctionPeaksAboveFreestream() {
        // 30 m/s freestream with a 64 m/s suction peak: the legend must not stop at 33 m/s.
        var speeds = [Float](repeating: 30, count: 1000)
        for i in 0..<50 { speeds[i] = 64 }
        XCTAssertEqual(CFDStreamlineIntegrator.legendMaximum(scalars: speeds, freestreamSpeed: 30), 64, accuracy: 1e-4)
        // A slow-only rake still spans up to 1.1 × U∞.
        XCTAssertEqual(CFDStreamlineIntegrator.legendMaximum(scalars: [5, 10, 20], freestreamSpeed: 30), 33, accuracy: 1e-4)
    }
}
