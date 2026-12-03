//
//  ResultsMeshDataTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class ResultsMeshDataTests: XCTestCase {
    func testPackVerticesIsContiguousXYZWithoutSIMDPadding() {
        let points = [
            SIMD3<Float>(1, 2, 3),
            SIMD3<Float>(4, 5, 6)
        ]
        let packed = ResultsMeshData.packVertices(points)
        XCTAssertEqual(packed, [1, 2, 3, 4, 5, 6])
        // Guard against accidental SIMD3 buffer dumps (stride 16 → 8 floats for 2 points).
        XCTAssertEqual(packed.count, points.count * 3)
        XCTAssertEqual(MemoryLayout<SIMD3<Float>>.stride, 16)
    }
}
