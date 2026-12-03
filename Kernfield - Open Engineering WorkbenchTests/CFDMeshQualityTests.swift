//
//  CFDMeshQualityTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDMeshQualityTests: XCTestCase {
    func testDictionarySelectsEveryCriterionAndTheirUnionAsFaces() {
        let dict = OpenFOAMMeshQualityPipeline.topoSetDictText()
        for criterion in OpenFOAMMeshQualityPipeline.criteria {
            XCTAssertTrue(dict.contains("name \(criterion.setName); type cellSet; action new; source fieldToCell; field \(criterion.field);"), criterion.setName)
            XCTAssertTrue(dict.contains("name kfBadCells; type cellSet; action") && dict.contains("field \(criterion.field)"))
        }
        XCTAssertTrue(dict.contains("name kfBadCells; type cellSet; action new; source fieldToCell; field skewness;"))
        XCTAssertTrue(dict.contains("name kfBadCells; type cellSet; action add; source fieldToCell; field aspectRatio;"))
        XCTAssertTrue(dict.contains("name kfBadFaces; type faceSet; action new; source cellToFace; set kfBadCells; option all;"))
    }

    func testCommandRemovesQualityFieldsFromTheInitialTime() {
        let command = OpenFOAMMeshQualityPipeline.remoteCommand(bootstrap: "true", remoteCase: "/cases/a")
        XCTAssertTrue(command.contains("checkMesh -time 0 -writeFields '(skewness nonOrthoAngle aspectRatio cellVolumeRatio)'"))
        XCTAssertTrue(command.contains("foamToVTK -time 0 -noFunctionObjects -faceSet kfBadFaces"))
        XCTAssertTrue(command.contains("rm -f 0/skewness 0/nonOrthoAngle 0/aspectRatio 0/cellVolumeRatio"))
        XCTAssertTrue(command.contains("postProcessing/meshQualityKernfield/badFaces.vtk"))
    }

    func testReportReadsTopoSetCounts() throws {
        let log = """
            cellSet kfSkew now size 0
            cellSet kfNonOrtho now size 12
            cellSet kfAspect now size 380
            cellSet kfVolumeJump now size 7
            cellSet kfBadCells now size 0
            cellSet kfBadCells now size 12
            cellSet kfBadCells now size 392
            cellSet kfBadCells now size 395
            faceSet kfBadFaces now size 2370
        """
        let report = try XCTUnwrap(OpenFOAMMeshQualityPipeline.report(fromLog: log))
        XCTAssertEqual(report.counts, [0, 12, 380, 7])
        XCTAssertEqual(report.totalBadCells, 395)
        XCTAssertFalse(report.isClean)
        XCTAssertTrue(report.summary.contains("395"), report.summary)
        XCTAssertNil(OpenFOAMMeshQualityPipeline.report(fromLog: "checkMesh failed"))
    }
}

final class CFDPressureSectionTests: XCTestCase {
    /// A flat plate in the x–y plane (span along y), flow +X, Cp = x on top
    /// (normal +Z) and −x below.
    func testSectionSplitsUpperAndLowerAndNormalisesChord() throws {
        var vertices: [SIMD3<Float>] = []
        var scalars: [Float] = []
        var indices: [UInt32] = []
        for (z, sign, flip) in [(Float(0.01), Float(1), false), (Float(-0.01), Float(-1), true)] {
            let base = UInt32(vertices.count)
            for (x, y) in [(Float(0), Float(0)), (2, 0), (2, 1), (0, 1)] {
                vertices.append(SIMD3(x, y, z))
                scalars.append(sign * x / 2)
            }
            let quads: [UInt32] = flip ? [0, 2, 1, 0, 3, 2] : [0, 1, 2, 0, 2, 3]
            indices += quads.map { $0 + base }
        }
        let mesh = ResultsMeshData(
            vertices: vertices, displacements: nil, scalars: scalars, indices: indices,
            scalarLabel: "Cp", scalarUnit: "", minScalar: -1, maxScalar: 1
        )
        let section = try XCTUnwrap(CFDPressureSection.compute(mesh: mesh, flowDirection: .plusX, spanFraction: 0.5))
        XCTAssertEqual(section.chordMetres, 2, accuracy: 1e-6)
        XCTAssertEqual(section.spanPosition, 0.5, accuracy: 1e-6)
        let upper = section.points.filter(\.isUpper)
        let lower = section.points.filter { !$0.isUpper }
        XCTAssertFalse(upper.isEmpty)
        XCTAssertFalse(lower.isEmpty)
        for point in upper { XCTAssertEqual(point.cp, point.chordFraction, accuracy: 1e-6) }
        for point in lower { XCTAssertEqual(point.cp, -point.chordFraction, accuracy: 1e-6) }

        // Flow −X puts the leading edge at the large-x end.
        let reversed = try XCTUnwrap(CFDPressureSection.compute(mesh: mesh, flowDirection: .minusX, spanFraction: 0.5))
        for point in reversed.points where point.isUpper {
            XCTAssertEqual(point.cp, 1 - point.chordFraction, accuracy: 1e-6)
        }
    }
}
