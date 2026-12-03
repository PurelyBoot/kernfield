//
//  CFDViewCacheStoreTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDViewCacheStoreTests: XCTestCase {
    func testComputedViewRoundTripsThroughTheCaseFolder() throws {
        let casePath = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldViews-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: casePath) }

        var body = ResultsMeshData(
            vertices: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)],
            displacements: nil,
            scalars: [0.1, 0.2, 0.3],
            indices: [0, 1, 2],
            scalarLabel: "Cp",
            scalarUnit: "",
            minScalar: -1,
            maxScalar: 1,
            colormapStyle: .diverging
        )
        body.claySurface = true
        body.streamlines = StreamlineSet(
            points: [SIMD3(0, 0, 1), SIMD3(1, 0, 1), SIMD3(2, 0, 1)],
            scalars: [10, 20, 30],
            lines: [[0, 1], [1, 2]],
            scalarLabel: "|U|", scalarUnit: "m/s", minScalar: 10, maxScalar: 33
        )
        var vortex = body
        vortex.streamlines = nil
        vortex.claySurface = false
        body.overlayMeshes = [vortex]

        try CFDViewCacheStore.save(body, mode: .vortices, casePath: casePath)
        let restored = try XCTUnwrap(CFDViewCacheStore.load(mode: .vortices, casePath: casePath))
        XCTAssertEqual(restored, body)

        CFDViewCacheStore.clear(casePath: casePath)
        XCTAssertNil(CFDViewCacheStore.load(mode: .vortices, casePath: casePath))
    }
}
