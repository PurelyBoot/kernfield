import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class FEMMeshQualityTests: XCTestCase {
    func testRegularHexPassesQualityCheck() {
        let mesh = CalculiXMeshData(
            nodes: cubeNodes(),
            elements: [.init(id: 1, nodeIDs: Array(1...8))],
            elementType: "C3D8"
        )
        let report = FEMMeshQuality.inspect(mesh)
        XCTAssertEqual(report.level, .pass)
        XCTAssertEqual(report.minimumEdgeMetres, 1, accuracy: 1e-12)
        XCTAssertEqual(report.maximumEdgeRatio, sqrt(3), accuracy: 1e-12)
    }

    func testCollapsedElementIsCritical() {
        var nodes = cubeNodes()
        nodes[7] = .init(id: 8, x: 0, y: 0, z: 0)
        let report = FEMMeshQuality.inspect(CalculiXMeshData(
            nodes: nodes, elements: [.init(id: 1, nodeIDs: Array(1...8))], elementType: "C3D8"
        ))
        XCTAssertEqual(report.level, .critical)
        XCTAssertEqual(report.degenerateElementCount, 1)
    }

    private func cubeNodes() -> [CalculiXMeshData.Node] {
        [
            .init(id: 1, x: 0, y: 0, z: 0), .init(id: 2, x: 1, y: 0, z: 0),
            .init(id: 3, x: 1, y: 1, z: 0), .init(id: 4, x: 0, y: 1, z: 0),
            .init(id: 5, x: 0, y: 0, z: 1), .init(id: 6, x: 1, y: 0, z: 1),
            .init(id: 7, x: 1, y: 1, z: 1), .init(id: 8, x: 0, y: 1, z: 1)
        ]
    }
}
