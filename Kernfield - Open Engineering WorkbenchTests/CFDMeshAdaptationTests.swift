//
//  CFDMeshAdaptationTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDMeshAdaptationTests: XCTestCase {
    private func temporaryFile(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kf-field-\(UUID().uuidString)")
        try data.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    func testReadsBinaryAndAsciiInternalFields() throws {
        let values: [Double] = [0.5, 1.25, -3, 1e-9]
        var binary = Data("""
        FoamFile
        {
            format      binary;
            class       volScalarField;
            arch        "LSB;label=32;scalar=64";
            object      V;
        }
        dimensions      [0 3 0 0 0 0 0];
        internalField   nonuniform List<scalar> 4
        (
        """.utf8)
        values.withUnsafeBytes { binary.append(contentsOf: $0) }
        binary.append(Data(")\n;\nboundaryField {}\n".utf8))
        XCTAssertEqual(try OpenFOAMMeshAdaptation.readInternalScalarField(try temporaryFile(binary)), values)

        let ascii = Data(OpenFOAMMeshAdaptation.indicatorFieldText(values).utf8)
        let read = try OpenFOAMMeshAdaptation.readInternalScalarField(try temporaryFile(ascii))
        for (a, b) in zip(read, values) { XCTAssertEqual(a, b, accuracy: abs(b) * 1e-4 + 1e-12) }

        let uniform = Data("FoamFile { format ascii; }\ninternalField   uniform 2.5;\n".utf8)
        XCTAssertEqual(try OpenFOAMMeshAdaptation.readInternalScalarField(try temporaryFile(uniform)), [2.5])
    }

    /// A 1 cm cell with |∇U| = 100 1/s in a 20 m/s stream changes U by 1 m/s = 5 %.
    func testIndicatorIsVelocityChangePerCell() throws {
        let indicator = try OpenFOAMMeshAdaptation.indicator(magGradU: [100, 1000, 10], cellVolumes: [1e-6], freestream: 20)
        XCTAssertEqual(indicator[0], 0.05, accuracy: 1e-12)
        XCTAssertEqual(indicator[1], 0.5, accuracy: 1e-12)
        let plan = OpenFOAMMeshAdaptation.plan(indicator: indicator, threshold: CFDRefinementSensitivity.medium.threshold, timeDirectory: "600")
        XCTAssertEqual(plan.markedCells, 1)
        XCTAssertEqual(plan.estimatedCells, 3 + 7)
        XCTAssertEqual(plan.maximumIndicator, 0.5, accuracy: 1e-12)
        XCTAssertThrowsError(try OpenFOAMMeshAdaptation.indicator(magGradU: [1, 2], cellVolumes: [1, 2, 3], freestream: 1))
    }

    func testRefineCommandKeepsBoundaryLayerAndRemovesStaleTimes() {
        let dict = OpenFOAMMeshAdaptation.topoSetDictText(threshold: 0.1, wallDistance: 0.004)
        XCTAssertTrue(dict.contains("source fieldToCell; field kfRefineIndicator; min 0.1;"), dict)
        XCTAssertTrue(dict.contains("source patchDistanceToCell; patches (vehicle); distance 0.004;"), dict)
        XCTAssertTrue(dict.contains("action subtract; source cellToCell; set kfNearWall;"), dict)
        let command = OpenFOAMMeshAdaptation.remoteRefineCommand(bootstrap: "true", remoteCase: "/c", threshold: 0.1, wallDistance: 0.004)
        XCTAssertTrue(command.contains("refineHexMesh kfRefine -latestTime -overwrite"))
        XCTAssertTrue(command.contains("[ \"$t\" != \"$latest\" ] && rm -rf \"$t\""))
        let analyze = OpenFOAMMeshAdaptation.remoteAnalyzeCommand(bootstrap: "true", remoteCase: "/c")
        XCTAssertTrue(analyze.contains("-func 'mag(grad(U))'") && analyze.contains("-func writeCellVolumes"))
    }
}
