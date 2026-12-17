//
//  CFDSymmetryAndRichardsonTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDSymmetryAndRichardsonTests: XCTestCase {

    // MARK: Richardson extrapolation

    func testEqualRatiosGiveClassicRichardson() throws {
        // f(h) = 0.30 + 0.02 h², h = 1, √2, 2 → p = 2, f∞ = 0.30.
        let estimate = CFDRichardsonExtrapolation(coarse: 0.38, medium: 0.34, fine: 0.32,
                                                  ratio21: 2.0.squareRoot(), ratio32: 2.0.squareRoot())
        XCTAssertEqual(estimate.convergence, .monotone)
        XCTAssertEqual(try XCTUnwrap(estimate.observedOrder), 2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(estimate.extrapolated), 0.30, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(estimate.asymptoticRatio), 1, accuracy: 0.1)
        XCTAssertTrue(estimate.isInAsymptoticRange)
    }

    func testUnequalRatiosRecoverTheExactOrder() throws {
        // f(h) = 1 + 0.5 h^1.5 on h = 1, 1.3, 2.2: r21 = 1.3, r32 = 2.2/1.3.
        func f(_ h: Double) -> Double { 1 + 0.5 * pow(h, 1.5) }
        let estimate = CFDRichardsonExtrapolation(coarse: f(2.2), medium: f(1.3), fine: f(1),
                                                  ratio21: 1.3, ratio32: 2.2 / 1.3)
        XCTAssertEqual(try XCTUnwrap(estimate.observedOrder), 1.5, accuracy: 1e-6)
        XCTAssertFalse(estimate.orderIsLimited)
        XCTAssertEqual(try XCTUnwrap(estimate.extrapolated), 1, accuracy: 1e-6)
    }

    func testOrderAboveFormalIsLimitedConservatively() throws {
        func f(_ h: Double) -> Double { 2 + 0.1 * pow(h, 3) }
        let r = 2.0.squareRoot()
        let estimate = CFDRichardsonExtrapolation(coarse: f(r * r), medium: f(r), fine: f(1), ratio21: r, ratio32: r)
        XCTAssertEqual(try XCTUnwrap(estimate.observedOrder), 3, accuracy: 1e-9)
        XCTAssertTrue(estimate.orderIsLimited)
        XCTAssertEqual(try XCTUnwrap(estimate.order), 2, accuracy: 1e-12)
        // p = 2 corrects further away from the fine value than the true p = 3.
        XCTAssertLessThan(try XCTUnwrap(estimate.extrapolated), 2.0)
    }

    func testOscillatingAndDivergentSeriesAreNotExtrapolated() {
        let oscillating = CFDRichardsonExtrapolation(coarse: 0.30, medium: 0.33, fine: 0.31, ratio21: 1.41, ratio32: 1.41)
        XCTAssertEqual(oscillating.convergence, .oscillatory)
        XCTAssertNil(oscillating.extrapolated)
        XCTAssertNil(oscillating.gciFine)

        let divergent = CFDRichardsonExtrapolation(coarse: 0.30, medium: 0.31, fine: 0.33, ratio21: 1.41, ratio32: 1.41)
        XCTAssertEqual(divergent.convergence, .divergent)
        XCTAssertNil(divergent.extrapolated)
    }

    func testMeshStudyEvaluationUsesCellCountsAndBothCoefficients() throws {
        var study = CFDStudy.meshIndependence(baseCellSizeMillimetres: 10, name: "m", ratio: 2)
        // Coarse, medium, fine; cell counts ×8 per step (h halves in 3D).
        let values: [(Double, Double, Int)] = [(0.38, 0.12, 1000), (0.32, 0.105, 8000), (0.305, 0.10125, 64000)]
        for (index, value) in values.enumerated() {
            study.jobs[index].status = .done
            study.jobs[index].cd = value.0
            study.jobs[index].cl = value.1
            study.jobs[index].cells = value.2
        }
        XCTAssertEqual(study.jobs.map { $0.cellSizeMillimetres ?? 0 }, [40, 20, 10])

        let bySize = try XCTUnwrap(CFDMeshStudyEvaluation(study: study, ratioSource: .cellSize))
        XCTAssertEqual(bySize.ratio21, 2, accuracy: 1e-12)
        let byCount = try XCTUnwrap(CFDMeshStudyEvaluation(study: study, ratioSource: .cellCount))
        XCTAssertEqual(byCount.ratio21, 2, accuracy: 1e-9)
        // Cd: errors 0.06, 0.015 with r = 2 → p = 2, f∞ = 0.30.
        XCTAssertEqual(try XCTUnwrap(byCount.cd.extrapolated), 0.30, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(byCount.cl?.extrapolated), 0.10, accuracy: 1e-9)
        XCTAssertTrue(byCount.csv.hasPrefix("quantity,coarse,medium,fine"))
        XCTAssertEqual(byCount.csv.split(separator: "\n").count, 3)

        // The existing verdict reads the same numbers.
        XCTAssertEqual(try XCTUnwrap(CFDMeshIndependence(study: study)?.extrapolated), 0.30, accuracy: 1e-9)
    }

    // MARK: Symmetry plane

    private let car = STLBoundingBox(minX: 0, maxX: 4000, minY: -900, maxY: 900, minZ: 0, maxZ: 1400)

    func testSymmetryPlaneCutsTheDomainAtTheBodyMidplane() {
        XCTAssertEqual(CFDSymmetryPlane.patchName(flowDirection: .plusX), "ymin")
        XCTAssertEqual(CFDSymmetryPlane.patchName(flowDirection: .minusY), "xmin")
        XCTAssertEqual(CFDSymmetryPlane.patchName(flowDirection: .plusZ), "xmin")

        let full = DomainCalculator.calculate(for: car, flowDirection: .plusX, groundMode: .freeFlow)
        let half = CFDSymmetryPlane.halfDomain(full, body: car, flowDirection: .plusX)
        XCTAssertEqual(half.minY, 0)
        XCTAssertEqual(half.maxY, full.maxY)
        XCTAssertEqual(half.width, full.width / 2, accuracy: 1e-9)
        XCTAssertEqual(half.length, full.length)
    }

    func testHalfModelCaseWritesSymmetryPlaneAndHalfReferenceArea() throws {
        var settings = CFDAnalysisSettings.standard
        settings.usesSymmetryPlane = true
        settings.sideBoundaries["ymin"] = CFDSideBoundary(kind: .fixedWall)
        let simulation = settings.asSimulationSettings()
        XCTAssertEqual(simulation.symmetryPatch, "ymin")

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kf-sym-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let stl = root.appendingPathComponent("body.stl")
        try Self.boxSTL(car).write(to: stl, atomically: true, encoding: .utf8)

        let full = DomainCalculator.calculate(for: car, flowDirection: .plusX, groundMode: .freeFlow)
        let half = CFDSymmetryPlane.halfDomain(full, body: car, flowDirection: .plusX)
        let caseURL = try CaseBuilder().createCase(caseName: "half", macOpenFOAMPath: root.path, stlPath: stl.path,
                                                   settings: simulation, domain: half, boundingBox: car)
        func read(_ path: String) throws -> String {
            try String(contentsOf: caseURL.appendingPathComponent(path), encoding: .utf8)
        }
        let blockMesh = try read("system/blockMeshDict")
        XCTAssertEqual(CFDSymmetryPlane.patch(inBlockMeshDict: blockMesh), "ymin")
        XCTAssertEqual(CFDSymmetryPlane.referenceAreaFactor(ofCaseAt: caseURL), 0.5)
        for field in ["0/U", "0/p", "0/k", "0/omega", "0/nut"] {
            let text = try read(field)
            let entry = try XCTUnwrap(text.range(of: "ymin"), field)
            let block = text[entry.lowerBound...].prefix(80)
            XCTAssertTrue(block.contains("symmetryPlane"), "\(field): \(block)")
        }

        let fullArea = simulation.referenceArea(using: car)
        let controlDict = try read("system/controlDict")
        let aref = try XCTUnwrap(controlDict.components(separatedBy: "\n").first { $0.contains("Aref") })
        let value = try XCTUnwrap(Double(aref.replacingOccurrences(of: "Aref", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: " ;"))))
        XCTAssertEqual(value, fullArea / 2, accuracy: fullArea * 1e-6)
    }

    func testFullModelCaseHasNoSymmetryPlane() throws {
        let simulation = CFDAnalysisSettings.standard.asSimulationSettings()
        XCTAssertNil(simulation.symmetryPatch)
        let text = CaseBuilder().blockMeshDictText(
            for: simulation, domain: DomainCalculator.calculate(for: car, flowDirection: .plusX, groundMode: .freeFlow))
        XCTAssertNil(CFDSymmetryPlane.patch(inBlockMeshDict: text))
    }

    func testSymmetryPlaneRejectsNonCartesianTopology() throws {
        var settings = CFDAnalysisSettings.standard
        settings.usesSymmetryPlane = true
        settings.meshTopology = .hGrid
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kf-sym-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let stl = root.appendingPathComponent("body.stl")
        try Self.boxSTL(car).write(to: stl, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try CaseBuilder().createCase(caseName: "h", macOpenFOAMPath: root.path, stlPath: stl.path,
                                                          settings: settings.asSimulationSettings(),
                                                          domain: nil, boundingBox: car))
    }

    func testSymmetryPlaneOnlyAppliesToExternalFlowAndPersists() throws {
        var settings = CFDAnalysisSettings.standard
        settings.usesSymmetryPlane = true
        settings.caseKind = .boxChannel
        XCTAssertFalse(settings.appliesSymmetryPlane)
        XCTAssertNil(settings.asSimulationSettings().symmetryPatch)

        settings.caseKind = .externalFlow
        let decoded = try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertTrue(decoded.usesSymmetryPlane)
        let legacy = try JSONDecoder().decode(CFDAnalysisSettings.self, from: Data("{}".utf8))
        XCTAssertFalse(legacy.usesSymmetryPlane)
    }

    func testSymmetryAssessmentSeparatesSymmetricFromAsymmetricBodies() throws {
        let symmetric = try STLAnalyzer().parseSTL(at: try write(Self.boxSTL(car)).path)
        XCTAssertTrue(try XCTUnwrap(CFDSymmetryAssessment.evaluate(mesh: symmetric, flowDirection: .plusX)).isSymmetric)

        // A box plus a fin on one side only.
        let fin = STLBoundingBox(minX: 3000, maxX: 4000, minY: 900, maxY: 1800, minZ: 0, maxZ: 300)
        let lopsided = try STLAnalyzer().parseSTL(at: try write(Self.boxSTL(car) + Self.boxSTL(fin)).path)
        let assessment = try XCTUnwrap(CFDSymmetryAssessment.evaluate(mesh: lopsided, flowDirection: .plusX))
        XCTAssertFalse(assessment.isSymmetric, "deviation \(assessment.deviation)")
    }

    // MARK: Helpers

    private func write(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kf-sym-\(UUID().uuidString).stl")
        try text.write(to: url, atomically: true, encoding: .utf8)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    /// Closed, outward-oriented ASCII box (12 triangles).
    static func boxSTL(_ b: STLBoundingBox) -> String {
        let p = [
            SIMD3(b.minX, b.minY, b.minZ), SIMD3(b.maxX, b.minY, b.minZ), SIMD3(b.maxX, b.maxY, b.minZ), SIMD3(b.minX, b.maxY, b.minZ),
            SIMD3(b.minX, b.minY, b.maxZ), SIMD3(b.maxX, b.minY, b.maxZ), SIMD3(b.maxX, b.maxY, b.maxZ), SIMD3(b.minX, b.maxY, b.maxZ),
        ]
        let faces = [[0, 3, 2, 1], [4, 5, 6, 7], [0, 1, 5, 4], [2, 3, 7, 6], [1, 2, 6, 5], [0, 4, 7, 3]]
        var text = "solid box\n"
        for f in faces {
            for tri in [[f[0], f[1], f[2]], [f[0], f[2], f[3]]] {
                text += "facet normal 0 0 0\nouter loop\n"
                for i in tri { text += "vertex \(p[i].x) \(p[i].y) \(p[i].z)\n" }
                text += "endloop\nendfacet\n"
            }
        }
        return text + "endsolid box\n"
    }
}
