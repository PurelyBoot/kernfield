//
//  PerformancePathTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

/// Binary VTK, the byte-level scanner, the volume field cache and the VM
/// working copy used by the CFD pipelines.
final class PerformancePathTests: XCTestCase {
    // MARK: Binary legacy VTK

    private struct BigEndianWriter {
        var data = Data()
        mutating func text(_ line: String) { data.append(contentsOf: Array((line + "\n").utf8)) }
        mutating func floats(_ values: [Float]) {
            for v in values { withUnsafeBytes(of: v.bitPattern.bigEndian) { data.append(contentsOf: $0) } }
            data.append(0x0A)
        }
        mutating func ints(_ values: [Int32]) {
            for v in values { withUnsafeBytes(of: v.bigEndian) { data.append(contentsOf: $0) } }
            data.append(0x0A)
        }
    }

    func testBinaryPolyDataMatchesASCII() throws {
        var w = BigEndianWriter()
        w.text("# vtk DataFile Version 2.0")
        w.text("binary patch")
        w.text("BINARY")
        w.text("DATASET POLYDATA")
        w.text("POINTS 4 float")
        w.floats([0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0])
        w.text("POLYGONS 1 5")
        w.ints([4, 0, 1, 2, 3])
        w.text("POINT_DATA 4")
        w.text("FIELD attributes 2")
        w.text("p 1 4 float")
        w.floats([1.5, 2.5, 3.5, 4.5])
        w.text("U 3 4 float")
        w.floats([3, 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])

        let poly = try VTKLegacyPolyDataReader().parse(data: w.data)
        XCTAssertEqual(poly.points.count, 4)
        XCTAssertEqual(poly.points[2], SIMD3<Float>(1, 1, 0))
        XCTAssertEqual(poly.indices, [0, 1, 2, 0, 2, 3])
        XCTAssertEqual(poly.pointScalars["p"] ?? [], [1.5, 2.5, 3.5, 4.5])
        XCTAssertEqual(poly.pointScalars["U"]?[0] ?? -1, 5, accuracy: 1e-6)
    }

    func testBinaryUnstructuredGridReadsVelocityAndPressure() throws {
        var w = BigEndianWriter()
        w.text("# vtk DataFile Version 2.0")
        w.text("internalMesh")
        w.text("BINARY")
        w.text("DATASET UNSTRUCTURED_GRID")
        w.text("POINTS 3 float")
        w.floats([0, 0, 0, 1, 0, 0, 0, 1, 0])
        w.text("CELLS 1 4")
        w.ints([3, 0, 1, 2])
        w.text("CELL_TYPES 1")
        w.ints([5])
        w.text("CELL_DATA 1")
        w.text("FIELD attributes 1")
        w.text("p 1 1 float")
        w.floats([9])
        w.text("POINT_DATA 3")
        w.text("FIELD attributes 2")
        w.text("p 1 3 float")
        w.floats([1, 2, 3])
        w.text("U 3 3 float")
        w.floats([1, 0, 0, 0, 2, 0, 0, 0, 3])

        let field = try VTKLegacyUnstructuredGridReader().parse(data: w.data)
        XCTAssertEqual(field.points.count, 3)
        XCTAssertEqual(field.velocities[1], SIMD3<Float>(0, 2, 0))
        XCTAssertEqual(field.pressures ?? [], [1, 2, 3])
    }

    func testTruncatedBinaryPointsAreReported() {
        var w = BigEndianWriter()
        w.text("# vtk DataFile Version 2.0")
        w.text("partial")
        w.text("BINARY")
        w.text("DATASET UNSTRUCTURED_GRID")
        w.text("POINTS 3 float")
        var partial = w.data
        for v: Float in [0, 0, 0, 1, 0] { withUnsafeBytes(of: v.bitPattern.bigEndian) { partial.append(contentsOf: $0) } }

        XCTAssertThrowsError(try VTKLegacyUnstructuredGridReader().parse(data: partial)) { error in
            XCTAssertEqual(error as? VTKUnstructuredReaderError, .truncatedPoints(expectedValues: 9, actualValues: 5))
        }
    }

    func testASCIIScannerParsesExponentsSignsAndSpecialValues() {
        var scanner = VTKLegacyScanner(text: "1.5e-3 -2 +3.25E+02\t.5\n-0.0 nan 7e2 NEXT")
        var values: [Float] = []
        let read = scanner.readFloats(count: 10, type: .float32, into: &values)
        XCTAssertEqual(read, 7)
        XCTAssertEqual(values[0], 0.0015, accuracy: 1e-9)
        XCTAssertEqual(values[1], -2)
        XCTAssertEqual(values[2], 325)
        XCTAssertEqual(values[3], 0.5)
        XCTAssertEqual(values[4], 0)
        XCTAssertTrue(values[5].isNaN)
        XCTAssertEqual(values[6], 700)
        XCTAssertEqual(scanner.nextNonEmptyLine(), "NEXT", "the keyword after the data must stay unconsumed")
    }

    func testTitleLineIsNeverTreatedAsKeyword() throws {
        let poly = try VTKLegacyPolyDataReader().parse("""
        # vtk DataFile Version 2.0
        BINARY looking title
        ASCII
        DATASET POLYDATA
        POINTS 3 float
        0 0 0 1 0 0 0 1 0
        POLYGONS 1 4
        3 0 1 2
        """)
        XCTAssertEqual(poly.indices, [0, 1, 2])
    }

    func testVolumeFieldCacheReusesParsedFileUntilItChanges() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("KernfieldVolumeCache-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: folder)
            VTKVolumeFieldCache.shared.removeAll()
        }
        let url = folder.appendingPathComponent("case_10.vtk")
        func volume(_ ux: Int) -> String {
            """
            # vtk DataFile Version 2.0
            volume
            ASCII
            DATASET UNSTRUCTURED_GRID
            POINTS 1 float
            0 0 0
            POINT_DATA 1
            FIELD attributes 1
            U 3 1 float
            \(ux) 0 0
            """
        }
        try volume(1).write(to: url, atomically: true, encoding: .utf8)
        let first = try VTKLegacyUnstructuredGridReader().readVelocityField(from: url)
        XCTAssertEqual(first.velocities.first?.x, 1)
        XCTAssertNotNil(VTKVolumeFieldCache.Key(url: url).flatMap { VTKVolumeFieldCache.shared.value(for: $0) })

        try volume(22).write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(5)], ofItemAtPath: url.path)
        let second = try VTKLegacyUnstructuredGridReader().readVelocityField(from: url)
        XCTAssertEqual(second.velocities.first?.x, 22)
    }

    func testVolumeExportIsBinaryWithASCIIFallback() {
        let binary = OpenFOAMSurfacePreviewPipeline.remoteVolumeFoamToVTKCommand(bootstrap: "true", remoteCase: "/c")
        XCTAssertTrue(binary.contains("foamToVTK -latestTime -fields '(p U wallShearStress)'"))
        XCTAssertFalse(binary.contains("-ascii"))
        let ascii = OpenFOAMSurfacePreviewPipeline.remoteVolumeFoamToVTKCommand(bootstrap: "true", remoteCase: "/c", ascii: true)
        XCTAssertTrue(ascii.contains("foamToVTK -latestTime -ascii -fields '(p U wallShearStress)'"))
    }

    func testBinaryHeaderDetection() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("kf-\(UUID().uuidString).vtk")
        defer { try? FileManager.default.removeItem(at: url) }
        try "# vtk DataFile Version 2.0\nt\nBINARY\nDATASET UNSTRUCTURED_GRID\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertTrue(OpenFOAMStreamlinesPipeline.isBinaryVTK(url))
        try "# vtk DataFile Version 2.0\nt\nASCII\nDATASET UNSTRUCTURED_GRID\n".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertFalse(OpenFOAMStreamlinesPipeline.isBinaryVTK(url))
    }

    // MARK: Working copy on the VM disk

    func testSolverWorkingCopyKeepsLogsAndPIDInSharedFolder() {
        let command = OpenFOAMSolverPipeline.remoteSolverCommand(
            bootstrap: "source /opt/openfoam13/etc/bashrc",
            solver: "simpleFoam",
            remoteCase: "/home/ubuntu/Kernfield-mac/case",
            logFileName: "log.simpleFoam",
            pidFileName: ".kernfield.simpleFoam.pid",
            usesWorkingCopy: true
        )
        XCTAssertTrue(command.contains("kf_src='/home/ubuntu/Kernfield-mac/case'"))
        XCTAssertTrue(command.contains("${KERNFIELD_WORKING_COPY:-1}"))
        XCTAssertTrue(command.contains(">\"$kf_src\"/'log.simpleFoam' 2>&1"))
        XCTAssertTrue(command.contains("echo $! >\"$kf_src\"/'.kernfield.simpleFoam.pid'"))
        XCTAssertTrue(command.contains("kf_leave || {"))
        XCTAssertTrue(command.contains("-newer"))
        XCTAssertFalse(command.contains("| tee"))

        let inPlace = OpenFOAMSolverPipeline.remoteSolverCommand(
            bootstrap: "true", solver: "simpleFoam", remoteCase: "/c",
            logFileName: "log.simpleFoam", pidFileName: ".kernfield.simpleFoam.pid"
        )
        XCTAssertTrue(inPlace.contains("${KERNFIELD_WORKING_COPY:-0}"))
    }

    func testSnappyWorkingCopyRestoresDecompositionBeforeCopyBack() {
        let command = OpenFOAMMeshPipeline.remoteParallelSnappyCommand(
            bootstrap: "true",
            remoteCase: "/c",
            logFileName: "log.snappyHexMesh",
            usesWorkingCopy: true
        )
        let restore = command.range(of: "restore_dict; kf_finish \"$ec\"")
        XCTAssertNotNil(restore, "the original decomposeParDict must be back before files are copied")
        XCTAssertFalse(command.contains("trap restore_dict EXIT"))
        XCTAssertTrue(command.contains("cp -p system/decomposeParDict"))
    }

    func testCancelPatternSparesTheRunScript() throws {
        let pattern = OpenFOAMSolverPipeline.solverProcessPattern("simpleFoam")
        let regex = try NSRegularExpression(pattern: pattern)
        func matches(_ commandLine: String) -> Bool {
            regex.firstMatch(in: commandLine, range: NSRange(commandLine.startIndex..., in: commandLine)) != nil
        }
        XCTAssertTrue(matches("simpleFoam -parallel"))
        XCTAssertTrue(matches("/opt/openfoam13/platforms/bin/simpleFoam -parallel"))
        XCTAssertFalse(matches("bash -lc source x; stdbuf -oL -eL simpleFoam -parallel"))
        XCTAssertFalse(matches("simpleFoamX"))
    }

    func testWorkingCopySettingDefaultsToOn() {
        let defaults = makeTemporaryDefaults("workingCopy")
        XCTAssertTrue(ComputeSettings(defaults: defaults).usesVMLocalWorkingCopy)
        ComputeSettings(defaults: defaults).usesVMLocalWorkingCopy = false
        XCTAssertFalse(ComputeSettings(defaults: defaults).usesVMLocalWorkingCopy)
    }
}
