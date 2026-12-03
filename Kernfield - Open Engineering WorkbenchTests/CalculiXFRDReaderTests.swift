//
//  CalculiXFRDReaderTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CalculiXFRDReaderTests: XCTestCase {
    func testParseFRDFixedWidthNegativeCoordinates() throws {
        // CalculiX glues id and negative floats: `-1%10d%12.5E%12.5E%12.5E`
        let frd = """
            1Cjob
            2C
         -1         1-1.00000E-02-2.00000E-02 3.00000E-02
         -1         2 1.00000E-02-2.00000E-02 3.00000E-02
         -1         3 1.00000E-02 2.00000E-02 3.00000E-02
         -1         4-1.00000E-02 2.00000E-02 3.00000E-02
         -1         5-1.00000E-02-2.00000E-02 5.00000E-02
         -1         6 1.00000E-02-2.00000E-02 5.00000E-02
         -1         7 1.00000E-02 2.00000E-02 5.00000E-02
         -1         8-1.00000E-02 2.00000E-02 5.00000E-02
         -3
            3C
         -1         1    1    0    1
         -2         1         2         3         4         5         6         7         8
         -3
         -4  DISP        4    1
         -5  D1       1    2    1    0
         -5  D2       1    2    2    0
         -5  D3       1    2    3    0
         -5  ALL      1    2    0    0    1ALL
         -1         1 1.00000E-06 0.00000E+00 0.00000E+00
         -1         2 2.00000E-06 0.00000E+00 0.00000E+00
         -1         3 3.00000E-06 0.00000E+00 0.00000E+00
         -1         4 4.00000E-06 0.00000E+00 0.00000E+00
         -1         5 5.00000E-06 0.00000E+00 0.00000E+00
         -1         6 6.00000E-06 0.00000E+00 0.00000E+00
         -1         7 1.00000E+02 0.00000E+00 0.00000E+00
         -1         8 8.00000E-06 0.00000E+00 0.00000E+00
         -3
            9999
        """
        let results = try CalculiXResultsReader().parseFRD(frd)
        XCTAssertEqual(results.nodes.count, 8)
        XCTAssertEqual(results.nodes[0].position.x, -0.01, accuracy: 1e-9)
        XCTAssertGreaterThan(results.surfaceTriangles.count, 0)
        // Outlier node 7 should not dominate the display scale.
        XCTAssertEqual(results.maxDisplacementMagnitude, 100, accuracy: 1e-9)
        XCTAssertLessThan(results.displayDisplacementMagnitude, 1)
    }

    func testParseFRDDisplacementsAndVonMises() throws {
        let results = try CalculiXResultsReader().parseFRD(sampleFRD)
        XCTAssertEqual(results.nodes.count, 4)
        XCTAssertEqual(results.surfaceTriangles.count, 4) // single tet → 4 faces

        let n1 = results.nodes.first { $0.id == 1 }
        XCTAssertEqual(n1?.displacement.x ?? 0, 0.001, accuracy: 1e-9)
        XCTAssertEqual(n1?.displacement.y ?? 0, 0.0, accuracy: 1e-9)

        XCTAssertEqual(results.maxDisplacementMagnitude, 0.002, accuracy: 1e-9)

        XCTAssertNotNil(results.maxVonMises)
        let vm = CalculiXResultsReader.vonMises(
            sxx: 100, syy: 0, szz: 0, sxy: 0, syz: 0, szx: 0
        )
        XCTAssertEqual(vm, 100, accuracy: 1e-6)
        XCTAssertEqual(results.nodes.first { $0.id == 1 }?.vonMises ?? -1, vm, accuracy: 1e-6)
    }

    func testMeshDataDisplacementAndVonMises() throws {
        let results = try CalculiXResultsReader().parseFRD(sampleFRD)
        let dispMesh = results.meshData(quantity: .displacementMagnitude)
        XCTAssertEqual(dispMesh.vertices.count, 4)
        XCTAssertEqual(dispMesh.indices.count, 12)
        XCTAssertNotNil(dispMesh.displacements)
        // Legends read in engineering units: mm and MPa.
        XCTAssertEqual(dispMesh.scalarUnit, "mm")
        XCTAssertEqual(dispMesh.maxScalar, Float(results.displayDisplacementMagnitude * 1e3), accuracy: 1e-3)

        let vmMesh = results.meshData(quantity: .vonMises)
        XCTAssertEqual(vmMesh.scalarLabel, ResultsColorQuantity.vonMises.title)
        XCTAssertGreaterThan(vmMesh.maxScalar, 0)
        if let displayVM = results.displayVonMises {
            XCTAssertEqual(vmMesh.maxScalar, Float(displayVM / 1e6), accuracy: 1e-4)
        }
        XCTAssertEqual(vmMesh.scalarUnit, "MPa")
    }

    func testSafetyFactorFieldUsesYieldOverVonMises() throws {
        let results = try CalculiXResultsReader().parseFRD(sampleFRD)
        let yield = 250e6
        let mesh = results.meshData(quantity: .safetyFactor, yieldStrengthPa: yield, designSafetyFactor: 1.5)
        let cap = Float(FEMNodalResults.safetyFactorDisplayMaximum(designSafetyFactor: 1.5))
        XCTAssertEqual(mesh.colormapStyle, .safety)
        XCTAssertEqual(mesh.maxScalar, cap)
        for (node, value) in zip(results.nodes, mesh.scalars) {
            if let stress = node.vonMises, stress > 0 {
                XCTAssertEqual(value, min(cap, Float(yield / stress)), accuracy: 1e-3)
            } else {
                XCTAssertEqual(value, cap)
            }
        }
    }

    func testReadSummaryFromCaseFolder() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldFRD-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }

        let frdURL = temporary.appendingPathComponent("job.frd")
        try sampleFRD.write(to: frdURL, atomically: true, encoding: .utf8)

        let summary = CalculiXResultsReader().readSummary(casePath: temporary.path)
        XCTAssertTrue(summary.frdPresent)
        XCTAssertEqual(summary.nodeCount, 4)
        XCTAssertNotNil(summary.maxDisplacementMagnitude)
        XCTAssertNotNil(summary.maxVonMises)
        XCTAssertNotNil(summary.peakVonMisesPosition)
        XCTAssertTrue(summary.statusLine.contains("typical |u|"))
    }

    func testVonMisesPureShear() {
        let vm = CalculiXResultsReader.vonMises(
            sxx: 0, syy: 0, szz: 0, sxy: 50, syz: 0, szx: 0
        )
        XCTAssertEqual(vm, sqrt(3.0) * 50, accuracy: 1e-6)
    }

    private var sampleFRD: String {
        """
            1Cjob
            1UUSER
            1UDATE
            1UMESH
            2C
         -1         1 0.00000E+00 0.00000E+00 0.00000E+00
         -1         2 1.00000E+00 0.00000E+00 0.00000E+00
         -1         3 0.00000E+00 1.00000E+00 0.00000E+00
         -1         4 0.00000E+00 0.00000E+00 1.00000E+00
         -3
            3C
         -1         1    3    0    0
         -2         1         2         3         4
         -3
            1PSTEP
           100CL  101
         -4  DISP        4    1
         -5  D1       1    2    1    0
         -5  D2       1    2    2    0
         -5  D3       1    2    3    0
         -5  ALL      1    2    0    0    1ALL
         -1         1 1.00000E-03 0.00000E+00 0.00000E+00
         -1         2 0.00000E+00 2.00000E-03 0.00000E+00
         -1         3 0.00000E+00 0.00000E+00 0.00000E+00
         -1         4 0.00000E+00 0.00000E+00 0.00000E+00
         -3
         -4  STRESS      6    1
         -5  SXX      1    4    1    0
         -5  SYY      1    4    2    0
         -5  SZZ      1    4    3    0
         -5  SXY      1    4    4    0
         -5  SYZ      1    4    5    0
         -5  SZX      1    4    6    0
         -1         1 1.00000E+02 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00
         -1         2 5.00000E+01 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00
         -1         3 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00
         -1         4 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00 0.00000E+00
         -3
            9999
        """
    }
}
