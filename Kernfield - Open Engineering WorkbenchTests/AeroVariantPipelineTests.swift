//
//  AeroVariantPipelineTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Variant STL for add-only / remove-only cases plus CFD case handoff and
//  Optimization design mapping (docs/AERO_VARIANTS.md §3 / §6).
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class AeroVariantPipelineTests: XCTestCase {
    private func boxMesh(_ a: Float, _ b: Float, _ c: Float) -> STLMesh {
        let v: [Float] = [0, 0, 0, a, 0, 0, a, b, 0, 0, b, 0,
                          0, 0, c, a, 0, c, a, b, c, 0, b, c]
        let i: [UInt32] = [0, 2, 1, 0, 3, 2,  4, 5, 6, 4, 6, 7,
                           0, 1, 5, 0, 5, 4,  3, 7, 6, 3, 6, 2,
                           0, 4, 7, 0, 7, 3,  1, 2, 6, 1, 6, 5]
        return STLMesh(boundingBox: STLBoundingBox(minX: 0, maxX: Double(a), minY: 0, maxY: Double(b), minZ: 0, maxZ: Double(c)),
                       vertices: v, indices: i)
    }

    private func plateStudy(variants: [AeroDesignVariant]) -> AeroVariantStudy {
        AeroVariantStudy(
            name: "Plate",
            baseGeometryFingerprint: String(repeating: "cd", count: 32),
            baseBounds: AeroBox(min: AeroVec3(x: 0, y: 0, z: 0), max: AeroVec3(x: 100, y: 100, z: 20)),
            baseVolumeMm3: 200_000,
            densityKgM3: 2_700,
            variants: variants,
            flowVelocityMps: 40,
            flowDensityKgM3: 1.2,
            angleOfAttackDegrees: 5)
    }

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("AeroPipe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testAddOnlyVariantSTLIsClosedAndFingerprinted() throws {
        let fin = AeroMaterialEdit(
            name: "Fin", kind: .add,
            shape: .box(sizeMm: AeroVec3(x: 10, y: 10, z: 10)),
            centerMm: AeroVec3(x: 105, y: 50, z: 10))
        let variant = AeroDesignVariant(name: "Add fin", edits: [fin])
        let study = plateStudy(variants: [variant])
        XCTAssertFalse(AeroVariantModel.validate(variant, study: study).contains { $0.severity == .error })

        let base = try AeroVariantGeometry.baseSolid(mesh: boxMesh(100, 100, 20), cellSizeMillimetres: 1)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let prepared = try AeroVariantPipeline.writeVariantSTLs(study: study, base: base, to: dir)

        XCTAssertEqual(prepared.count, 1)
        let item = try XCTUnwrap(prepared.first)
        XCTAssertEqual(item.geometryFingerprint.count, 64)
        XCTAssertEqual(item.volumeMm3, 201_000, accuracy: 1)
        XCTAssertEqual(item.boundingBox.maxX, 110, accuracy: 1e-4)
        XCTAssertNotNil(VoxelSolidStore.loadIfPresent(nextToSTL: item.stlURL))

        let read = try STLAnalyzer().parseSTL(at: item.stlURL.path)
        XCTAssertEqual(AeroVariantGeometry.enclosedVolume(read), item.volumeMm3, accuracy: 1e-3 * item.volumeMm3)
        assertClosed(read)

        let again = try AeroVariantGeometry.writeSTL(variant, base: base, to: dir.appendingPathComponent("again.stl"))
        XCTAssertEqual(again.sha256, item.geometryFingerprint)
    }

    func testRemoveOnlyVariantSTLShrinksVolumeAndStaysClosed() throws {
        let pocket = AeroMaterialEdit(
            name: "Pocket", kind: .remove,
            shape: .cylinder(axis: .z, radiusMm: 10, lengthMm: 10),
            centerMm: AeroVec3(x: 50, y: 50, z: 15))
        let variant = AeroDesignVariant(name: "Remove pocket", edits: [pocket])
        let study = plateStudy(variants: [variant])
        let expected = AeroVariantModel.evaluate(variant, study: study).volumeMm3

        let base = try AeroVariantGeometry.baseSolid(mesh: boxMesh(100, 100, 20), cellSizeMillimetres: 1)
        let dir = try tempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let prepared = try AeroVariantPipeline.writeVariantSTLs(study: study, base: base, to: dir)
        let item = try XCTUnwrap(prepared.first)

        XCTAssertEqual(item.volumeMm3, expected, accuracy: 0.001 * expected)
        XCTAssertLessThan(item.volumeMm3, 200_000)
        XCTAssertEqual(item.boundingBox.maxX, 100, accuracy: 1e-4)
        assertClosed(try STLAnalyzer().parseSTL(at: item.stlURL.path))
    }

    func testPrepareCreatesCFDCaseAndOptimizationHandoff() throws {
        let pocket = AeroMaterialEdit(
            name: "Pocket", kind: .remove,
            shape: .cylinder(axis: .z, radiusMm: 10, lengthMm: 10),
            centerMm: AeroVec3(x: 50, y: 50, z: 15))
        let fin = AeroMaterialEdit(
            name: "Fin", kind: .add,
            shape: .box(sizeMm: AeroVec3(x: 10, y: 10, z: 10)),
            centerMm: AeroVec3(x: 105, y: 50, z: 10))
        // Lightest first in screening: remove-only before add-only.
        let light = AeroDesignVariant(name: "Light", edits: [pocket])
        let heavy = AeroDesignVariant(name: "Heavy", edits: [fin])
        var study = plateStudy(variants: [heavy, light])

        let base = try AeroVariantGeometry.baseSolid(mesh: boxMesh(100, 100, 20), cellSizeMillimetres: 1)
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("study", isDirectory: true)
        let casesRoot = root.appendingPathComponent("openfoam", isDirectory: true)
        try FileManager.default.createDirectory(at: casesRoot, withIntermediateDirectories: true)

        var settings = AeroVariantPipeline.cfdSettings(from: study)
        settings.cellSizeMillimetres = 50
        XCTAssertEqual(settings.inletVelocity, 40, accuracy: 1e-12)
        XCTAssertEqual(settings.fluidDensity, 1.2, accuracy: 1e-12)

        let prepared = try AeroVariantPipeline.prepare(
            study: &study,
            base: base,
            workspace: workspace,
            macOpenFOAMPath: casesRoot.path,
            settings: settings)

        XCTAssertEqual(prepared.count, 2)
        XCTAssertEqual(prepared.map(\.variantName), ["Light", "Heavy"])
        XCTAssertEqual(study.results.count, 2)
        for item in prepared {
            let caseURL = try XCTUnwrap(item.caseURL)
            XCTAssertTrue(FileManager.default.fileExists(atPath: caseURL.path))
            let triSurface = caseURL.appendingPathComponent("constant/triSurface", isDirectory: true)
            let stls = try FileManager.default.contentsOfDirectory(at: triSurface, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "stl" }
            XCTAssertFalse(stls.isEmpty, "case missing body STL for \(item.variantName)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: caseURL.appendingPathComponent("system/controlDict").path))
            let result = try XCTUnwrap(study.results.first { $0.variantId == item.variantId })
            XCTAssertEqual(result.status, .queued)
            XCTAssertEqual(result.geometryFingerprint, item.geometryFingerprint)
            XCTAssertEqual(result.cfdCasePath, caseURL.path)
            XCTAssertEqual(result.stlPath, item.stlURL.path)
        }

        // No solve yet → ingest leaves queued results alone.
        AeroVariantPipeline.ingestForceCoeffs(study: &study, settings: settings)
        XCTAssertTrue(study.results.allSatisfy { $0.status == .queued && $0.cd == nil })

        // Optimization handoff carries mass and case paths; Cd empty until solve.
        let opt = AeroVariantPipeline.optimizationStudy(from: study)
        XCTAssertEqual(opt.designs.count, 2)
        XCTAssertEqual(Set(opt.designs.map(\.status)), [.queued])
        XCTAssertTrue(opt.designs.allSatisfy { $0.metrics[.mass] != nil })
        XCTAssertTrue(opt.designs.allSatisfy { $0.cfdCasePath != nil })
        XCTAssertTrue(opt.designs.allSatisfy { $0.metrics[.cd] == nil })

        // Simulated coefficients → Pareto-ready designs.
        for i in study.results.indices {
            study.results[i].status = .done
            study.results[i].cd = Double(i + 1) * 0.2
            study.results[i].cl = 0.1
            study.results[i].dragForceNewtons = Double(i + 1) * 5
        }
        let filled = AeroVariantPipeline.optimizationStudy(from: study)
        XCTAssertTrue(filled.designs.allSatisfy { $0.status == .done && $0.metrics[.cd] != nil })
        XCTAssertFalse(filled.paretoFront().isEmpty)
    }

    func testHalfModelVariantDomainIsCutAtTheBodyMidPlane() {
        let body = STLBoundingBox(minX: 0, maxX: 400, minY: -100, maxY: 100, minZ: 0, maxZ: 150)
        var settings = CFDAnalysisSettings.standard
        settings.caseKind = .externalFlow
        settings.setFlowDirection(.plusX)
        settings.upDirection = .plusZ
        let full = AeroVariantPipeline.variantDomain(for: body, settings: settings)
        XCTAssertLessThan(full.minY, -100)

        settings.usesSymmetryPlane = true
        XCTAssertEqual(CFDSymmetryPlane.patchName(flowDirection: .plusX, upDirection: .plusZ), "ymin")
        let half = AeroVariantPipeline.variantDomain(for: body, settings: settings)
        XCTAssertEqual(half.minY, 0, accuracy: 1e-9, "symmetry face must lie on the body mid-plane")
        XCTAssertEqual(half.maxY, full.maxY, accuracy: 1e-9)
        XCTAssertEqual(half.minX, full.minX, accuracy: 1e-9)
        XCTAssertEqual(half.maxZ, full.maxZ, accuracy: 1e-9)

        // Same cut as the CFD module for flow along Z with +Y up (span X).
        settings.setFlowDirection(.minusZ)
        settings.upDirection = .plusY
        let fullZ = DomainCalculator.calculate(
            for: body, flowDirection: .minusZ, upDirection: .plusY,
            groundMode: settings.groundMode, sizing: settings.domainSizing)
        XCTAssertEqual(AeroVariantPipeline.variantDomain(for: body, settings: settings),
                       settings.solvedDomain(fullZ, body: body))
        XCTAssertEqual(AeroVariantPipeline.variantDomain(for: body, settings: settings).minX, 200, accuracy: 1e-9)
    }

    func testCFDSettingsMapStudyFlowOntoTemplate() {
        let study = plateStudy(variants: [])
        let settings = AeroVariantPipeline.cfdSettings(from: study)
        XCTAssertEqual(settings.inletVelocity, 40)
        XCTAssertEqual(settings.fluidDensity, 1.2)
        XCTAssertEqual(settings.fluid, .custom)
        XCTAssertEqual(settings.caseKind, .externalFlow)
        XCTAssertGreaterThan(settings.characteristicLengthMetres, 0)
    }

    private func assertClosed(_ mesh: STLMesh, file: StaticString = #filePath, line: UInt = #line) {
        var edges: [String: Int] = [:]
        for t in 0..<mesh.triangleCount {
            let p = (0..<3).map { k -> String in
                let o = Int(mesh.indices[t * 3 + k]) * 3
                return "\(mesh.vertices[o]),\(mesh.vertices[o + 1]),\(mesh.vertices[o + 2])"
            }
            for (a, b) in [(p[0], p[1]), (p[1], p[2]), (p[2], p[0])] {
                edges[a < b ? a + "|" + b : b + "|" + a, default: 0] += 1
            }
        }
        XCTAssertTrue(edges.values.allSatisfy { $0 % 2 == 0 }, "open edges in variant STL", file: file, line: line)
    }
}
