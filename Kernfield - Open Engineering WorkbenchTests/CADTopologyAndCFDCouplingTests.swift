import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class TopologyToCADTests: XCTestCase {
    private func volume(_ body: CADBRepPreview.Body) -> Double {
        var total = 0.0
        for i in stride(from: 0, to: body.positions.count, by: 3) {
            let a = SIMD3<Double>(body.positions[i]), b = SIMD3<Double>(body.positions[i + 1]), c = SIMD3<Double>(body.positions[i + 2])
            total += simd_dot(a, simd_cross(b, c)) / 6
        }
        return total
    }

    /// The smoothed Topo-Opt surface becomes an OpenCASCADE solid that later
    /// CAD features can cut, i.e. a real editable body and not just a mesh.
    func testTopologyProposalBecomesAnEditableCADBody() throws {
        try requireGmsh()
        let n = 12
        let design = VoxelSolid(nx: n, ny: n, nz: 4, minX: -6, minY: -6, minZ: 0, dx: 1, dy: 1, dz: 1, solid: Array(repeating: true, count: n * n * 4))
        var densities = [Float](repeating: 1, count: n * n * 4)
        for z in 0..<4 { for y in 4..<8 { for x in 4..<8 { densities[design.index(x, y, z)] = 0 } } }
        let kept = TopologyResultExport.keptSolid(designSpace: design, densities: densities)
        let mesh = try TopologyResultExport.smoothedShellMesh(from: kept, preserving: design, smoothing: .strong)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldTopoBody-\(UUID().uuidString).step")
        defer { try? FileManager.default.removeItem(at: url) }
        try FacetedBRepSTEPWriter.write(mesh: mesh, to: url)

        var body = CADFeature.primitive(.importedBody)
        body.sourcePath = url.path
        var document = CADPartDocument.standard
        document.features = [body]
        let imported = try OpenCASCADEBRepService.evaluatePreview(document: document)
        XCTAssertEqual(imported.bodies.count, 1)
        let voxelVolume = Double(kept.solidCellCount)
        XCTAssertEqual(volume(imported.bodies[0]), voxelVolume, accuracy: voxelVolume * 0.02)

        // Cut a hole into the imported body: it behaves like any other solid.
        var circle = CADFeature(name: "c", kind: .sketchCircle, parameters: ["x": -4, "y": -4, "diameter": 2], sketchPlane: .xy)
        circle.sketchOffset = 0
        var cut = CADFeature.primitive(.sketchExtrude)
        cut.sketchPlane = .xy
        cut.profileSeeds = [CADPoint2D(-4, -4)]
        cut.parameters = ["length": 4, "operation": Double(CADExtrudeOperation.cut.rawValue)]
        cut.sourceFeatureID = body.id
        document.features = [body, circle, cut]
        let cutResult = try OpenCASCADEBRepService.evaluatePreview(document: document)
        XCTAssertEqual(cutResult.bodies.count, 1)
        XCTAssertEqual(volume(cutResult.bodies[0]), volume(imported.bodies[0]) - .pi * 4, accuracy: 1)
    }
}

final class CFDPressureCouplingTests: XCTestCase {
    /// Two hexahedra side by side: 2 × 1 × 1 cm.
    private func slab() -> CalculiXMeshData {
        var nodes: [CalculiXMeshData.Node] = []
        var id = 1
        var index: [SIMD3<Int>: Int] = [:]
        for z in 0...1 { for y in 0...1 { for x in 0...2 {
            nodes.append(CalculiXMeshData.Node(id: id, x: Double(x) * 0.01, y: Double(y) * 0.01, z: Double(z) * 0.01))
            index[SIMD3(x, y, z)] = id
            id += 1
        } } }
        func hex(_ x: Int) -> [Int] {
            [index[SIMD3(x, 0, 0)]!, index[SIMD3(x + 1, 0, 0)]!, index[SIMD3(x + 1, 1, 0)]!, index[SIMD3(x, 1, 0)]!,
             index[SIMD3(x, 0, 1)]!, index[SIMD3(x + 1, 0, 1)]!, index[SIMD3(x + 1, 1, 1)]!, index[SIMD3(x, 1, 1)]!]
        }
        return CalculiXMeshData(nodes: nodes, elements: [.init(id: 1, nodeIDs: hex(0)), .init(id: 2, nodeIDs: hex(1))], elementType: "C3D8")
    }

    func testExteriorFacesOfTwoHexahedra() {
        XCTAssertEqual(CFDPressureLoadMapper.exteriorFaces(of: slab()).count, 10)
    }

    func testTopPressureGivesDownwardResultant() {
        // CFD wall samples only on the top face (z = 1 cm), 1 kPa.
        var points: [SIMD3<Double>] = []
        for i in 0...20 { for j in 0...10 { points.append(SIMD3(Double(i) * 0.001, Double(j) * 0.001, 0.01)) } }
        let field = CFDWallPressureField(points: points, pressure: Array(repeating: 1000, count: points.count))
        let result = CFDPressureLoadMapper.map(field, onto: slab(), maxDistanceMetres: 0.002)
        XCTAssertEqual(result.mappedFaces, 2)
        XCTAssertEqual(result.skippedFaces, 8)
        // p · A = 1000 Pa · 2 cm² = 0.2 N, pushing down onto the top face.
        XCTAssertEqual(result.totalForce.z, -0.2, accuracy: 1e-9)
        XCTAssertEqual(result.totalForce.x, 0, accuracy: 1e-12)
        XCTAssertEqual(result.nodalForces.count, 6)
    }

    func testKinematicPressureIsMultipliedByDensity() throws {
        let poly = VTKPolyData(points: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)], indices: [0, 1, 2],
                               pointScalars: ["p": [10, 20, 30]], cellScalars: [:])
        let field = try CFDPressureLoadMapper.field(from: poly, load: FEMCFDPressureLoad(casePath: "", density: 1.2, pressureIsKinematic: true, scale: 2))
        XCTAssertEqual(field.pressure, [24, 48, 72])
        let cellOnly = VTKPolyData(points: poly.points, indices: poly.indices, pointScalars: [:], cellScalars: ["p": [5]])
        let centroid = try CFDPressureLoadMapper.field(from: cellOnly, load: FEMCFDPressureLoad(casePath: "", pressureIsKinematic: false))
        XCTAssertEqual(centroid.pressure, [5])
        XCTAssertEqual(centroid.points[0].x, 1.0 / 3, accuracy: 1e-6)
    }

    func testMappedForcesAreWrittenAsNodalLoads() {
        let text = CalculiXInpWriter.inpContents(
            mesh: slab(), material: MaterialCatalog.all[0], gravityMagnitude: 0,
            fixedSets: [(name: "Nfix", nodeIDs: [1], restraint: .fixed)],
            nodalForces: [7: SIMD3(0, 0, -0.05)]
        )
        XCTAssertTrue(text.contains("*CLOAD\n7, 3, -0.05"))
    }

    func testCouplingSettingsRoundTrip() throws {
        var settings = FEMAnalysisSettings.standard
        settings.cfdPressureLoad = FEMCFDPressureLoad(casePath: "/tmp/case", density: 998, pressureIsKinematic: true, scale: 1.5, maxDistanceMillimetres: 3)
        let decoded = try JSONDecoder().decode(FEMAnalysisSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.cfdPressureLoad, settings.cfdPressureLoad)
        XCTAssertNil(try JSONDecoder().decode(FEMAnalysisSettings.self, from: JSONEncoder().encode(FEMAnalysisSettings.standard)).cfdPressureLoad)
    }
}
