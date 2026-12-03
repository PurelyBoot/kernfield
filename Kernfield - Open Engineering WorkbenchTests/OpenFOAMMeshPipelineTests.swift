//
//  OpenFOAMMeshPipelineTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class OpenFOAMMeshPipelineTests: XCTestCase {
    func testRemoteMeshStepCommandDoesNotTeeThroughMultipass() {
        let command = OpenFOAMMeshPipeline.remoteMeshStepCommand(
            bootstrap: "source /opt/openfoam13/etc/bashrc",
            tool: "snappyHexMesh",
            command: "snappyHexMesh -overwrite",
            remoteCase: "/home/ubuntu/Kernfield-mac/case",
            logFileName: "log.snappyHexMesh"
        )

        XCTAssertFalse(command.contains("| tee"), "tee would stream huge logs into the Mac app")
        XCTAssertTrue(command.contains("kf_log=\"$kf_src\"/'log.snappyHexMesh'"))
        XCTAssertTrue(command.contains(">\"$kf_log\" 2>&1"))
        XCTAssertTrue(command.contains("tail -n 30"))
        XCTAssertTrue(command.contains("__KERNFIELD_EXIT__"))
        XCTAssertTrue(command.contains("FoamFile\\n{\\n"), "decomposeParDict needs an OpenFOAM dictionary header")
        XCTAssertTrue(command.contains("object decomposeParDict;"))
    }

    func testCompactFailureOutputTruncates() {
        let long = String(repeating: "x", count: 10_000)
        let compact = OpenFOAMMeshPipeline.compactFailureOutput(long, maxChars: 100)
        XCTAssertLessThanOrEqual(compact.count, 110)
        XCTAssertTrue(compact.hasPrefix("…"))
    }

    func testSnappyLogProgressDetectsPhases() {
        let refine = SnappyHexMeshLogProgress.fraction(fromLogText: "Refinement phase 3\nRefined")
        XCTAssertNotNil(refine)
        XCTAssertGreaterThan(refine!, 0.1)

        let morph = SnappyHexMeshLogProgress.fraction(fromLogText: "Morph iteration 5")
        XCTAssertNotNil(morph)
        XCTAssertGreaterThan(morph!, refine!)

        let layers = SnappyHexMeshLogProgress.fraction(fromLogText: "Layer addition iteration 2\nFinished adding layers")
        XCTAssertNotNil(layers)
        XCTAssertGreaterThan(layers!, 0.9)
    }

    func testProgressETAFormatsRemaining() {
        let started = Date().addingTimeInterval(-100)
        // 50% after 100s → ~100s left
        let line = ComputeProgressETA.statusLine(fraction: 0.5, startedAt: started)
        XCTAssertTrue(line.contains("left"), line)
        XCTAssertEqual(ComputeProgressETA.percentLabel(0.42), "42%")
    }

    func testTruncatedMultipassOutputKeepsTail() {
        let text = "HEAD-" + String(repeating: "a", count: 200) + "-TAIL"
        let out = MultipassComputeBackend.truncatedOutput(text, maxCharacters: 20)
        XCTAssertTrue(out.hasSuffix("-TAIL"))
        XCTAssertTrue(out.hasPrefix("…"))
    }

    func testReadCappedKeepsTrailingBytes() {
        let pipe = Pipe()
        let write = pipe.fileHandleForWriting
        let read = pipe.fileHandleForReading

        let payload = Data(String(repeating: "0123456789", count: 2_000).utf8)
        write.write(payload)
        try? write.close()

        let capped = MultipassProcessRunner.readCapped(from: read, maxBytes: 500)
        XCTAssertGreaterThan(capped.count, 0)
        XCTAssertLessThanOrEqual(capped.count, 500 + 64)
        XCTAssertEqual(capped.suffix(20), payload.suffix(20))
    }

    func testSnappyDistanceBandsScaleToCharacteristicLength() {
        let domain = ComputationalDomain(
            minX: -3570, maxX: 3570,
            minY: -970, maxY: 2690,
            minZ: -525, maxZ: 525
        )
        let bands = OpenFOAMSnappyRefinement.distanceBands(
            characteristicLengthMetres: 1.02,
            domain: domain
        )
        XCTAssertEqual(bands.count, 3)
        XCTAssertLessThan(bands[0].distanceMetres, bands[1].distanceMetres)
        XCTAssertLessThan(bands[1].distanceMetres, bands[2].distanceMetres)
        // Must not use the old fixed 20 m outer shell on a ~8 m domain.
        XCTAssertLessThan(bands[2].distanceMetres, 6.0)
        XCTAssertEqual(bands[0].level, 3)
        XCTAssertEqual(bands[2].level, 1)
    }

    func testSnappyDistanceBandsStayOrderedWithoutDomain() {
        let bands = OpenFOAMSnappyRefinement.distanceBands(
            characteristicLengthMetres: 0.06,
            domain: nil
        )
        XCTAssertEqual(bands.map(\.level), [3, 2, 1])
        XCTAssertLessThan(bands[2].distanceMetres, 1.0)
    }

    func testSurfaceRefinementIsRelativeToBackgroundCellSize() {
        let sizes = OpenFOAMSnappyRefinement.surfaceCellSizeRangeMillimetres(backgroundCellSize: 20)
        XCTAssertEqual(sizes.coarsest, 5, accuracy: 1e-12)
        XCTAssertEqual(sizes.finest, 1.25, accuracy: 1e-12)
    }
}
