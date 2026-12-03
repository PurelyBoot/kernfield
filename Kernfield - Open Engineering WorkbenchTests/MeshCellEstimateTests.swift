//
//  MeshCellEstimateTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class MeshCellEstimateTests: XCTestCase {
    func testEstimateCountsCeilDivisions() {
        let domain = ComputationalDomain(minX: 0, maxX: 100, minY: 0, maxY: 50, minZ: 0, maxZ: 40)
        let estimate = MeshCellEstimate.estimate(
            domain: domain,
            cellSizeMillimetres: 10,
            hardware: HostHardwareProfile(ramBytes: 16 * 1_073_741_824, processorCount: 8)
        )
        XCTAssertEqual(estimate?.cellsX, 10)
        XCTAssertEqual(estimate?.cellsY, 5)
        XCTAssertEqual(estimate?.cellsZ, 4)
        XCTAssertEqual(estimate?.total, 200)
        XCTAssertGreaterThanOrEqual(estimate?.finalMeshLow ?? 0, estimate?.total ?? 0)
        XCTAssertGreaterThan(estimate?.finalMeshHigh ?? 0, estimate?.total ?? 0)
        XCTAssertEqual(estimate?.level, .green)
    }

    func testEstimateIncludesSnappyRefinementAndLayerAllowance() {
        let domain = ComputationalDomain(minX: 0, maxX: 4_000, minY: 0, maxY: 1_000, minZ: 0, maxZ: 1_000)
        let estimate = MeshCellEstimate.estimate(
            domain: domain,
            cellSizeMillimetres: 20,
            characteristicLengthMetres: 1.0,
            hardware: HostHardwareProfile(ramBytes: 32 * 1_073_741_824, processorCount: 12)
        )
        XCTAssertEqual(estimate?.total, 500_000)
        XCTAssertGreaterThan(estimate?.finalMeshLow ?? 0, 500_000)
        XCTAssertGreaterThan(estimate?.finalMeshHigh ?? 0, estimate?.finalMeshLow ?? 0)
    }

    func testBudgetScalesWithRAM() {
        let small = MeshCellBudget.forHardware(HostHardwareProfile(ramBytes: 16 * 1_073_741_824, processorCount: 8))
        let large = MeshCellBudget.forHardware(HostHardwareProfile(ramBytes: 48 * 1_073_741_824, processorCount: 24))
        XCTAssertGreaterThan(large.greenMax, small.greenMax)
        XCTAssertGreaterThan(large.orangeMax, small.orangeMax)
        XCTAssertEqual(large.level(for: small.greenMax), .green)
    }
}
