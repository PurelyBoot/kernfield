import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class FEMHotspotTests: XCTestCase {
    func testStressHotspotsAreSortedDescending() {
        let results = FEMNodalResults(nodes: [
            .init(id: 1, position: .zero, displacement: .zero, vonMises: 10),
            .init(id: 2, position: SIMD3(1, 0, 0), displacement: .zero, vonMises: 30)
        ], surfaceTriangles: [], maxDisplacementMagnitude: 0, displayDisplacementMagnitude: 0, maxVonMises: 30, displayVonMises: 30)
        XCTAssertEqual(FEMHotspotFinder.top(results, quantity: .vonMises).map(\.nodeID), [2, 1])
    }
}
