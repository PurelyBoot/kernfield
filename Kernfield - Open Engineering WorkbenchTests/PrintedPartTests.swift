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
