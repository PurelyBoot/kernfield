//
//  CFDInternalFlowTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class CFDInternalFlowTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("KernfieldDuct-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    /// Pipe along X: inner radius 10, outer 12, length 100 mm. `rims` are the
    /// triangle indices of the ring-shaped ends at x = 0 and x = 100.
    private func pipe(segments n: Int = 32, leak: Bool = false) -> (mesh: STLMesh, rims: [[Int]]) {
        var v: [Float] = []
        var indices: [UInt32] = []
        func add(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>) {
            for p in [a, b, c] {
                indices.append(UInt32(v.count / 3))
                v += [Float(p.x), Float(p.y), Float(p.z)]
            }
        }
        func p(_ x: Double, _ r: Double, _ i: Int) -> SIMD3<Double> {
            let a = 2 * .pi * Double(i % n) / Double(n)
            return SIMD3(x, r * cos(a), r * sin(a))
        }
        var rims: [[Int]] = [[], []]
        for i in 0..<n {
            if !(leak && i < 4) {
                add(p(0, 12, i), p(100, 12, i), p(100, 12, i + 1)); add(p(0, 12, i), p(100, 12, i + 1), p(0, 12, i + 1))
                add(p(0, 10, i), p(100, 10, i + 1), p(100, 10, i)); add(p(0, 10, i), p(0, 10, i + 1), p(100, 10, i + 1))
            }
            rims[0] += [indices.count / 3, indices.count / 3 + 1]
            add(p(0, 10, i), p(0, 12, i), p(0, 12, i + 1)); add(p(0, 10, i), p(0, 12, i + 1), p(0, 10, i + 1))
            rims[1] += [indices.count / 3, indices.count / 3 + 1]
            add(p(100, 10, i), p(100, 12, i + 1), p(100, 12, i)); add(p(100, 10, i), p(100, 10, i + 1), p(100, 12, i + 1))
        }
        // Outward normals: the ends face −X and +X.
        func flip(_ t: Int) { indices.swapAt(t * 3 + 1, t * 3 + 2) }
        func normalX(_ t: Int, _ mesh: STLMesh) -> Double { STLFaceClusterer.triangleNormal(mesh: mesh, triangle: t).0 }
        let box = STLBoundingBox(minX: 0, maxX: 100, minY: -12, maxY: 12, minZ: -12, maxZ: 12)
        let first = STLMesh(boundingBox: box, vertices: v, indices: indices)
        for t in rims[0] where normalX(t, first) > 0 { flip(t) }
        for t in rims[1] where normalX(t, first) < 0 { flip(t) }
        return (STLMesh(boundingBox: box, vertices: v, indices: indices), rims)
    }

    private func openings(_ mesh: STLMesh, _ faces: [[Int]], velocity: Double = 5, pressure: Double = 100) throws -> [CFDOpeningPatch] {
        [CFDOpeningPatch(name: "In", role: .inlet, region: try XCTUnwrap(STLFaceClusterer.region(from: mesh, triangleIndices: faces[0])), value: velocity),
         CFDOpeningPatch(name: "Out", role: .outlet, region: try XCTUnwrap(STLFaceClusterer.region(from: mesh, triangleIndices: faces[1])), value: pressure)]
    }

    private func build(_ mesh: STLMesh, _ openings: [CFDOpeningPatch], _ kind: CFDInternalGeometryKind) throws -> CFDInternalFlowBuilder.Output {
        try CFDInternalFlowBuilder.build(triangles: CFDInternalFlowBuilder.triangles(of: mesh), openings: openings, geometry: kind, density: 1.2)
    }

    func testOpenPipeEndsAreCappedAndTheMeshPointLiesInside() throws {
        let (mesh, rims) = pipe()
        let output = try build(mesh, openings(mesh, rims), .hollowPart)
        let polygon = 0.5 * 32 * 100 * sin(2 * Double.pi / 32)
        for opening in output.record.openings {
            XCTAssertEqual(opening.areaSquareMillimetres, polygon, accuracy: 0.01)
            XCTAssertEqual(opening.hydraulicDiameter, 20, accuracy: 0.2)
        }
        XCTAssertEqual(output.record.openings[0].inward.x, 1, accuracy: 1e-6)
        XCTAssertEqual(output.record.openings[1].inward.x, -1, accuracy: 1e-6)
        XCTAssertEqual(output.walls.count, mesh.triangleCount, "The rim stays wall")
        let p = output.record.insidePoint
        XCTAssertTrue(p.x > 0 && p.x < 100 && hypot(p.y, p.z) < 9.5, "\(p)")
        XCTAssertTrue(output.record.allOpeningsConnected)
        XCTAssertFalse(output.record.openings[0].seeds.isEmpty)
        XCTAssertTrue(output.record.openings[0].seeds.allSatisfy { hypot($0.y, $0.z) < 10 })
    }

    func testFlowVolumeUsesThePickedFaceItself() throws {
        let mesh = GenerativeTestBox.mesh(size: [100, 20, 10])
        let faces = [-1.0, 1.0].map { sign in
            (0..<mesh.triangleCount).filter { STLFaceClusterer.triangleNormal(mesh: mesh, triangle: $0).0 * sign > 0.9 }
        }
        let output = try build(mesh, openings(mesh, faces), .fluidVolume)
        XCTAssertEqual(output.record.openings[0].areaSquareMillimetres, 200, accuracy: 0.01)
        XCTAssertEqual(output.record.openings[0].hydraulicDiameter, 4 * 200 / 60.0, accuracy: 0.01)
        XCTAssertEqual(output.walls.count + faces[0].count + faces[1].count, mesh.triangleCount)
        XCTAssertTrue(output.record.allOpeningsConnected)
    }

    func testLeaksMissingAndRepeatedOpeningsAreRejected() throws {
        let holed = pipe(leak: true)
        XCTAssertThrowsError(try build(holed.mesh, openings(holed.mesh, holed.rims), .hollowPart)) {
            XCTAssertEqual($0 as? CFDInternalFlowError, .leak)
        }
        let (mesh, rims) = pipe()
        let good = try openings(mesh, rims)
        XCTAssertThrowsError(try build(mesh, [good[0]], .hollowPart)) { XCTAssertEqual($0 as? CFDInternalFlowError, .missingOutlet) }
        XCTAssertThrowsError(try build(mesh, openings(mesh, [rims[0], rims[0]]), .hollowPart)) {
            XCTAssertEqual($0 as? CFDInternalFlowError, .overlappingOpenings("In", "Out"))
        }
        // Another geometry under the same triangle numbers.
        var stale = good
        stale[0].region?.area *= 2
        XCTAssertThrowsError(try build(mesh, stale, .hollowPart)) { XCTAssertEqual($0 as? CFDInternalFlowError, .staleSelection("In")) }
    }

    func testCaseCarriesOpeningsInMeshFieldsAndMonitors() throws {
        let (mesh, rims) = pipe()
        let stl = folder.appendingPathComponent("pipe.stl")
        try STLMeshPrep.writeBinarySTL(mesh: mesh, to: stl)
        var settings = CFDAnalysisSettings.standard
        settings.caseKind = .internalFlow
        settings.cellSizeMillimetres = 2.5
        settings.groundMode = .movingGround
        settings.openings = try openings(mesh, rims)
        let domain = CFDInternalFlowBuilder.backgroundBox(mesh.boundingBox, cellSize: 2.5)
        let url = try CaseBuilder().createCase(caseName: "duct", macOpenFOAMPath: folder.path, stlPath: stl.path,
                                               settings: settings.asSimulationSettings(), domain: domain, boundingBox: mesh.boundingBox)
        func text(_ path: String) throws -> String { try String(contentsOf: url.appendingPathComponent(path), encoding: .utf8) }

        let surface = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: url.path + "/constant/triSurface").first { $0.hasSuffix(".stl") })
        let solids = try text("constant/triSurface/\(surface)").split(separator: "\n").filter { $0.hasPrefix("solid ") }
        XCTAssertEqual(solids, ["solid vehicle", "solid opening1", "solid opening2"])

        let snappy = try text("system/snappyHexMeshDict")
        XCTAssertTrue(snappy.contains("opening1 { level (2 2); patchInfo { type patch; } }"))
        let record = try XCTUnwrap(CFDInternalFlowCaseRecord.load(caseURL: url))
        let x = OpenFOAMNumberFormatting.formatOpenFOAMNumber(record.insidePoint.x / 1000)
        XCTAssertTrue(snappy.contains("locationInMesh (\(x) "), "mesh point inside the duct")

        let u = try text("0/U"), p = try text("0/p"), k = try text("0/k")
        XCTAssertTrue(u.contains("opening1 { type surfaceNormalFixedValue; refValue uniform -5; }"), u)
        XCTAssertTrue(u.contains("opening2 { type pressureInletOutletVelocity;"))
        XCTAssertFalse(u.contains("movingWallVelocity"))
        let kinematic = OpenFOAMNumberFormatting.formatOpenFOAMNumber(100 / settings.fluidDensity)
        XCTAssertTrue(p.contains("opening2 { type fixedValue; value uniform \(kinematic); }"), p)
        XCTAssertTrue(k.contains("vehicle { type kqRWallFunction;"))
        XCTAssertTrue(try text("system/controlDict").contains("opening2_flow"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.appendingPathComponent(CaseBuilder.stepSourceFileName).path))

        // The mesh step rewrites snappyHexMeshDict; the openings must survive.
        try CaseBuilder().refreshSnappyHexMeshDict(casePath: url.path, settings: settings.asSimulationSettings(), domain: domain)
        XCTAssertEqual(try text("system/snappyHexMeshDict"), snappy)

        // Results: 10 Pa·m³/kg at the inlet, all flow leaves through the outlet.
        let area = record.openings[0].areaSquareMetres
        for (name, value) in [("opening1_p", 100.0), ("opening1_flow", -5 * area), ("opening2_p", 80), ("opening2_flow", 5 * area)] {
            let output = url.appendingPathComponent("postProcessing/\(name)/0")
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
            try "# Region type : patch\n# Time\tvalue\n1\t7\n2\t\(value)\n".write(to: output.appendingPathComponent("surfaceFieldValue.dat"), atomically: true, encoding: .utf8)
        }
        let result = try XCTUnwrap(CFDInternalFlowResult.read(casePath: url.path))
        XCTAssertEqual(result.totalPressureLoss, 20 * settings.fluidDensity, accuracy: 1e-6)
        XCTAssertEqual(result.lossCoefficient, 20 / (0.5 * 25), accuracy: 1e-6)
        XCTAssertEqual(result.massImbalance, 0, accuracy: 1e-9)
        XCTAssertEqual(CFDInternalFlowWriter.outputDirectories(caseURL: url).count, 4)
    }

    func testUnequalAreasCountDynamicPressure() throws {
        func opening(_ patch: String, _ role: CFDOpeningRole, _ area: Double) -> CFDInternalFlowCaseRecord.Opening {
            .init(patch: patch, name: patch, role: role, value: 0, areaSquareMillimetres: area, perimeterMillimetres: 1, centre: .zero, inward: SIMD3(1, 0, 0), seeds: [])
        }
        let record = CFDInternalFlowCaseRecord(openings: [opening("a", .inlet, 1e6), opening("b", .outlet, 2e6)], insidePoint: .zero, density: 1, allOpeningsConnected: true)
        // Lossless diffuser: 4 → 2 m/s, static pressure rises by ½(16 − 4) = 6.
        let result = try XCTUnwrap(CFDInternalFlowResult.evaluate(record: record, values: ["a": (0, -4), "b": (6, 4)]))
        XCTAssertEqual(result.totalPressureLoss, 0, accuracy: 1e-12)
        XCTAssertEqual(result.staticPressureLoss, -6, accuracy: 1e-12)
    }

    func testSettingsKeepTheOpenings() throws {
        let (mesh, rims) = pipe(segments: 8)
        var settings = CFDAnalysisSettings.standard
        settings.caseKind = .internalFlow
        settings.internalGeometry = .fluidVolume
        settings.openings = try openings(mesh, rims)
        let copy = try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(copy.caseKind, .internalFlow)
        XCTAssertEqual(copy.internalGeometry, .fluidVolume)
        XCTAssertEqual(copy.openings, settings.openings)
        settings.caseKind = .externalFlow
        XCTAssertFalse(settings.asSimulationSettings().isInternalFlow)
    }
}
