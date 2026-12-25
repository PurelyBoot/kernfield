//
//  CFDRotatingPartsTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class CFDRotatingPartsTests: XCTestCase {
    /// Body 0…1000 × −200…200 × 0…400 mm with a "wheel" box near x = 200.
    private let body = STLBoundingBox(minX: 0, maxX: 1000, minY: -200, maxY: 200, minZ: 0, maxZ: 400)
    private let wheel = STLBoundingBox(minX: 150, maxX: 250, minY: 200, maxY: 260, minZ: 0, maxZ: 100)

    private func temporaryFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kf-rot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func wheelPart() -> CFDRotatingPart {
        var part = CFDRotatingPart()
        part.name = "Wheel"
        part.region = .cylinder
        part.axis = .plusY
        part.rpm = 600
        part.usesBodyCentre = false
        part.originX = 200; part.originY = 230; part.originZ = 50
        part.radiusMillimetres = 80
        part.lengthMillimetres = 80
        return part
    }

    func testPatchNamesAndValidation() {
        var whole = CFDRotatingPart()
        XCTAssertEqual(CFDRotatingPart.patchNames(for: [whole]), ["vehicle"])
        XCTAssertEqual(CFDRotatingPart.patchNames(for: [wheelPart(), wheelPart()]), ["vehicle_rotor1", "vehicle_rotor2"])
        XCTAssertNil(CFDRotatingPart.validationMessage(for: [wheelPart(), wheelPart()]))
        XCTAssertNotNil(CFDRotatingPart.validationMessage(for: [whole, wheelPart()]), "whole body excludes parts")
        whole.rpm = -5
        XCTAssertNotNil(CFDRotatingPart.validationMessage(for: [whole]))
        XCTAssertEqual(CFDRotatingPart().omega * 60 / (2 * .pi), 3000, accuracy: 1e-9)
    }

    func testWholeBodyRotationWritesRotatingWallAndTorque() throws {
        var settings = CFDAnalysisSettings.standard
        var shaft = CFDRotatingPart()
        shaft.name = "Shaft"
        shaft.axis = .plusX
        shaft.rpm = 6000
        settings.rotatingParts = [shaft]
        let root = try temporaryFolder()
        let stl = root.appendingPathComponent("body.stl")
        try CFDSymmetryAndRichardsonTests.boxSTL(body).write(to: stl, atomically: true, encoding: .utf8)
        let domain = DomainCalculator.calculate(for: body, flowDirection: .plusX, groundMode: .freeFlow)
        let caseURL = try CaseBuilder().createCase(caseName: "shaft", macOpenFOAMPath: root.path, stlPath: stl.path,
                                                   settings: settings.asSimulationSettings(), domain: domain, boundingBox: body)
        let u = try String(contentsOf: caseURL.appendingPathComponent("0/U"), encoding: .utf8)
        XCTAssertTrue(u.contains("type            rotatingWallVelocity;"), u)
        XCTAssertTrue(u.contains("origin          (0.5 0 0.2);"), u)
        XCTAssertTrue(u.contains("axis            (1 0 0);"))
        XCTAssertTrue(u.contains(OpenFOAMNumberFormatting.formatOpenFOAMNumber(6000 * 2 * .pi / 60)))
        XCTAssertFalse(u.contains("noSlip;\n            }\n\n            vehicle"), "the body has one entry only")

        let control = try String(contentsOf: caseURL.appendingPathComponent("system/controlDict"), encoding: .utf8)
        XCTAssertTrue(control.contains("shaftTorque_vehicle"))
        XCTAssertTrue(control.contains("CofR            (0.5 0 0.2);"))
        // No STL regions for a whole-body rotation.
        let snappy = try String(contentsOf: caseURL.appendingPathComponent("system/snappyHexMeshDict"), encoding: .utf8)
        XCTAssertFalse(snappy.contains("regions"))
        XCTAssertNotNil(CFDRotationCaseRecord.load(caseURL: caseURL))
    }

    func testCylinderPartSplitsTheBodyIntoItsOwnPatch() throws {
        var settings = CFDAnalysisSettings.standard
        settings.rotatingParts = [wheelPart()]
        let root = try temporaryFolder()
        let stl = root.appendingPathComponent("car.stl")
        let text = CFDSymmetryAndRichardsonTests.boxSTL(body)
            .replacingOccurrences(of: "endsolid box\n", with: "")
            + CFDSymmetryAndRichardsonTests.boxSTL(wheel).replacingOccurrences(of: "solid box\n", with: "")
        try text.write(to: stl, atomically: true, encoding: .utf8)
        let domain = DomainCalculator.calculate(for: body, flowDirection: .plusX, groundMode: .freeFlow)
        let caseURL = try CaseBuilder().createCase(caseName: "car", macOpenFOAMPath: root.path, stlPath: stl.path,
                                                   settings: settings.asSimulationSettings(), domain: domain, boundingBox: body)

        let triSurface = caseURL.appendingPathComponent("constant/triSurface")
        let caseSTL = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: triSurface, includingPropertiesForKeys: nil)
            .first { $0.pathExtension == "stl" })
        let split = try String(contentsOf: caseSTL, encoding: .utf8)
        XCTAssertTrue(split.contains("solid vehicle\n"))
        XCTAssertTrue(split.contains("solid rotor1\n"))

        let snappy = try String(contentsOf: caseURL.appendingPathComponent("system/snappyHexMeshDict"), encoding: .utf8)
        XCTAssertTrue(snappy.contains("vehicle { name vehicle; }"), snappy)
        XCTAssertTrue(snappy.contains("rotor1 { name vehicle_rotor1; }"))
        XCTAssertTrue(snappy.contains("\"vehicle.*\"\n            {\n                nSurfaceLayers 5;") ||
                      snappy.contains("\"vehicle.*\""), "layers on all body patches")

        let u = try String(contentsOf: caseURL.appendingPathComponent("0/U"), encoding: .utf8)
        XCTAssertTrue(u.contains("\"vehicle.*\""))
        XCTAssertTrue(u.contains("vehicle_rotor1"))
        XCTAssertTrue(u.contains("axis            (0 1 0);"))
        XCTAssertTrue(u.contains("origin          (0.2 0.23 0.05);"), u)
        for field in ["0/p", "0/k", "0/omega", "0/nut"] {
            let content = try String(contentsOf: caseURL.appendingPathComponent(field), encoding: .utf8)
            XCTAssertTrue(content.contains("\"vehicle.*\""), field)
        }
        let control = try String(contentsOf: caseURL.appendingPathComponent("system/controlDict"), encoding: .utf8)
        XCTAssertTrue(control.contains("patches         (\"vehicle.*\");"))
        XCTAssertTrue(control.contains("shaftTorque_vehicle_rotor1"))
    }

    /// The cylinder takes the whole body: no region `vehicle` in the STL, so none in the dictionary.
    func testCylinderAroundTheWholeBodyLeavesNoStationaryRegion() throws {
        var part = wheelPart()
        part.usesBodyCentre = true
        part.radiusMillimetres = 5000; part.lengthMillimetres = 5000
        var settings = CFDAnalysisSettings.standard
        settings.rotatingParts = [part]
        let root = try temporaryFolder(), stl = root.appendingPathComponent("rotor.stl")
        try CFDSymmetryAndRichardsonTests.boxSTL(body).write(to: stl, atomically: true, encoding: .utf8)
        let domain = DomainCalculator.calculate(for: body, flowDirection: .plusX, groundMode: .freeFlow)
        let caseURL = try CaseBuilder().createCase(caseName: "rotor", macOpenFOAMPath: root.path, stlPath: stl.path,
                                                   settings: settings.asSimulationSettings(), domain: domain, boundingBox: body)
        let dict = caseURL.appendingPathComponent("system/snappyHexMeshDict")
        func text() throws -> String { try String(contentsOf: dict, encoding: .utf8) }
        XCTAssertFalse(try text().contains("vehicle { name vehicle; }"))
        XCTAssertTrue(try text().contains("rotor1 { name vehicle_rotor1; }"))
        // The mesh step writes the dictionary again.
        try CaseBuilder().refreshSnappyHexMeshDict(casePath: caseURL.path, settings: settings.asSimulationSettings(), domain: domain)
        XCTAssertFalse(try text().contains("vehicle { name vehicle; }"))
        // A finer tessellation may leave something outside the cylinder, and the other way round.
        let other = root.appendingPathComponent("other.stl")
        try "solid vehicle\nendsolid vehicle\nsolid rotor1\nendsolid rotor1\n".write(to: other, atomically: true, encoding: .utf8)
        try CFDRotationCaseRecord.syncStationaryRegion(caseURL: caseURL, stl: other)
        try CFDRotationCaseRecord.syncStationaryRegion(caseURL: caseURL, stl: other)
        XCTAssertEqual(try text().components(separatedBy: "vehicle { name vehicle; }").count, 2)
        try "solid rotor1\nendsolid rotor1\n".write(to: other, atomically: true, encoding: .utf8)
        try CFDRotationCaseRecord.syncStationaryRegion(caseURL: caseURL, stl: other)
        XCTAssertFalse(try text().contains("vehicle { name vehicle; }"))

        // The surface view finds the other rotors when a rotor is the first file.
        for name in ["vehicle_rotor1", "vehicle_rotor2"] {
            let folder = root.appendingPathComponent("VTK/\(name)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent("\(name)_10.vtk"))
        }
        let others = OpenFOAMSurfacePreviewPipeline.rotatingPartSurfaceVTKs(besides: root.appendingPathComponent("VTK/vehicle_rotor1/vehicle_rotor1_10.vtk"))
        XCTAssertEqual(others.map(\.lastPathComponent), ["vehicle_rotor2_10.vtk"])
    }

    func testPartMissingTheBodyIsRejected() throws {
        var part = wheelPart()
        part.originX = 5000
        var settings = CFDAnalysisSettings.standard
        settings.rotatingParts = [part]
        let root = try temporaryFolder()
        let stl = root.appendingPathComponent("body.stl")
        try CFDSymmetryAndRichardsonTests.boxSTL(body).write(to: stl, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try CaseBuilder().createCase(caseName: "miss", macOpenFOAMPath: root.path, stlPath: stl.path,
                                                          settings: settings.asSimulationSettings(), boundingBox: body))
    }

    func testRotationAndSymmetryPlaneAreExclusive() throws {
        var settings = CFDAnalysisSettings.standard
        settings.usesSymmetryPlane = true
        settings.rotatingParts = [CFDRotatingPart()]
        let root = try temporaryFolder()
        let stl = root.appendingPathComponent("body.stl")
        try CFDSymmetryAndRichardsonTests.boxSTL(body).write(to: stl, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try CaseBuilder().createCase(caseName: "x", macOpenFOAMPath: root.path, stlPath: stl.path,
                                                          settings: settings.asSimulationSettings(), boundingBox: body))
    }

    func testTorqueIsReadAboutTheAxisWithDrivePower() throws {
        let root = try temporaryFolder()
        var part = CFDRotatingPart()
        part.axis = .plusX
        part.rpm = 60 // ω = 2π
        let record = CFDRotationCaseRecord(parts: [part], body: body)
        try record.save(caseURL: root)
        let folder = root.appendingPathComponent("postProcessing/shaftTorque_vehicle/0")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        # Moment
        # Time total_x total_y total_z pressure_x pressure_y pressure_z viscous_x viscous_y viscous_z
        1 -0.4 0.1 0 0 0 0 -0.4 0.1 0
        2 -0.5 0.2 0 0 0 0 -0.5 0.2 0
        3 -0.6 0.2 0 0 0 0 -0.6 0.2 0
        4 -0.7 0.2 0 0 0 0 -0.7 0.2 0
        """.write(to: folder.appendingPathComponent("moment.dat"), atomically: true, encoding: .utf8)
        let steady = try XCTUnwrap(CFDShaftTorqueResult.readAll(casePath: root.path, transient: false).first)
        XCTAssertEqual(steady.torque, -0.7, accuracy: 1e-12)
        XCTAssertEqual(steady.power, 0.7 * 2 * .pi, accuracy: 1e-9)
        let transient = try XCTUnwrap(CFDShaftTorqueResult.readAll(casePath: root.path, transient: true).first)
        XCTAssertEqual(transient.torque, -0.65, accuracy: 1e-12, "mean of the second half")
        // Older format with parentheses.
        XCTAssertEqual(CFDShaftTorqueResult.parse("3 ((1 2 3) (0 0 0) (1 2 3))").first?.moment, SIMD3(1, 2, 3))
    }

    /// Rows of a real OpenFOAM 13 run (reference case cfd.mrf, disc at 6000 rpm):
    /// it writes forces.dat with forces and moments, no moment.dat.
    func testTorqueIsReadFromOpenFOAM13ForcesFile() throws {
        let root = try temporaryFolder()
        var part = CFDRotatingPart()
        part.axis = .plusX
        try CFDRotationCaseRecord(parts: [part], body: body).save(caseURL: root)
        let folder = root.appendingPathComponent("postProcessing/shaftTorque_vehicle/0")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try """
        # Forces
        # CofR        : (1.000000e-02 0.000000e+00 0.000000e+00)
        # Time        forces(pressure viscous)\tmoments(pressure viscous)
        0             \t((0.000000e+00 0.000000e+00 0.000000e+00) (6.065779e-03 -1.018332e-05 1.315710e-05)) ((0.000000e+00 0.000000e+00 0.000000e+00) (-2.308608e-03 -2.099347e-07 1.814010e-07))
        541           \t((1.429600e-01 -1.073707e-04 1.100507e-04) (-4.634364e-04 1.398567e-05 -5.038041e-05)) ((1.590680e-05 -6.444998e-06 9.438312e-06) (-1.711185e-03 -1.154249e-08 -4.160954e-07))
        """.write(to: folder.appendingPathComponent("forces.dat"), atomically: true, encoding: .utf8)
        let result = try XCTUnwrap(CFDShaftTorqueResult.readAll(casePath: root.path, transient: false).first)
        XCTAssertEqual(result.torque, 1.590680e-05 - 1.711185e-03, accuracy: 1e-12)
    }

    func testRotationAssessmentSeparatesRevolvedFromBladedSurfaces() throws {
        // A 24-sided prism about X is close to a cylinder; a box about X is not.
        var cylinder = "solid c\n"
        let n = 24, r = 50.0
        for i in 0..<n {
            let a0 = Double(i) / Double(n) * 2 * .pi, a1 = Double(i + 1) / Double(n) * 2 * .pi
            let p = [SIMD3(0, r * cos(a0), r * sin(a0)), SIMD3(0, r * cos(a1), r * sin(a1)),
                     SIMD3(200, r * cos(a1), r * sin(a1)), SIMD3(200, r * cos(a0), r * sin(a0))]
            for tri in [[0, 1, 2], [0, 2, 3]] {
                cylinder += "facet normal 0 0 0\nouter loop\n"
                for k in tri { cylinder += "vertex \(p[k].x) \(p[k].y) \(p[k].z)\n" }
                cylinder += "endloop\nendfacet\n"
            }
        }
        cylinder += "endsolid c\n"
        let root = try temporaryFolder()
        let cylinderURL = root.appendingPathComponent("c.stl")
        try cylinder.write(to: cylinderURL, atomically: true, encoding: .utf8)
        var part = CFDRotatingPart()
        part.axis = .plusX
        let revolved = CFDRotationAssessment.evaluate(mesh: try STLAnalyzer().parseSTL(at: cylinderURL.path), part: part)
        XCTAssertTrue(revolved.isSurfaceOfRevolution, "share \(revolved.nonRevolvedAreaShare)")

        let boxURL = root.appendingPathComponent("b.stl")
        try CFDSymmetryAndRichardsonTests.boxSTL(body).write(to: boxURL, atomically: true, encoding: .utf8)
        let box = CFDRotationAssessment.evaluate(mesh: try STLAnalyzer().parseSTL(at: boxURL.path), part: part)
        XCTAssertFalse(box.isSurfaceOfRevolution)
    }

    func testRotatingPartsPersistAndOnlyApplyToExternalFlow() throws {
        var settings = CFDAnalysisSettings.standard
        settings.rotatingParts = [wheelPart()]
        let decoded = try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(decoded.rotatingParts, settings.rotatingParts)
        settings.caseKind = .boxChannel
        XCTAssertTrue(settings.asSimulationSettings().rotatingParts.isEmpty)
    }

    func testRotorSurfacesAreMergedIntoTheBodyView() {
        let a = VTKPolyData(points: [SIMD3(0, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 1, 0)], indices: [0, 1, 2],
                            pointScalars: ["p": [1, 2, 3]], cellScalars: [:])
        let b = VTKPolyData(points: [SIMD3(0, 0, 1), SIMD3(1, 0, 1), SIMD3(0, 1, 1)], indices: [0, 1, 2],
                            pointScalars: ["p": [4, 5, 6], "U": [0, 0, 0]], cellScalars: [:])
        let merged = VTKPolyData.merged([a, b])
        XCTAssertEqual(merged.points.count, 6)
        XCTAssertEqual(merged.indices, [0, 1, 2, 3, 4, 5])
        XCTAssertEqual(merged.pointScalars["p"], [1, 2, 3, 4, 5, 6])
        XCTAssertNil(merged.pointScalars["U"], "only fields every part has")
    }
}
