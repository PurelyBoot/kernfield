//
//  WatertightGeometryTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class WatertightGeometryTests: XCTestCase {
    /// A cube with its top face removed: one 4-edge hole, closed with a fan
    /// that is oriented like the rest (positive volume, watertight).
    func testOpenBoxIsClosed() {
        var box = TutorialSample.box(size: SIMD3(10, 10, 10))
        box.removeAll { tri in [tri.0, tri.1, tri.2].allSatisfy { $0.z == 10 } }
        XCTAssertEqual(STLIntegrity.check(box).openEdges, 4)
        let filled = STLIntegrity.fillingHoles(box)
        XCTAssertEqual(filled.filledHoles, 1)
        XCTAssertEqual(filled.largestHoleEdges, 4)
        XCTAssertTrue(filled.report.isWatertight)
        XCTAssertEqual(TutorialSample.signedVolume(filled.triangles), 1000, accuracy: 1e-6)
        XCTAssertEqual(filled.filledAreaFraction, 100.0 / 500.0, accuracy: 1e-9)
    }

    func testClosedBodyIsLeftAlone() {
        let filled = STLIntegrity.fillingHoles(TutorialSample.box(size: SIMD3(1, 2, 3)))
        XCTAssertEqual(filled.filledHoles, 0)
        XCTAssertEqual(filled.addedTriangles, 0)
    }

    /// Two boxes sharing a face (like chassis parts touching) give
    /// non-manifold edges when tessellated separately; fused in OpenCASCADE
    /// they form one closed body of the same volume.
    func testTouchingSTEPBodiesAreFusedExactly() throws {
        guard FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/gmsh")
                || FileManager.default.isExecutableFile(atPath: "/usr/local/bin/gmsh") else {
            throw XCTSkip("gmsh not installed")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kf-fuse-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let step = folder.appendingPathComponent("two.step")
        let geo = folder.appendingPathComponent("make.geo")
        try """
        SetFactory("OpenCASCADE");
        Box(1) = {0, 0, 0, 20, 10, 10};
        Box(2) = {20, 0, 0, 10, 10, 10};
        Save "\(step.path)";
        """.write(to: geo, atomically: true, encoding: .utf8)
        let gmsh = FileManager.default.isExecutableFile(atPath: "/opt/homebrew/bin/gmsh") ? "/opt/homebrew/bin/gmsh" : "/usr/local/bin/gmsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: gmsh)
        process.arguments = [geo.path, "-0"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertTrue(FileManager.default.fileExists(atPath: step.path))

        // The separately tessellated work mesh: two boxes with a shared face.
        let work = TutorialSample.box(size: SIMD3(20, 10, 10))
            + TutorialSample.box(size: SIMD3(10, 10, 10)).map { ($0.0 + SIMD3(20, 0, 0), $0.1 + SIMD3(20, 0, 0), $0.2 + SIMD3(20, 0, 0)) }
        XCTAssertFalse(STLIntegrity.check(work).isWatertight)

        let fused = try XCTUnwrap(CaseBuilder.fusedTessellation(of: step, matching: work))
        XCTAssertEqual(fused.volumesBefore, 2)
        XCTAssertEqual(fused.volumesAfter, 1)
        XCTAssertTrue(STLIntegrity.check(fused.triangles).isWatertight)
        XCTAssertEqual(TutorialSample.signedVolume(fused.triangles), 3000, accuracy: 1)
    }

    /// Optional check on a real STEP (TEST_RUNNER_KERNFIELD_FUSE_STEP + _STL).
    func testRealSTEPIfProvided() throws {
        let env = ProcessInfo.processInfo.environment
        guard let stepPath = env["KERNFIELD_FUSE_STEP"], let stlPath = env["KERNFIELD_FUSE_STL"] else {
            throw XCTSkip("no real STEP configured")
        }
        let work = try STLIntegrity.readASCII(URL(fileURLWithPath: stlPath))
        let before = STLIntegrity.check(work)
        let fused = try XCTUnwrap(CaseBuilder.fusedTessellation(of: URL(fileURLWithPath: stepPath), matching: work))
        let after = STLIntegrity.check(fused.triangles)
        let line = "KERNFIELD_FUSE_RESULT before open=\(before.openEdges) nonmanifold=\(before.nonManifoldEdges) after open=\(after.openEdges) nonmanifold=\(after.nonManifoldEdges) volumes \(fused.volumesBefore)->\(fused.volumesAfter) triangles \(fused.triangles.count) volume \(TutorialSample.signedVolume(fused.triangles)) workVolume \(TutorialSample.signedVolume(work))"
        if let report = env["KERNFIELD_FUSE_REPORT"] { try? line.write(toFile: report, atomically: true, encoding: .utf8) }
        print("KERNFIELD_FUSE_RESULT before open=\(before.openEdges) nonmanifold=\(before.nonManifoldEdges) after open=\(after.openEdges) nonmanifold=\(after.nonManifoldEdges) volumes \(fused.volumesBefore)->\(fused.volumesAfter) triangles \(fused.triangles.count)")
        XCTAssertLessThan(after.openEdges + after.nonManifoldEdges, before.openEdges + before.nonManifoldEdges)
    }
}

final class GroundContactTests: XCTestCase {
    func testFloorIsRaisedIntoABodyRestingOnIt() throws {
        let domain = ComputationalDomain(minX: -100, maxX: 300, minY: -50, maxY: 50, minZ: 0, maxZ: 240)
        let contact = try XCTUnwrap(CaseBuilder.groundContactDomain(domain, bodyMinZ: 0, bodyHeight: 48, cellSize: 10))
        XCTAssertEqual(contact.depth, 0.625, accuracy: 1e-12)
        XCTAssertEqual(contact.domain.minZ, 0.625, accuracy: 1e-12)
        // Capped at 2 % of the height for small bodies.
        XCTAssertEqual(CaseBuilder.groundContactDomain(domain, bodyMinZ: 0, bodyHeight: 10, cellSize: 10)?.depth ?? 0, 0.2, accuracy: 1e-12)
        // A body above the floor is left alone.
        XCTAssertNil(CaseBuilder.groundContactDomain(domain, bodyMinZ: 5, bodyHeight: 48, cellSize: 10))
    }
}
