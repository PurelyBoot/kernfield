//
//  PrintedPartTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  A sliced part comes back onto its design with walls, infill, loads and supports.
//

import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class PrintedPartTests: XCTestCase {
    private typealias V3 = SIMD3<Double>

    /// L profile: 40 × 14 × 24 mm, 10 mm thick, extruded along y.
    private func design() throws -> STLMesh {
        var solid = VoxelSolid(nx: 40, ny: 14, nz: 24, minX: 0, minY: 0, minZ: 0, dx: 1, dy: 1, dz: 1, solid: [Bool](repeating: false, count: 40 * 14 * 24))
        for z in 0..<24 { for y in 0..<14 { for x in 0..<40 where z < 10 || x < 10 { solid.solid[solid.index(x, y, z)] = true } } }
        return try GCodeToolpathReconstructor.voxelShellSTL(solid)
    }

    /// The profile printed lying on its side: layers grow along the design's y,
    /// bed x = design z, bed y = design x, shifted to the middle of the bed.
    private func gcode() -> String {
        var lines = ["; filament_type = PETG", "G90", "M83"]
        func e(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { simd_length(b - a) * 0.45 * 0.2 / (Double.pi / 4 * 1.75 * 1.75) }
        func path(_ points: [SIMD2<Double>]) {
            lines.append(String(format: "G1 X%.3f Y%.3f F6000", points[0].x + 100, points[0].y + 80))
            for (a, b) in zip(points, points.dropFirst()) { lines.append(String(format: "G1 X%.3f Y%.3f E%.5f", b.x + 100, b.y + 80, e(a, b))) }
        }
        for layer in 0..<70 {
            lines += [";LAYER_CHANGE", ";HEIGHT:0.2", String(format: "G1 Z%.3f F600", 0.2 * Double(layer + 1)), ";WIDTH:0.45"]
            for (name, d) in [("External perimeter", 0.225), ("Perimeter", 0.675)] {
                lines.append(";TYPE:" + name)
                path([[d, d], [24 - d, d], [24 - d, 10 - d], [10 - d, 10 - d], [10 - d, 40 - d], [d, 40 - d], [d, d]])
            }
            let isSolid = layer < 4 || layer >= 66
            lines.append(isSolid ? ";TYPE:Solid infill" : ";TYPE:Internal infill")
            for c in stride(from: 1.1, to: layer % 2 == 0 ? 22.9 : 38.9, by: isSolid ? 0.45 : 3) {
                if layer % 2 == 0 { path([[c, 0.9], [c, c < 9 ? 39.1 : 9.1]]) } else { path([[0.9, c], [c < 9 ? 23.1 : 9.1, c]]) }
            }
        }
        return lines.joined(separator: "\n")
    }

    private func face(_ mesh: STLMesh, _ matches: (V3) -> Bool) throws -> FEMFaceRegion {
        let triangles = (0..<mesh.triangleCount).filter { t in
            let v = STLFaceClusterer.triangleVertices(mesh: mesh, triangle: t)
            return [v.0, v.1, v.2].allSatisfy { matches(V3(Double($0.0), Double($0.1), Double($0.2))) }
        }
        return try XCTUnwrap(STLFaceClusterer.region(from: mesh, triangleIndices: triangles))
    }

    func testPrintFindsItsPlaceAndKeepsWhatItKnows() throws {
        let design = try design(), path = PrintToolpathParser.parse(gcode: gcode())
        XCTAssertEqual(path.filamentType, "PETG")
        XCTAssertEqual(path.layerCount, 70)
        let result = try GCodeToolpathReconstructor.reconstruct(path: path, design: design)
        let alignment = try XCTUnwrap(result.alignment)
        XCTAssertFalse(alignment.isAmbiguous)
        XCTAssertEqual(alignment.placement.angleDegrees, 120, accuracy: 0.5)
        XCTAssertEqual(abs(alignment.placement.buildDirection.y), 1, accuracy: 1e-3)
        let box = result.mesh.boundingBox
        for (value, expected) in [(box.minX, 0.0), (box.maxX, 40), (box.minY, 0), (box.maxY, 14), (box.minZ, 0), (box.maxZ, 24)] {
            XCTAssertEqual(Double(value), expected, accuracy: 0.15)
        }

        // Every bit of plastic is somewhere in the grid, walls are denser than infill.
        let solid = result.solid, fill = try XCTUnwrap(solid.validPrintData)
        let expected = path.segments.reduce(0) { $0 + Double($1.volume) }
        let stored = fill.cells.reduce(0) { $0 + ($1 > 0 ? fill.levels[Int($1) - 1].density : 0) } * solid.dx * solid.dy * solid.dz
        XCTAssertEqual(stored, expected, accuracy: 0.05 * expected)
        let core = fill.levels[Int(fill.cells[solid.index(Int(20 / solid.dx), solid.ny / 2, Int(5 / solid.dz))]) - 1]
        XCTAssertLessThan(core.density, 0.45)
        XCTAssertLessThan(core.stiffness, core.density)
        XCTAssertGreaterThan(try XCTUnwrap(fill.levels.last).density, 0.7)

        // Loads and supports sit on the same faces.
        let shell = result.mesh
        var fem = FEMAnalysisSettings.standard
        let end = try face(design) { abs($0.x - 40) < 1e-3 }, top = try face(design) { abs($0.z - 24) < 1e-3 }
        fem.surfaceSupports = [FEMSurfaceSupport(name: "Clamp", region: end, restraint: .fixed)]
        fem.surfaceLoads = [FEMSurfaceLoad(name: "Pull", region: top, direction: .plusX, magnitudeKind: .forceNewtons, magnitude: 50)]
        var transfer = PrintSetupTransfer(design: design, printed: shell, cell: solid.effectiveCellMillimetres)
        let moved = transfer.settings(fem, cell: solid.effectiveCellMillimetres)
        XCTAssertEqual(transfer.lost, [])
        let clamp = try XCTUnwrap(moved.surfaceSupports.first).region, pull = try XCTUnwrap(moved.surfaceLoads.first)
        XCTAssertEqual(clamp.area, 140, accuracy: 25)
        XCTAssertEqual(pull.region.area, 140, accuracy: 25)
        XCTAssertEqual(pull.magnitude, 50)
        for t in clamp.triangleIndices {
            let v = STLFaceClusterer.triangleVertices(mesh: shell, triangle: t)
            XCTAssertEqual(Double(v.0.0), 40, accuracy: solid.effectiveCellMillimetres)
        }
        XCTAssertFalse(moved.usesConformingMesh)

        // A face that was not printed is reported, not silently dropped.
        var elsewhere = fem
        let lone = STLMesh(boundingBox: design.boundingBox, vertices: design.vertices.map { $0 + 100 }, indices: design.indices)
        elsewhere.surfaceLoads = []
        var lostTransfer = PrintSetupTransfer(design: lone, printed: shell, cell: solid.effectiveCellMillimetres)
        XCTAssertTrue(lostTransfer.settings(elsewhere, cell: 1).surfaceSupports.isEmpty)
        XCTAssertEqual(lostTransfer.lost.count, 1)

        // FEM: one material per level, elements of a level together, one connected mesh.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kf-print-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let mesh = try CalculiXVoxelMesher.writeMSH2(solid: solid, to: folder.appendingPathComponent("mesh.msh"))
        XCTAssertEqual(mesh.elements.map(\.body), mesh.elements.map(\.body).sorted())
        XCTAssertEqual(Set(mesh.elements.map(\.body)), Set(1...fill.levels.count))
        let levels = try XCTUnwrap(CalculiXVoxelMesher.printLevels(casePath: folder.path))
        XCTAssertEqual(levels, fill.levels)
        let petg = try XCTUnwrap(MaterialCatalog.material(catalogID: PrintedFill.catalogID(filament: "PETG") ?? ""))
        let materials = PrintedFill.materials(levels: levels, base: petg)
        XCTAssertEqual(try XCTUnwrap(materials[1]).youngsModulusPa, petg.youngsModulusPa * levels[0].stiffness, accuracy: 1)

        // Larger FEM cells keep the plastic; the optimizer sees a plain solid.
        let coarse = solid.coarsenedPrint(cellMillimetres: 2 * solid.dx), rough = try XCTUnwrap(coarse.validPrintData)
        XCTAssertLessThan(coarse.solidCellCount, solid.solidCellCount / 4)
        let kept = rough.cells.reduce(0) { $0 + ($1 > 0 ? rough.levels[Int($1) - 1].density : 0) } * coarse.dx * coarse.dy * coarse.dz
        XCTAssertEqual(kept, stored, accuracy: 0.08 * stored)
        XCTAssertNil(solid.withoutPrintData.printed)
    }

    /// One element per print line: all plastic is kept, the gaps of the infill stay open,
    /// and the faces lie where they were picked on the averaged part.
    func testMeshResolvesSinglePrintLines() throws {
        var path = PrintToolpathParser.parse(gcode: gcode())
        path.segments = try GCodeToolpathReconstructor.partSegments(path).segments
        let averaged = try GCodeToolpathReconstructor.reconstruct(path: path, design: design())
        let placement = try XCTUnwrap(averaged.alignment?.placement), box = averaged.mesh.boundingBox
        let deposited = path.segments.reduce(0) { $0 + Double($1.volume) }
        for layers in [1, 2] {
            let solid = try GCodeToolpathReconstructor.lineResolved(path: path, placement: placement, box: box, layersPerCell: layers)
            XCTAssertEqual(solid.dy, 0.2 * Double(layers), accuracy: 0.01)
            XCTAssertEqual(solid.dx, 0.45, accuracy: 0.02)
            let fill = try XCTUnwrap(solid.validPrintData)
            let stored = fill.cells.reduce(0) { $0 + ($1 > 0 ? fill.levels[Int($1) - 1].density : 0) } * solid.dx * solid.dy * solid.dz
            XCTAssertEqual(stored, deposited, accuracy: 0.03 * deposited)
            XCTAssertEqual(Double(fill.lineElementEstimate(layersPerCell: layers)), Double(solid.solidCellCount), accuracy: 0.3 * Double(solid.solidCellCount))
            // Between the solid layers most of the core is air; the wall beside it is not.
            let y = solid.ny / 2
            var core = 0, coreFilled = 0, wall = 0, wallFilled = 0
            for z in 0..<solid.nz { for x in 0..<solid.nx {
                let p = SIMD2((Double(x) + 0.5) * solid.dx, (Double(z) + 0.5) * solid.dz), filled = solid.solid[solid.index(x, y, z)]
                if p.x > 12, p.x < 36, p.y > 2, p.y < 8 { core += 1; if filled { coreFilled += 1 } }
                if p.x > 12, p.x < 36, p.y < 0.45 { wall += 1; if filled { wallFilled += 1 } }
            } }
            XCTAssertLessThan(Double(coreFilled), 0.6 * Double(core))
            XCTAssertGreaterThan(coreFilled, 0)
            XCTAssertEqual(wallFilled, wall)
            // Coarser cells were asked for, but the lines must survive.
            XCTAssertEqual(solid.coarsenedPrint(cellMillimetres: 4), solid)
        }
        var tilted = placement
        tilted.rotation = simd_double3x3(simd_quatd(angle: 0.3, axis: simd_normalize(V3(1, 0.4, 0.2)))) * placement.rotation
        XCTAssertThrowsError(try GCodeToolpathReconstructor.lineResolved(path: path, placement: tilted, box: box, layersPerCell: 1))
    }

    /// The drawn beads are closed bodies as wide and high as the printed lines.
    func testDrawnBeadsHaveTheSizeOfTheLines() throws {
        var path = PrintToolpathParser.parse(gcode: gcode())
        path.segments = try GCodeToolpathReconstructor.partSegments(path).segments
        let mesh = PrintPathMesh(path, placement: PrintPlacement(), chunkVertices: 5_000)
        XCTAssertGreaterThan(mesh.chunks.count, 2)
        XCTAssertEqual(mesh.layerTops.count, 70)
        XCTAssertEqual(try XCTUnwrap(mesh.layerTops.last), 14, accuracy: 0.01)
        var volume = 0.0, low = V3(repeating: .infinity), high = -low
        for chunk in mesh.chunks {
            func point(_ i: UInt32) -> V3 { let k = Int(i) * PrintPathMesh.floatsPerVertex; return V3(Double(chunk.vertices[k]) - 110, Double(chunk.vertices[k + 1]) - 100, Double(chunk.vertices[k + 2])) }
            for t in stride(from: 0, to: chunk.indices.count, by: 3) {
                let a = point(chunk.indices[t]), b = point(chunk.indices[t + 1]), c = point(chunk.indices[t + 2])
                volume += simd_dot(a, simd_cross(b, c)) / 6
                low = simd_min(low, simd_min(a, simd_min(b, c))); high = simd_max(high, simd_max(a, simd_max(b, c)))
            }
            XCTAssertEqual(chunk.triangles(upTo: 1_000), chunk.indices.count / 3)
            XCTAssertEqual(chunk.triangles(upTo: -1), 0)
        }
        // Outward surface; the rounded sides leave out a little of the rectangle.
        let drawn = path.segments.reduce(0) { $0 + Double(simd_distance($1.start, $1.end) * $1.width * $1.height) }
        XCTAssertEqual(volume, 0.81 * drawn, accuracy: 0.03 * drawn)
        XCTAssertEqual(high.x - low.x, 24, accuracy: 0.02)
        XCTAssertEqual(high.y - low.y, 40, accuracy: 0.02)
        XCTAssertEqual(high.z - low.z, 14, accuracy: 0.02)
        let shown = [10, 20].map { limit in mesh.chunks.reduce(0) { $0 + $1.triangles(upTo: limit) } }
        XCTAssertLessThan(shown[0], shown[1])
    }

    /// Parts imported before the position was stored find it again.
    func testPrintPathsFindTheirPart() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldPaths-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let print = folder.appendingPathComponent("L.gcode")
        try gcode().write(to: print, atomically: true, encoding: .utf8)
        let imported = try GeometryImportService().importToolpath(from: print, intoProjectBundle: folder, design: design())
        let source = PrintPathSource(stlPath: imported.storedURL.path, toolpathPath: print.path)
        let first = try source.load().placement
        XCTAssertEqual(first, imported.printAlignment?.placement)
        try FileManager.default.removeItem(at: PrintPathSource.sidecarURL(forSTL: imported.storedURL))
        let again = try source.load()
        let own = GCodeToolpathReconstructor.bounds(again.path.segments, again.placement)
        XCTAssertLessThan(simd_reduce_max(simd_abs(own.low)), 0.6)
        XCTAssertLessThan(simd_reduce_max(simd_abs(own.high - V3(40, 14, 24))), 0.6)
        XCTAssertTrue(FileManager.default.fileExists(atPath: PrintPathSource.sidecarURL(forSTL: imported.storedURL).path))
    }

    /// A model printed at half size is laid onto the reduced design; its faces come along.
    func testPrintAtAnotherScaleIsRecognised() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldScale-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let print = folder.appendingPathComponent("L.gcode")
        try gcode().write(to: print, atomically: true, encoding: .utf8)
        let large = try design().scaled(by: 2)
        let imported = try GeometryImportService().importToolpath(from: print, intoProjectBundle: folder, design: large)
        XCTAssertEqual(imported.printScale, 0.5)
        XCTAssertNotNil(imported.printAlignment)
        XCTAssertEqual(Double(imported.boundingBox.maxX), 40, accuracy: 0.2)

        let picked = try face(large) { abs($0.z) < 1e-3 }
        let cell = try XCTUnwrap(imported.voxelSolid).effectiveCellMillimetres
        var transfer = PrintSetupTransfer(design: large, printed: try STLAnalyzer().parseSTL(at: imported.storedURL.path), cell: cell, scale: imported.printScale)
        let moved = try XCTUnwrap(transfer.region(picked))
        XCTAssertEqual(moved.area, 40 * 14, accuracy: 60)
        XCTAssertEqual(moved.centroidX, picked.centroidX / 2, accuracy: 1e-6)
    }

    func testAForeignPartIsNotForcedOntoTheDesign() throws {
        let cube = VoxelSolid(nx: 30, ny: 30, nz: 30, minX: 0, minY: 0, minZ: 0, dx: 1, dy: 1, dz: 1, solid: [Bool](repeating: true, count: 27_000))
        let result = try GCodeToolpathReconstructor.reconstruct(path: PrintToolpathParser.parse(gcode: gcode()),
                                                                design: GCodeToolpathReconstructor.voxelShellSTL(cube))
        XCTAssertNil(result.alignment)
        XCTAssertEqual(Double(result.mesh.boundingBox.minX), 100, accuracy: 1)
    }

    func testArcsAndLiteralPairsAreRead() {
        // 0xFF inside packed data announces two plain characters.
        XCTAssertEqual(MeatPackDecoder.decode(Data([0xFF, 0xFF, 0xFB, 0xFF, 0x4A, 0x4B, 0x21])), "JK12")
        let path = PrintToolpathParser.parse(gcode: "G90\nM83\n;TYPE:External perimeter\nG1 X10 Y0 Z0.2\nG3 X0 Y10 I-10 J0 E1")
        let length = path.segments.reduce(0.0) { $0 + Double(simd_length($1.end - $1.start)) }
        XCTAssertEqual(length, 5 * .pi, accuracy: 0.05)
        XCTAssertEqual(path.segments.reduce(0.0) { $0 + Double($1.volume) }, Double.pi / 4 * 1.75 * 1.75, accuracy: 1e-3)
        XCTAssertTrue(path.segments.allSatisfy { abs(simd_length(SIMD2($0.end.x, $0.end.y)) - 10) < 0.05 })
    }

    func testStressRefersToThePlasticOfACell() throws {
        let frd = """
            2C
         -1         1 0.00000E+00 0.00000E+00 0.00000E+00
         -1         2 1.00000E+00 0.00000E+00 0.00000E+00
         -1         3 0.00000E+00 1.00000E+00 0.00000E+00
         -1         4 0.00000E+00 0.00000E+00 1.00000E+00
         -3
            3C
         -1         1    3    0    1
         -2         1         2         3         4
         -3
         -4  DISP        4    1
         -1         1 1.00000E-03 0.00000E+00 0.00000E+00
         -1         2 0.00000E+00 0.00000E+00 0.00000E+00
         -1         3 0.00000E+00 0.00000E+00 0.00000E+00
         -1         4 0.00000E+00 0.00000E+00 0.00000E+00
         -3
         -4  STRESS      6    1
         -1         1 1.00000E+02 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00
         -3
        """
        let plain = try CalculiXResultsReader().parseFRD(frd)
        let printed = try CalculiXResultsReader().parseFRD(frd, printLevels: [.init(stiffness: 0.25, density: 0.4)])
        XCTAssertEqual(try XCTUnwrap(plain.maxVonMises), 100, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(printed.maxVonMises), 400, accuracy: 1e-6)
        XCTAssertEqual(printed.maxDisplacementMagnitude, plain.maxDisplacementMagnitude)
    }
}
