//
//  FEMNonlinearTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class FEMNonlinearTests: XCTestCase {
    private func deck(_ id: String) throws -> String {
        let problem = try XCTUnwrap(FEMReferenceProblem.advanced.first { $0.id == id })
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FEMNonlinear-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        var coarse = problem
        coarse.elementSizeMillimetres = 5
        let (stl, settings) = try coarse.prepare(in: folder)
        let caseURL = try CalculiXCaseBuilder().createCase(caseName: "nl", macRoot: folder.path, stlPath: stl.path, settings: settings,
                                                           material: problem.solvedMaterial, boundingBox: try STLAnalyzer().analyzeSTL(at: stl.path))
        return try String(contentsOf: CalculiXInpWriter().writeJob(casePath: caseURL.path, material: problem.solvedMaterial, settings: settings, stlPath: stl.path), encoding: .utf8)
    }

    func testBucklingDeck() throws {
        let text = try deck("fem.buckling.euler")
        XCTAssertTrue(text.contains("*STEP\n*BUCKLE\n3\n"))
        XCTAssertTrue(text.contains("*CLOAD"), "a buckling step needs the loads")
        XCTAssertFalse(text.contains("*STATIC"))
        XCTAssertFalse(text.contains("*EL FILE"))
    }

    func testLargeDeformationAndPlasticDecks() throws {
        let large = try deck("fem.elastica.deflection")
        XCTAssertTrue(large.contains("*STEP, NLGEOM, INC=500\n*STATIC"))
        XCTAssertTrue(large.contains("0.1, 1., 1e-6, 0.25"))
        XCTAssertFalse(large.contains("*PLASTIC"))
        let plastic = try deck("fem.plastic.rod")
        XCTAssertTrue(plastic.contains("*PLASTIC\n3.55e+08, 0\n"))
        XCTAssertTrue(plastic.contains("S, E, PEEQ"))
    }

    func testOrthotropicDeckTurnsTheMaterial() throws {
        let text = try deck("fem.orthotropic.rod")
        // Direction 1 = z, direction 3 = x, so direction 2 = x × z = −y.
        XCTAssertTrue(text.contains("*ORIENTATION, NAME=Or1, SYSTEM=RECTANGULAR\n0, 0, 1, 0, -1, 0\n"), text.components(separatedBy: "*ORIENTATION").last?.prefix(90).description ?? "")
        XCTAssertTrue(text.contains("*ELASTIC, TYPE=ENGINEERING CONSTANTS\n3.5e+09, 3.5e+09, 2.4e+09, 0.3, 0.3, 0.3,"))
        XCTAssertTrue(text.contains("*SOLID SECTION, ELSET=Eall, MATERIAL=Mat1, ORIENTATION=Or1"))
    }

    func testLinearDeckIsUnchangedByTheNewOptions() throws {
        let lines = FEMMaterialCards.lines(material: FEMReferenceProblem.material, settings: .init(), plastic: false)
        XCTAssertEqual(lines, ["*MATERIAL, NAME=Mat1", "*ELASTIC", "2.1e+11, 0.3", "*DENSITY", "7850", "*SOLID SECTION, ELSET=Eall, MATERIAL=Mat1"])
    }

    /// The compliance matrix of every catalog material must be positive definite.
    func testOrthotropicConstantsAreAdmissible() {
        var checked = 0
        for material in MaterialCatalog.all {
            guard let c = FEMMaterialCards.orthotropicConstants(material) else { continue }
            checked += 1
            let s = simd_double3x3(rows: [SIMD3(1 / c.e1, -c.nu12 / c.e1, -c.nu13 / c.e1),
                                          SIMD3(-c.nu12 / c.e1, 1 / c.e2, -c.nu23 / c.e2),
                                          SIMD3(-c.nu13 / c.e1, -c.nu23 / c.e2, 1 / c.e3)])
            XCTAssertGreaterThan(s[0][0] * s[1][1] - s[0][1] * s[1][0], 0, material.name)
            XCTAssertGreaterThan(s.determinant, 0, material.name)
            XCTAssertGreaterThan(min(c.g12, c.g13, c.g23), 0, material.name)
        }
        XCTAssertGreaterThan(checked, 0)
    }

    func testHardeningCurve() {
        var material = FEMReferenceProblem.material
        material.plasticTangentModulusPa = 21e9
        material.elongationAtBreakPercent = 10
        let bilinear = FEMMaterialCards.hardeningCurve(material)
        XCTAssertEqual(bilinear.map(\.strain), [0, 0.1])
        // Slope H of σ(ε_p) gives back E_t: 1/E_t = 1/E + 1/H.
        let slope = (bilinear[1].stress - bilinear[0].stress) / 0.1
        XCTAssertEqual(1 / (1 / 210e9 + 1 / slope), 21e9, accuracy: 1e3)
        material.stressStrainReference = MaterialReferenceCurve(state: "test", source: "test", points: [
            .init(x: 0, stressPa: 0), .init(x: 0.0017, stressPa: 355e6), .init(x: 0.05, stressPa: 450e6), .init(x: 0.15, stressPa: 520e6)])
        let measured = FEMMaterialCards.hardeningCurve(material)
        XCTAssertEqual(measured.count, 3)
        XCTAssertEqual(measured[2].stress, 520e6 * 1.15, accuracy: 1)
        XCTAssertTrue(zip(measured, measured.dropFirst()).allSatisfy { $0.strain < $1.strain && $0.stress <= $1.stress })
    }

    func testImpossibleCombinationsAreRefused() {
        var settings = FEMNonlinearSettings()
        settings.plasticity = true
        var soft = FEMReferenceProblem.material
        soft.yieldStrengthPa = nil
        XCTAssertNotNil(settings.problem(material: soft, kind: .staticLinear))
        XCTAssertNil(settings.problem(material: soft, kind: .modal), "plasticity plays no part in a modal analysis")
        settings.plasticity = false
        settings.directionalStiffness = true
        XCTAssertNotNil(settings.problem(material: FEMReferenceProblem.material, kind: .staticLinear), "isotropic material")
    }

    // MARK: Results

    private func frd(_ blocks: String) -> String {
        """
            1C
            2C                             1                                     1
         -1         1 0.00000E+00 0.00000E+00 0.00000E+00
         -3
        \(blocks)
         9999
        """
    }
    private func displacement(_ value: String, step: String) -> String {
        """
          100CL  101 \(step)           1                     0    1           1
         -4  DISP        4    1
         -5  D1          1    2    1    0
         -5  D2          1    2    2    0
         -5  D3          1    2    3    0
         -5  ALL         1    2    0    0    1ALL
         -1         1 \(value) 0.00000E+00 0.00000E+00
         -3
        """
    }

    func testBucklingFactorsSkipTheStaticSolution() throws {
        let dat = "\n     B U C K L I N G   F A C T O R   O U T P U T\n\n MODE NO       BUCKLING\n                FACTOR\n\n      1   0.5397000E+01\n      2   0.2155000E+02\n"
        let text = frd([displacement("9.00000E+00", step: "1.00000E+00"), displacement("1.00000E+00", step: "5.39700E+00"),
                        displacement("2.00000E+00", step: "2.15500E+01")].joined(separator: "\n"))
        let result = try FEMModalResults.buckling(frd: CalculiXFRDBlocks(text: text), dat: dat)
        XCTAssertTrue(result.isBuckling)
        XCTAssertEqual(result.modes.map(\.frequencyHz), [5.397, 21.55])
        XCTAssertEqual(result.modes.map { $0.shape[0].x }, [1, 2])
        XCTAssertThrowsError(try FEMModalResults.buckling(frd: CalculiXFRDBlocks(text: text), dat: ""))
    }

    func testPlasticStrainAndReachedLoadAreRead() throws {
        let plastic = "\n -4  PE          1    1\n -5  PE          1    1    0    0\n -1         1 1.50000E-02\n -3"
        let result = try CalculiXResultsReader().parseFRD(frd(displacement("1.00000E-03", step: "6.50000E-01") + plastic))
        XCTAssertEqual(result.maxPlasticStrain, 0.015)
        XCTAssertEqual(try XCTUnwrap(result.loadFraction), 0.65, accuracy: 1e-9)
    }

    func testLayerAdhesionUsesTheBuildDirection() throws {
        var results = FEMNodalResults(nodes: [], surfaceTriangles: [], maxDisplacementMagnitude: 0, displayDisplacementMagnitude: 0, maxVonMises: nil, displayVonMises: nil)
        results.tensileStress = [10e6, 20e6, 30e6]
        results.compressiveStress = .zero
        var material = FEMReferenceProblem.material
        material.tensileStrengthDirectionalPa = DirectionalScalars(v1: 50e6, v2: 50e6, v3: 25e6)
        var settings = FEMNonlinearSettings()
        settings.directionalStiffness = true
        settings.normalAxis = .y
        let all = FEMDirectionalUtilisation.evaluate(results: results, material: material, settings: settings)
        XCTAssertEqual(all.map(\.axis), [.x, .z, .y])
        XCTAssertEqual(try XCTUnwrap(all[2].utilisation), 0.8, accuracy: 1e-12)
    }

    func testYieldedPartIsJudgedByStrain() {
        let result = FEMResultAssessment.evaluate(peakVonMisesPa: 400e6, typicalVonMisesPa: 380e6, maxDisplacementMetres: 0.1, modelExtentMetres: 0.2,
                                                  yieldStrengthPa: 355e6, designSafetyFactor: 1.5, allowsLargeDeformation: true, plasticStrain: 0.01, elongationAtBreakPercent: 20)
        XCTAssertEqual(result.verdict, .review)
        let broken = FEMResultAssessment.evaluate(peakVonMisesPa: 400e6, typicalVonMisesPa: 380e6, maxDisplacementMetres: 0.1, modelExtentMetres: 0.2,
                                                  yieldStrengthPa: 355e6, designSafetyFactor: 1.5, allowsLargeDeformation: true, plasticStrain: 0.18, elongationAtBreakPercent: 20)
        XCTAssertEqual(broken.verdict, .fail)
    }
}
