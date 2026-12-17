//
//  CFDSymmetryBoundariesTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class CFDSymmetryBoundariesTests: XCTestCase {
    private let car = STLBoundingBox(minX: 0, maxX: 4000, minY: -900, maxY: 900, minZ: 0, maxZ: 1400)

    private func temporaryRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kf-symb-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func createCase(_ settings: CFDAnalysisSettings, root: URL) throws -> URL {
        let stl = root.appendingPathComponent("body.stl")
        try CFDSymmetryAndRichardsonTests.boxSTL(car).write(to: stl, atomically: true, encoding: .utf8)
        var domain = DomainCalculator.calculate(for: car, flowDirection: .plusX, groundMode: settings.groundMode)
        if settings.appliesSymmetryPlane {
            domain = CFDSymmetryPlane.halfDomain(domain, body: car, flowDirection: .plusX)
        }
        return try CaseBuilder().createCase(caseName: "sym", macOpenFOAMPath: root.path, stlPath: stl.path,
                                            settings: settings.asSimulationSettings(), domain: domain, boundingBox: car)
    }

    private func entry(_ patch: String, in text: String) throws -> Substring {
        let range = try XCTUnwrap(text.range(of: "\(patch)\n") ?? text.range(of: "\(patch) "), patch)
        let rest = text[range.lowerBound...]
        return rest[..<(rest.firstIndex(of: "}") ?? rest.endIndex)]
    }

    // MARK: Selection

    func testSymmetryFacesExcludeInletOutletAndGround() {
        var settings = CFDAnalysisSettings.standard
        settings.flowDirection = .plusX
        settings.groundMode = .fixedGround
        for name in ["xmin", "xmax", "zmin", "ymax", "zmax"] {
            settings.sideBoundaries[name] = CFDSideBoundary(kind: .symmetry)
        }
        XCTAssertEqual(settings.symmetryPatchNames, ["ymax", "zmax"])
        settings.usesSymmetryPlane = true
        XCTAssertEqual(settings.symmetryPatchNames, ["ymin", "ymax", "zmax"])
        settings.caseKind = .boxChannel
        XCTAssertEqual(settings.symmetryPatchNames, [])
    }

    func testSelectedFarFieldSymmetryIsWrittenToMeshAndEveryField() throws {
        var settings = CFDAnalysisSettings.standard
        settings.groundMode = .freeFlow
        settings.sideBoundaries["ymax"] = CFDSideBoundary(kind: .symmetry)
        settings.sideBoundaries["zmax"] = CFDSideBoundary(kind: .symmetry)
        let caseURL = try createCase(settings, root: try temporaryRoot())
        func read(_ path: String) throws -> String {
            try String(contentsOf: caseURL.appendingPathComponent(path), encoding: .utf8)
        }
        let blockMesh = try read("system/blockMeshDict")
        XCTAssertEqual(CFDSymmetryBoundarySync.symmetryPatches(inBlockMeshDict: blockMesh), ["ymax", "zmax"])
        // Far-field symmetry is no half model: forces keep the full reference area.
        XCTAssertNil(CFDSymmetryPlane.patch(inBlockMeshDict: blockMesh))
        XCTAssertEqual(CFDSymmetryPlane.referenceAreaFactor(ofCaseAt: caseURL), 1)
        for field in ["0/U", "0/p", "0/k", "0/omega", "0/nut"] {
            let text = try read(field)
            for patch in ["ymax", "zmax"] {
                XCTAssertTrue(try entry(patch, in: text).contains("symmetryPlane"), "\(field) \(patch)")
            }
            XCTAssertFalse(try entry("ymin", in: text).contains("symmetryPlane"), field)
        }
    }

    func testHalfModelIsMarkedApartFromFarFieldSymmetry() throws {
        var settings = CFDAnalysisSettings.standard
        settings.usesSymmetryPlane = true
        settings.sideBoundaries["ymax"] = CFDSideBoundary(kind: .symmetry)
        let caseURL = try createCase(settings, root: try temporaryRoot())
        let blockMesh = try String(contentsOf: caseURL.appendingPathComponent("system/blockMeshDict"), encoding: .utf8)
        XCTAssertEqual(CFDSymmetryPlane.patch(inBlockMeshDict: blockMesh), "ymin")
        XCTAssertEqual(Set(CFDSymmetryBoundarySync.symmetryPatches(inBlockMeshDict: blockMesh)), ["ymin", "ymax"])
        XCTAssertEqual(CFDSymmetryPlane.referenceAreaFactor(ofCaseAt: caseURL), 0.5)
    }

    func testGradedTopologiesWriteSymmetryPlaneType() throws {
        var settings = CFDAnalysisSettings.standard
        settings.groundMode = .freeFlow
        settings.sideBoundaries["ymax"] = CFDSideBoundary(kind: .symmetry)
        let wing = STLBoundingBox(minX: 0, maxX: 1000, minY: -2000, maxY: 2000, minZ: -60, maxZ: 60)
        let domain = DomainCalculator.calculate(for: wing, flowDirection: .plusX, groundMode: .freeFlow)
        for topology in [CFDMeshTopology.hGrid, .cGrid] {
            settings.meshTopology = topology
            let text = CaseBuilder().blockMeshDictText(for: settings.asSimulationSettings(), domain: domain, boundingBox: wing)
            XCTAssertEqual(CFDSymmetryBoundarySync.symmetryPatches(inBlockMeshDict: text), ["ymax"], topology.rawValue)
            XCTAssertFalse(text.contains("symmetry:"), topology.rawValue)
        }
    }

    // MARK: Planarity

    func testDomainFacesArePlanarAndTheCGridInletIsNot() throws {
        let wing = STLBoundingBox(minX: 0, maxX: 1000, minY: -2000, maxY: 2000, minZ: -60, maxZ: 60)
        let domain = DomainCalculator.calculate(for: wing, flowDirection: .plusX, groundMode: .freeFlow)
        for topology in CFDMeshTopology.allCases {
            let layout = try CFDMeshTopologyBuilder.build(.init(
                topology: topology, domain: domain, body: wing, flowDirection: .plusX,
                groundMode: .freeFlow, cellSize: 100))
            for patch in ["ymin", "ymax", "zmin", "zmax"] {
                let result = try XCTUnwrap(layout.planarity(ofPatch: patch), "\(topology) \(patch)")
                XCTAssertTrue(result.isPlanar, "\(topology) \(patch): \(result.maximumDeviation)")
            }
            let inlet = try XCTUnwrap(layout.planarity(ofPatch: "xmin"))
            XCTAssertEqual(inlet.isPlanar, topology != .cGrid, "\(topology) inlet")
        }
        let ymax = try XCTUnwrap(CFDMeshTopologyBuilder.build(.init(
            topology: .cartesian, domain: domain, body: wing, flowDirection: .plusX,
            groundMode: .freeFlow, cellSize: 100)).planarity(ofPatch: "ymax"))
        XCTAssertEqual(abs(ymax.normal.y), 1, accuracy: 1e-12)
    }

    func testWarpedFaceIsNotPlanar() {
        let points = [SIMD3<Double>(0, 0, 0), SIMD3(100, 0, 0), SIMD3(100, 100, 1), SIMD3(0, 100, 0)]
        let warped = CFDPatchPlanarity.evaluate(patch: "test", points: points, faces: [[0, 1, 2, 3]])
        XCTAssertFalse(warped.isPlanar)
        XCTAssertEqual(warped.maximumDeviation, 0.25, accuracy: 0.05)
        XCTAssertTrue(warped.message.contains("not planar"))
        let flat = CFDPatchPlanarity.evaluate(patch: "test", points: points.map { SIMD3($0.x, $0.y, 0) }, faces: [[0, 1, 2, 3]])
        XCTAssertTrue(flat.isPlanar)
        XCTAssertFalse(CFDPatchPlanarity.evaluate(patch: "empty", points: [], faces: []).isPlanar)
    }

    // MARK: Sync after meshing

    private let boundaryFile = """
    FoamFile
    {
        version     2.0;
        format      binary;
        class       polyBoundaryMesh;
        location    "constant/polyMesh";
        object      boundary;
    }

    3
    (
        ymax
        {
            type            patch;
            nFaces          120;
            startFace       5000;
        }
        zmax
        {
            type            symmetryPlane;
            inGroups        List<word> 1(symmetryPlane);
            nFaces          80;
            startFace       5120;
        }
        vehicle
        {
            type            wall;
            inGroups        List<word> 1(wall);
            nFaces          900;
            startFace       5200;
        }
    )
    """

    func testBoundaryTypesAreSetBackToSymmetryPlane() {
        let result = CFDSymmetryBoundarySync.syncBoundary(boundaryFile, patches: ["ymax", "zmax", "ymin"])
        XCTAssertEqual(result.corrected, ["ymax"])
        XCTAssertEqual(result.missing, ["ymin"])
        let ymax = result.text[result.text.range(of: "ymax")!.lowerBound...].prefix(200)
        XCTAssertTrue(ymax.contains("type            symmetryPlane;"))
        XCTAssertTrue(ymax.contains("inGroups        List<word> 1(symmetryPlane);"))
        XCTAssertTrue(ymax.contains("nFaces          120;"))
        XCTAssertTrue(ymax.contains("startFace       5000;"))
        XCTAssertFalse(ymax.contains("type            patch;"))
        XCTAssertTrue(result.text.contains("type            wall;"))
        // Idempotent.
        XCTAssertEqual(CFDSymmetryBoundarySync.syncBoundary(result.text, patches: ["ymax", "zmax"]).text, result.text)
    }

    func testFieldEntriesAreCorrectedOrAdded() {
        let field = """
        FoamFile { version 2.0; format ascii; class volVectorField; object U; }
        dimensions [0 1 -1 0 0 0 0];
        internalField uniform (0 0 0);
        boundaryField
        {
            ymax
            {
                type            slip;
            }
            "vehicle.*"
            {
                type            noSlip;
            }
        }
        """
        let result = CFDSymmetryBoundarySync.syncField(field, patches: ["ymax", "zmax"])
        XCTAssertEqual(result.corrected, ["ymax", "zmax"])
        XCTAssertFalse(result.text.contains("slip;\n") && result.text.contains("type            slip;"))
        XCTAssertTrue(result.text.contains("type            noSlip;"))
        let zmax = result.text[result.text.range(of: "zmax")!.lowerBound...].prefix(60)
        XCTAssertTrue(zmax.contains("symmetryPlane"))
        XCTAssertEqual(CFDSymmetryBoundarySync.syncField(result.text, patches: ["ymax", "zmax"]).corrected, [])
    }

    func testCaseSyncRepairsMeshAndFieldsAfterMeshing() throws {
        var settings = CFDAnalysisSettings.standard
        settings.groundMode = .freeFlow
        settings.sideBoundaries["ymax"] = CFDSideBoundary(kind: .symmetry)
        let caseURL = try createCase(settings, root: try temporaryRoot())
        let polyMesh = caseURL.appendingPathComponent("constant/polyMesh")
        try FileManager.default.createDirectory(at: polyMesh, withIntermediateDirectories: true)
        try boundaryFile.write(to: polyMesh.appendingPathComponent("boundary"), atomically: true, encoding: .utf8)
        // A tool rewrote one field entry.
        let uURL = caseURL.appendingPathComponent("0/U")
        let u = try String(contentsOf: uURL, encoding: .utf8)
        let broken = u.replacingOccurrences(of: "type            symmetryPlane;", with: "type            slip;")
        XCTAssertNotEqual(broken, u)
        try broken.write(to: uURL, atomically: true, encoding: .utf8)
        // A binary field (written by potentialFoam) is left alone.
        try Data([70, 0, 1, 2]).write(to: caseURL.appendingPathComponent("0/phi"))

        let report = try CFDSymmetryBoundarySync.sync(caseURL: caseURL)
        XCTAssertEqual(report.patches, ["ymax"])
        XCTAssertEqual(report.correctedBoundary, ["ymax"])
        XCTAssertEqual(report.correctedFields, ["0/U: ymax"])
        XCTAssertEqual(report.missingPatches, [])
        XCTAssertNotNil(report.summary)
        XCTAssertTrue(try String(contentsOf: uURL, encoding: .utf8).contains("symmetryPlane"))
        XCTAssertEqual(try Data(contentsOf: caseURL.appendingPathComponent("0/phi")), Data([70, 0, 1, 2]))
        let second = try CFDSymmetryBoundarySync.sync(caseURL: caseURL)
        XCTAssertEqual(second.correctedBoundary + second.correctedFields, [])
    }

    func testCaseWithoutSymmetryIsNotTouched() throws {
        var settings = CFDAnalysisSettings.standard
        settings.groundMode = .freeFlow
        let caseURL = try createCase(settings, root: try temporaryRoot())
        let report = try CFDSymmetryBoundarySync.sync(caseURL: caseURL)
        XCTAssertEqual(report.patches, [])
        XCTAssertNil(report.summary)
    }

    func testNonPlanarErrorGetsAHint() {
        let log = """
        --> FOAM FATAL ERROR:
        Symmetry plane 'ymin' is not planar.
        At local face at (1 2 3) the normal (0 0.9 0.1) differs from the average normal (0 1 0) by 0.1
        """
        XCTAssertNotNil(CFDSymmetryBoundarySync.nonPlanarHint(in: log))
        XCTAssertTrue(OpenFOAMMeshPipeline.compactFailureOutput(log).hasPrefix("OpenFOAM: Symmetry plane 'ymin' is not planar."))
        XCTAssertNil(CFDSymmetryBoundarySync.nonPlanarHint(in: "End"))
    }

    // MARK: Box channel

    func testBoxChannelFaceCanBeASymmetryPlane() {
        var box = CFDBoxChannelSettings()
        box.setBoundary(CFDBoxFaceBoundary(kind: .symmetry), for: [CFDBoxFace.yMax])
        XCTAssertTrue(CFDBoxChannelCase.blockMeshDict(box).contains("yMax { type symmetryPlane;"))
        XCTAssertTrue(CFDBoxChannelCase.fieldFile(box, velocity: true).contains("yMax { type symmetryPlane; }"))
        XCTAssertTrue(CFDBoxChannelCase.fieldFile(box, velocity: false).contains("yMax { type symmetryPlane; }"))
        XCTAssertEqual(CFDBoxBoundaryKind.symmetry.allowedPressureConditions, [])
    }
}
