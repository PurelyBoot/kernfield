import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class FEMResultDisplayTests: XCTestCase {
    /// Voxel bar [mm]; stress = x + 10 z in MPa, displacement grows along x.
    private func bar(size: SIMD3<Int>, cell: Double) -> FEMNodalResults {
        let n = SIMD3(size.x + 1, size.y + 1, size.z + 1)
        func id(_ x: Int, _ y: Int, _ z: Int) -> Int32 { Int32(x + n.x * (y + n.y * z)) }
        var nodes: [FEMNodalResults.Node] = [], elements: [[Int32]] = []
        for z in 0..<n.z { for y in 0..<n.y { for x in 0..<n.x {
            let p = SIMD3(Double(x), Double(y), Double(z)) * cell / 1000
            nodes.append(.init(id: nodes.count + 1, position: p, displacement: SIMD3(0, 0, -p.x * 0.01), vonMises: (p.x + 10 * p.z) * 1e9))
        } } }
        for z in 0..<size.z { for y in 0..<size.y { for x in 0..<size.x {
            elements.append([id(x, y, z), id(x + 1, y, z), id(x + 1, y + 1, z), id(x, y + 1, z),
                             id(x, y, z + 1), id(x + 1, y, z + 1), id(x + 1, y + 1, z + 1), id(x, y + 1, z + 1)])
        } } }
        let ids = elements.enumerated().map { (type: 1, nodes: $0.element.map { Int($0) + 1 }) }
        let index = Dictionary(uniqueKeysWithValues: nodes.indices.map { ($0 + 1, $0) })
        var result = FEMNodalResults(nodes: nodes, surfaceTriangles: CalculiXResultsReader.extractSurfaceTriangles(elements: ids, idToIndex: index),
                                     maxDisplacementMagnitude: 0.0004, displayDisplacementMagnitude: 0.0004)
        result.maxVonMises = 240e6
        result.displayVonMises = 240e6
        result.elements = elements
        return result
    }

    /// Area of the drawn faces lying in the plane, all looking the same way.
    private func capArea(_ mesh: ResultsMeshData, axis: Int, at offset: Float) -> Float {
        var area: Float = 0
        for corner in stride(from: 0, to: mesh.indices.count, by: 3) {
            let p = (0..<3).map { mesh.vertices[Int(mesh.indices[corner + $0])] }
            guard p.allSatisfy({ abs($0[axis] - offset) < 1e-6 }) else { continue }
            area += simd_cross(p[1] - p[0], p[2] - p[0])[axis] / 2
        }
        return area * 1e6
    }

    private let size = SIMD3<Double>(40, 20, 20)

    func testSectionThroughElementsShowsInnerValues() throws {
        let results = bar(size: SIMD3(20, 10, 10), cell: 2)
        let display = FEMResultDisplay(nodes: results.nodeField(quantity: .vonMises), elements: results.elements, part: nil)
        XCTAssertFalse(display.showsRealSurface)
        for (axis, fraction, expected) in [(FEMSectionPlane.Axis.x, 0.33, Float(400)), (.x, 0.5, 400), (.y, 0.5, 800), (.z, 0.27, 800)] {
            for flipped in [false, true] {
                let mesh = display.mesh(section: .init(isOn: true, axis: axis, fraction: fraction, isFlipped: flipped))
                let offset = Float(size[axis.rawValue] * fraction / 1000)
                XCTAssertEqual(capArea(mesh, axis: axis.rawValue, at: offset), flipped ? -expected : expected, accuracy: 0.5)
                for (vertex, scalar) in zip(mesh.vertices, mesh.scalars) {
                    XCTAssertEqual(scalar, (vertex.x + 10 * vertex.z) * 1000, accuracy: 0.05)
                    let side = vertex[axis.rawValue] - offset
                    XCTAssertTrue(flipped ? side >= -1e-6 : side <= 1e-6)
                }
                // The camera keeps the whole part in view.
                XCTAssertEqual(mesh.bounds.max.x, 0.04, accuracy: 1e-6)
            }
        }
    }

    func testVoxelResultOnTheRealSurface() throws {
        // The part is slightly smaller than its voxels, as with a sloped or round shape.
        let results = bar(size: SIMD3(20, 10, 10), cell: 2)
        let source = GenerativeTestBox.mesh(size: size)
        let part = STLMesh(boundingBox: source.boundingBox, vertices: source.vertices.map { $0 * 0.98 }, indices: source.indices)
        let display = FEMResultDisplay(nodes: results.nodeField(quantity: .vonMises), elements: results.elements, part: part)
        XCTAssertTrue(display.showsRealSurface)
        let whole = display.mesh(section: FEMSectionPlane())
        XCTAssertGreaterThan(whole.triangleCount, 1000, "large flat faces must carry the field")
        for (index, vertex) in whole.vertices.enumerated() {
            XCTAssertEqual(whole.scalars[index], (vertex.x + 10 * vertex.z) * 1000, accuracy: 0.05)
            XCTAssertEqual(whole.displacements?[index].z ?? 0, -vertex.x * 0.01, accuracy: 1e-6)
        }
        // Every edge has exactly two triangles: no gaps after the refinement.
        var edges: [SIMD2<UInt32>: Int] = [:]
        for corner in stride(from: 0, to: whole.indices.count, by: 3) {
            for k in 0..<3 {
                let a = whole.indices[corner + k], b = whole.indices[corner + (k + 1) % 3]
                edges[SIMD2(min(a, b), max(a, b)), default: 0] += 1
            }
        }
        XCTAssertTrue(edges.values.allSatisfy { $0 == 2 })
        let cut = display.mesh(section: .init(isOn: true, axis: .x, fraction: 0.5))
        XCTAssertEqual(capArea(cut, axis: 0, at: 0.0196), 19.6 * 19.6, accuracy: 0.5)
    }

    /// Smoothed parts have almost level edges right at the top of a cut.
    func testSectionWithAlmostLevelTopEdge() {
        let results = bar(size: SIMD3(20, 10, 10), cell: 2)
        let source = GenerativeTestBox.mesh(size: size)
        var vertices = source.vertices
        for z in stride(from: 2, to: vertices.count, by: 3) where vertices[z] > 19 && vertices[z - 1] > 10 { vertices[z] = Float(20).nextDown }
        let part = STLMesh(boundingBox: source.boundingBox, vertices: vertices, indices: source.indices)
        let display = FEMResultDisplay(nodes: results.nodeField(quantity: .vonMises), elements: results.elements, part: part)
        XCTAssertTrue(display.showsRealSurface)
        for step in 0...20 {
            let mesh = display.mesh(section: .init(isOn: true, axis: .x, fraction: Double(step) / 20))
            let offset = Float(0.04) * Float(min(0.999, max(0.001, Double(step) / 20)))
            XCTAssertEqual(capArea(mesh, axis: 0, at: offset), 400, accuracy: 1)
        }
    }

    func testForeignGeometryIsNotPainted() {
        let results = bar(size: SIMD3(20, 10, 10), cell: 2)
        let other = GenerativeTestBox.mesh(size: SIMD3(80, 20, 20))
        XCTAssertFalse(FEMResultDisplay(nodes: results.nodeField(quantity: .vonMises), elements: results.elements, part: other).showsRealSurface)
    }

    func testWorstValueOfAllCasesStillDeforms() {
        let small = bar(size: SIMD3(4, 2, 2), cell: 2)
        var large = small
        for index in large.nodes.indices { large.nodes[index].displacement *= -3 }
        large.maxDisplacementMagnitude *= 3
        let worst = FEMNodalResults.envelope([small, large])
        let mesh = worst.nodeField(quantity: .vonMises)
        XCTAssertGreaterThan(mesh.displacements?.map { $0.z }.max() ?? 0, 0)
        XCTAssertNotEqual(mesh.deformedVertices(scale: 0), mesh.deformedVertices(scale: 10))
    }

    @MainActor
    func testModelDrawsTheCutPartAndFollowsTheSlider() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldDisplay-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try STLMeshPrep.writeBinarySTL(mesh: GenerativeTestBox.mesh(size: size), to: folder.appendingPathComponent("geometry.stl"))
        let model = WorkbenchModel()
        model.calculiXCasePath = folder.path
        model.femColorQuantity = .vonMises
        model.femNodalResults = bar(size: SIMD3(20, 10, 10), cell: 2)
        model.refreshFEMResultsMesh()
        func settle() async throws {
            for _ in 0..<200 where model.femDisplayIsBuilding || model.femDisplayMesh == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        try await settle()
        XCTAssertEqual(model.femDisplay?.showsRealSurface, true)
        model.femSection.isOn = true
        for step in 1...20 { model.femSection.fraction = Double(step) / 40 }
        model.femSection.fraction = 0.25
        try await settle()
        let shown = try XCTUnwrap(model.femDisplayMesh)
        XCTAssertEqual(shown.vertices.map(\.x).max() ?? 0, 0.01, accuracy: 1e-5)
        model.femSection.isOn = false
        model.femShowsRealSurface = false
        XCTAssertNil(model.femDisplayMesh)
        model.femResultsMesh = nil
        XCTAssertNil(model.femDisplayMesh)
    }
}
