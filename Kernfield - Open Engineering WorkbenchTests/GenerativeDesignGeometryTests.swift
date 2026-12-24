//
//  GenerativeDesignGeometryTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Prismatic contours and CAD rebuild of 3-axis results, surfaces and 3MF.
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class GenerativeDesignGeometryTests: XCTestCase {
    /// A 20 × 12 plate with an 8 × 6 pocket: one outer loop with sharp corners, one hole with four R-fillets.
    func testPocketContourGetsCutterRadiusInsideCornersOnly() {
        let dims = SIMD2(20, 12)
        var solid = [Bool](repeating: true, count: 240)
        for v in 3..<9 { for u in 6..<14 { solid[v * 20 + u] = false } }
        let loops = PrismaticContours.traceLoops(solid, dims: dims)
        XCTAssertEqual(loops.count, 2)
        let shaped = loops.map { PrismaticContours.shape($0.map { SIMD2(Double($0.x), Double($0.y)) }, cell: 1, radius: 1.5) }
        let outer = shaped.first { $0.0.isOuter }!.0
        let hole = shaped.first { !$0.0.isOuter }!.0
        XCTAssertEqual(abs(outer.signedArea), 240, accuracy: 1e-9)
        XCTAssertTrue(outer.segments.allSatisfy { if case .line = $0 { return true } else { return false } }, "outside corners stay sharp")
        let arcs = hole.segments.compactMap { segment -> Double? in if case .arc(_, let r, _, _) = segment { return r } else { return nil } }
        XCTAssertEqual(arcs.count, 4)
        for r in arcs { XCTAssertEqual(r, 1.5, accuracy: 1e-9) }
        // Filleted pocket area: 8·6 − 4·(1 − π/4)·R².
        let cornerLoss: Double = 1.0 - Double.pi / 4.0
        let expectedArea: Double = 48.0 - 4.0 * cornerLoss * 2.25
        XCTAssertEqual(abs(hole.signedArea), expectedArea, accuracy: 1e-9)
        // Every segment ends where the next one starts.
        for loop in [outer, hole] {
            for (a, b) in zip(loop.segments, loop.segments.dropFirst() + [loop.segments[0]]) {
                XCTAssertLessThan(simd_distance(a.end, b.start), 1e-9)
            }
        }
    }

    /// A face region marks the voxel layer at that face only (regression: the
    /// triangle distance had the wrong sign and every face fell back to a ball).
    func testFaceRegionMarksOnlyTheLayerAtTheFace() {
        let size = SIMD3<Double>(24, 24, 24)
        let solid = GenerativeTestBox.solid(size: size, cell: 2)
        let mesh = GenerativeTestBox.mesh(size: size)
        for face in [GenerativeTestBox.Face.minX, .maxY, .minZ] {
            let mask = TopologyOptimizationPipeline.buildPassiveMask(designSpace: solid, regions: [GenerativeTestBox.region(face, size: size)],
                                                                     stlMesh: mesh, freezeMinZ: false, freezeGravityTop: false, dilateCells: 0)
            XCTAssertEqual(mask.filter { $0 }.count, 144, "\(face)")
        }
    }

    /// Staircases of a diagonal edge become one straight line.
    func testDiagonalStaircaseSimplifiesToALine() {
        let n = 16
        var solid = [Bool](repeating: false, count: n * n)
        for v in 0..<n { for u in 0..<n where u <= v { solid[v * n + u] = true } }
        let loop = PrismaticContours.traceLoops(solid, dims: SIMD2(n, n))[0]
        let shaped = PrismaticContours.shape(loop.map { SIMD2(Double($0.x), Double($0.y)) }, cell: 1, radius: 0).0
        XCTAssertLessThanOrEqual(shaped.segments.count, 4)
        XCTAssertEqual(abs(shaped.signedArea), Double(n * (n + 1) / 2), accuracy: Double(n))
    }

    private func millingResult() throws -> GenerativeDesignResult {
        var settings = GenerativeDesignSettings()
        settings.process = .milling3Axis
        settings.volumeFraction = 0.45
        settings.maxIterations = 16
        settings.toolDiameterMillimetres = 4
        settings.pocketStrategy = .pocketsWithFloor
        settings.floorThicknessMillimetres = 2
        return try GenerativeDesignPipeline.run(input: GenerativeTestBox.cantilever(size: [60, 30, 10], cell: 2), settings: settings)
    }

    /// The CAD rebuild of a 3-axis result: every extrude's seeds pick a closed sketch region, the regions cover the voxel
    /// sections within 12 %, and (with Gmsh installed) the OpenCASCADE solid has the voxel volume within 12 %.
    func testCADFeatureTreeRebuildsThe3AxisPart() throws {
        let result = try millingResult()
        let part = GenerativeDesignExport.prismaticPart(result)
        XCTAssertFalse(part.slabs.isEmpty)
        var document = CADPartDocument.standard
        document.features = PrismaticContours.cadFeatures(part, name: "GD")
        let extrudes = document.features.filter { $0.kind == .sketchExtrude }
        XCTAssertEqual(extrudes.count, part.slabs.count)
        let cellArea = result.domain.cellMillimetres.x * result.domain.cellMillimetres.y
        let layout = AxisLayout(dims: result.domain.dims, axis: 2, sign: 1)
        var voxelVolume = 0.0
        for (slab, extrude) in zip(part.slabs, extrudes) {
            let regions = (extrude.profileSeeds ?? []).compactMap {
                CADSketchProfiles.region(containing: $0, in: document, plane: extrude.sketchPlane ?? .xy, offset: extrude.workplaneOffset)
            }
            XCTAssertEqual(regions.count, extrude.profileSeeds?.count, "every seed lies in a closed region")
            let layer = Int(((slab.start - result.domain.originMillimetres.z) / result.domain.cellMillimetres.z).rounded())
            var cells = 0
            for v in 0..<layout.columnDims.y { for u in 0..<layout.columnDims.x where result.solid[layout.element(layer: layer, u: u, v: v)] { cells += 1 } }
            let sectionArea = Double(cells) * cellArea
            var unique: [CADSketchRegion] = []
            for region in regions where !unique.contains(region) { unique.append(region) }
            XCTAssertEqual(unique.count, regions.count, "one region per solid area")
            let regionArea = unique.reduce(0) { $0 + $1.area }
            XCTAssertEqual(regionArea, sectionArea, accuracy: 0.12 * sectionArea)
            voxelVolume += sectionArea * (slab.end - slab.start)
        }
        guard FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/gmsh") || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/gmsh") else {
            throw XCTSkip("Gmsh not installed; OpenCASCADE evaluation not checked.")
        }
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("gd-cad-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundle) }
        document.name = "GenerativeTest"
        let output = try OpenCASCADEBRepService.evaluate(document: document, projectBundleURL: bundle)
        let mesh = try STLAnalyzer().parseSTL(at: output.stlURL.path)
        // Written out: the one-line version times out in the Xcode 26 compiler.
        var positions: [SIMD3<Double>] = []
        for i in stride(from: 0, to: mesh.vertices.count, by: 3) {
            let x = Double(mesh.vertices[i]), y = Double(mesh.vertices[i + 1]), z = Double(mesh.vertices[i + 2])
            positions.append(SIMD3<Double>(x, y, z))
        }
        var triangles: [SIMD3<Int32>] = []
        for i in stride(from: 0, to: mesh.indices.count, by: 3) {
            let a = Int32(mesh.indices[i]), b = Int32(mesh.indices[i + 1]), c = Int32(mesh.indices[i + 2])
            triangles.append(SIMD3<Int32>(a, b, c))
        }
        let volume = abs(TopologySmoothSurface.signedVolume(positions, triangles))
        XCTAssertEqual(volume, voxelVolume, accuracy: 0.12 * voxelVolume, "B-rep \(volume) mm³, voxels \(voxelVolume) mm³")
    }

    func testPreviewAndSurfaceMeshesExist() throws {
        let result = try millingResult()
        let preview = try GenerativeDesignExport.previewMesh(result)
        XCTAssertGreaterThan(preview.triangleCount, 20)
        XCTAssertEqual(preview.scalars.count, preview.vertices.count)
        XCTAssertGreaterThan(preview.maxScalar, 0)
        XCTAssertGreaterThan(try GenerativeDesignExport.surfaceMesh(result).triangleCount, 20)
    }

    /// 3MF package: content types, relationship and one indexed mesh with the welded vertex and triangle counts.
    func testThreeMFPackageContainsTheMesh() throws {
        let box = GenerativeTestBox.mesh(size: [10, 20, 30])
        let data = try GenerativeDesignExport.threeMFData(mesh: box, name: "Box & co")
        let entries = try ScriptModulePackage.unzip(data)
        XCTAssertEqual(Set(entries.map(\.path)), ["[Content_Types].xml", "_rels/.rels", "3D/3dmodel.model"])
        let model = try XCTUnwrap(entries.first { $0.path == "3D/3dmodel.model" }.flatMap { String(data: $0.data, encoding: .utf8) })
        XCTAssertEqual(model.components(separatedBy: "<vertex ").count - 1, 8)
        XCTAssertEqual(model.components(separatedBy: "<triangle ").count - 1, 12)
        XCTAssertTrue(model.contains("unit=\"millimeter\""))
        XCTAssertTrue(model.contains("Box &amp; co"))
    }
}
