//
//  CFDPressureCoefficientTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class CFDPressureCoefficientTests: XCTestCase {
    func testKinematicPressureToCp() {
        let cp = CFDPressureCoefficient.convert(
            kinematicPressure: [50, -25, 0],
            inletVelocity: 10
        )
        // q = 0.5 * 100 = 50
        XCTAssertEqual(cp[0], 1, accuracy: 1e-5)
        XCTAssertEqual(cp[1], -0.5, accuracy: 1e-5)
        XCTAssertEqual(cp[2], 0, accuracy: 1e-5)
    }

    func testDivergingHalfRangeIsSymmetric() {
        XCTAssertEqual(CFDPressureCoefficient.divergingHalfRange(min: -1.2, max: 0.4), 1.2, accuracy: 1e-6)
    }

    func testRobustDivergingRangeIgnoresSparseExtremeOutlier() {
        var values = (0..<100).map { Float($0) / 100 }
        values.append(10_000)

        let half = CFDPressureCoefficient.robustDivergingHalfRange(values: values)

        XCTAssertGreaterThan(half, 0.9)
        XCTAssertLessThan(half, 2)
    }

    func testTotalPressureCoefficientFreestreamIsOne() {
        // p=0, |U|=U∞ → Cp=0, Cpt=1
        let cpt = CFDPressureCoefficient.totalPressureCoefficient(
            kinematicPressure: 0,
            speed: 40,
            inletVelocity: 40
        )
        XCTAssertEqual(cpt, 1, accuracy: 1e-5)
    }

    func testStreamlineSeedUpstreamForPlusX() {
        let body = (
            min: SIMD3<Double>(-0.03, -0.015, 0),
            max: SIMD3<Double>(0.03, 0.015, 0.048)
        )
        let seed = OpenFOAMStreamlinesPipeline.verticalSeedThroughBody(body: body, flow: .plusX)
        // Vertical rake (+Z), ~1.5× body height, slightly upstream of the nose.
        let bodyH = body.max.z - body.min.z
        let midZ = 0.5 * (body.min.z + body.max.z)
        XCTAssertEqual(seed.start.x, seed.end.x, accuracy: 1e-9)
        XCTAssertEqual(seed.start.y, seed.end.y, accuracy: 1e-9)
        XCTAssertLessThan(seed.start.x, body.min.x)
        XCTAssertEqual(body.min.x - seed.start.x, body.max.x - body.min.x, accuracy: 1e-9)
        XCTAssertLessThan(seed.start.z, seed.end.z)
        XCTAssertEqual(seed.end.z - seed.start.z, 1.5 * bodyH, accuracy: 1e-9)
        XCTAssertEqual(0.5 * (seed.start.z + seed.end.z), midZ, accuracy: 1e-9)
        XCTAssertEqual(seed.count, 48)
    }

    func testStreamlineSeedUpstreamForMinusX() {
        let body = (
            min: SIMD3<Double>(-0.03, -0.015, 0),
            max: SIMD3<Double>(0.03, 0.015, 0.048)
        )
        let seed = OpenFOAMStreamlinesPipeline.verticalSeedThroughBody(body: body, flow: .minusX)
        // For −X flow the rake sits on the +X (bow) side.
        XCTAssertGreaterThan(seed.start.x, body.max.x)
        XCTAssertEqual(seed.start.x - body.max.x, body.max.x - body.min.x, accuracy: 1e-9)
        XCTAssertEqual(seed.start.y, 0.5 * (body.min.y + body.max.y), accuracy: 1e-9)
        XCTAssertEqual(seed.end.z - seed.start.z, 1.5 * (body.max.z - body.min.z), accuracy: 1e-9)
    }

    func testStreamlineSeedRakeShiftMovesLaterally() {
        let body = (
            min: SIMD3<Double>(-0.03, -0.015, 0),
            max: SIMD3<Double>(0.03, 0.015, 0.048)
        )
        let left = OpenFOAMStreamlinesPipeline.verticalSeedThroughBody(body: body, flow: .plusX, rakeLateralShift: -1)
        let right = OpenFOAMStreamlinesPipeline.verticalSeedThroughBody(body: body, flow: .plusX, rakeLateralShift: 1)
        XCTAssertLessThan(left.start.y, right.start.y)

        let base = OpenFOAMStreamlinesPipeline.verticalSeedThroughBody(body: body, flow: .minusX)
        let shifted = OpenFOAMStreamlinesPipeline.verticalSeedThroughBody(
            body: body, flow: .minusX, rakeLateralShift: 0.5
        )
        // Upstream X unchanged; Y moves sideways.
        XCTAssertEqual(shifted.start.x, base.start.x, accuracy: 1e-9)
        XCTAssertGreaterThan(shifted.start.y, base.start.y)
    }

    func testStreamlineSeedPlaneCoversCrossSection() {
        let body = (
            min: SIMD3<Double>(-0.03, -0.015, 0),
            max: SIMD3<Double>(0.03, 0.015, 0.048)
        )
        let seeds = OpenFOAMStreamlinesPipeline.seedPlaneThroughBody(
            body: body,
            flow: .plusX,
            lateralCount: 5,
            verticalCount: 8
        )
        XCTAssertEqual(seeds.count, 40)
        let ys = seeds.map(\.y)
        let zs = seeds.map(\.z)
        // Full rake: spans the whole body width (dy = 0.03 → 1.1 × 0.03).
        XCTAssertEqual(Double((ys.max() ?? 0) - (ys.min() ?? 0)), 0.033, accuracy: 1e-6)
        XCTAssertGreaterThan((zs.max() ?? 0) - (zs.min() ?? 0), 0.04)
        XCTAssertGreaterThan(zs.min() ?? -1, Float(body.min.z), "starts above the underside")
        XCTAssertTrue(seeds.allSatisfy { $0.x < Float(body.min.x) })
    }

    func testRakeFollowsUpDirectionForYUpCar() {
        // 3 m long car along X, 1.5 m wide along Z, 1.2 m tall along +Y.
        let body = (min: SIMD3<Double>(0, 0, -0.75), max: SIMD3<Double>(3, 1.2, 0.75))
        let seeds = OpenFOAMStreamlinesPipeline.seedPlaneThroughBody(
            body: body, flow: .plusX, upDirection: .plusY, lateralCount: 12, verticalCount: 14)
        XCTAssertEqual(seeds.count, 168)
        let ys = seeds.map(\.y), zs = seeds.map(\.z)
        XCTAssertGreaterThan((zs.max() ?? 0) - (zs.min() ?? 0), 1.5, "spans the width across the flow")
        XCTAssertGreaterThan(ys.min() ?? -1, 0, "above the floor")
        XCTAssertGreaterThan(ys.max() ?? 0, 1.2, "reaches over the roof")
        XCTAssertTrue(seeds.allSatisfy { $0.x < 0 })
    }

    func testFullRakeIsVerticalLine() {
        let body = (
            min: SIMD3<Double>(-1, -2, 0),
            max: SIMD3<Double>(1, 2, 1)
        )
        let seeds = OpenFOAMStreamlinesPipeline.seedPlaneThroughBody(
            body: body,
            flow: .plusY,
            lateralCount: 1,
            verticalCount: 12
        )
        XCTAssertEqual(seeds.count, 12)
        let xs = seeds.map(\.x)
        let zs = seeds.map(\.z)
        XCTAssertEqual((xs.max() ?? 0) - (xs.min() ?? 0), 0, accuracy: 1e-5)
        XCTAssertGreaterThan((zs.max() ?? 0) - (zs.min() ?? 0), 0.5)
        XCTAssertTrue(seeds.allSatisfy { $0.y < Float(body.min.y) })
    }

    func testRakeSeedsStayBesideBodyOnGroundPlaneInLongDomain() {
        // Test-17 geometry in metres: 80 × 200 × 60 mm body resting on the floor of a 2.4 m long domain, flow −Y.
        let body = (min: SIMD3<Double>(-0.04, -0.1, -0.03), max: SIMD3<Double>(0.04, 0.1, 0.03))
        let field = VTKVolumeVelocityField(
            points: [SIMD3(-0.28, -1.7, -0.03), SIMD3(0.28, 0.7, 0.27)],
            velocities: [SIMD3(0, -30, 0), SIMD3(0, -30, 0)],
            pressures: nil
        )
        let raw = OpenFOAMStreamlinesPipeline.seedPlaneThroughBody(body: body, flow: .minusY, lateralCount: 5, verticalCount: 14)
        let seeds = OpenFOAMStreamlinesPipeline.clampSeedsToField(raw, field: field, flow: .minusY, body: body)
        let zs = seeds.map(\.z)
        // Seeds in front of the body (below its top at 30 mm), not all pushed above it.
        XCTAssertGreaterThan(zs.filter { $0 < 0.03 }.count, zs.count / 2)
        XCTAssertGreaterThanOrEqual(zs.min() ?? 1, -0.03)
    }

    func testEnsureUpstreamFlipsWhenSeedIsDownstream() {
        // Uniform −X freestream; candidate +X places rake on the left (downstream).
        var points: [SIMD3<Float>] = []
        var velocities: [SIMD3<Float>] = []
        for x in stride(from: Float(-0.1), through: 0.1, by: 0.05) {
            for y in stride(from: Float(-0.05), through: 0.05, by: 0.05) {
                for z in stride(from: Float(0), through: 0.05, by: 0.025) {
                    points.append(SIMD3(x, y, z))
                    velocities.append(SIMD3(-8, 0, 0))
                }
            }
        }
        let field = VTKVolumeVelocityField(points: points, velocities: velocities)
        let body = (min: SIMD3<Double>(-0.02, -0.02, 0), max: SIMD3<Double>(0.02, 0.02, 0.04))
        let fixed = OpenFOAMStreamlinesPipeline.ensureUpstream(flow: .plusX, field: field, body: body)
        XCTAssertEqual(fixed, .minusX)
    }

    func testFindVolumeVTKPrefersRootInternalMesh() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldVolVTK-\(UUID().uuidString)", isDirectory: true)
        let vtk = temporary.appendingPathComponent("VTK", isDirectory: true)
        let patch = vtk.appendingPathComponent("vehicle", isDirectory: true)
        try FileManager.default.createDirectory(at: patch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        try "patch".write(to: patch.appendingPathComponent("vehicle_10.vtk"), atomically: true, encoding: .utf8)
        try """
        # vtk DataFile Version 2.0
        volume
        ASCII
        DATASET UNSTRUCTURED_GRID
        POINTS 1 float
        0 0 0
        CELLS 1 2
        1 0
        CELL_TYPES 1
        1
        POINT_DATA 1
        FIELD attributes 1
        U 3 1 float
        1 0 0
        CELL_DATA 1
        FIELD attributes 0
        """.write(to: vtk.appendingPathComponent("case_10.vtk"), atomically: true, encoding: .utf8)

        let found = OpenFOAMStreamlinesPipeline.findVolumeVTK(in: temporary.path)
        XCTAssertEqual(found?.lastPathComponent, "case_10.vtk")
    }

    func testTruncatedVolumeVTKThrowsInsteadOfCrashing() {
        let text = """
        # vtk DataFile Version 2.0
        partial
        ASCII
        DATASET UNSTRUCTURED_GRID
        POINTS 3 float
        0 0 0 1 0
        """

        XCTAssertThrowsError(try VTKLegacyUnstructuredGridReader().parse(text)) { error in
            XCTAssertEqual(
                error as? VTKUnstructuredReaderError,
                .truncatedPoints(expectedValues: 9, actualValues: 5)
            )
        }
    }

    func testStreamlineIntegratorProducesPolylines() {
        // Uniform +X flow on a small point cloud.
        var points: [SIMD3<Float>] = []
        var velocities: [SIMD3<Float>] = []
        for x in stride(from: Float(0), through: 1, by: 0.1) {
            for y in stride(from: Float(-0.2), through: 0.2, by: 0.1) {
                for z in stride(from: Float(0), through: 0.2, by: 0.1) {
                    points.append(SIMD3(x, y, z))
                    velocities.append(SIMD3(1, 0, 0))
                }
            }
        }
        let field = VTKVolumeVelocityField(points: points, velocities: velocities)
        let seeds = [SIMD3<Float>(0.05, 0, 0.1), SIMD3<Float>(0.05, 0.1, 0.1)]
        let set = CFDStreamlineIntegrator(maxSteps: 40, stepLengthFraction: 0.05)
            .integrate(field: field, seeds: seeds)
        XCTAssertEqual(set.lines.count, 2)
        XCTAssertGreaterThan(set.points.count, 10)
    }
}
