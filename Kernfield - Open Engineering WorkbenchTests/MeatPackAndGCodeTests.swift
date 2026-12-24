//
//  MeatPackDecoderTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class HeatshrinkDecoderTests: XCTestCase {
    private var packedABABAB: Data {
        let bits = "1010000011010000100000000000010011"
        var packed = Data()
        for start in stride(from: 0, to: bits.count, by: 8) {
            let chunk = String(bits.dropFirst(start).prefix(8))
            packed.append(UInt8(chunk.padding(toLength: 8, withPad: "0", startingAt: 0), radix: 2)!)
        }
        return packed
    }

    func testBackreferenceDistanceAndPadding() throws {
        // Literal A, literal B, then four bytes from two bytes back: ABABAB.
        let output = try HeatshrinkDecoder.decode(packedABABAB, windowBits: 11, expectedSize: 6)
        XCTAssertEqual(String(decoding: output, as: UTF8.self), "ABABAB")
    }

    func testBgcodeBlockUsesDeclaredUncompressedSize() throws {
        var file = Data("GCDE".utf8)
        func appendU16(_ value: UInt16) { file.append(UInt8(value & 0xff)); file.append(UInt8(value >> 8)) }
        func appendU32(_ value: UInt32) {
            for shift in stride(from: 0, to: 32, by: 8) { file.append(UInt8((value >> shift) & 0xff)) }
        }
        appendU32(1) // file version
        appendU16(0) // no checksums
        appendU16(1) // G-code block
        appendU16(2) // heatshrink 11/4
        appendU32(6) // uncompressed size
        appendU32(UInt32(packedABABAB.count))
        appendU16(0) // plain ASCII
        file.append(packedABABAB)
        XCTAssertEqual(try BgcodeDecoder.decode(data: file).gcodeASCII, "ABABAB")
    }
}

final class MeatPackAndGCodeTests: XCTestCase {
    func testMeatPackRoundTripSimpleDigits() {
        // Pack "G1" manually: G=13, 1=1 → byte = 13 | (1<<4) = 0x1D
        // But packing must be enabled with FF FF FB first.
        var data = Data([0xFF, 0xFF, 0xFB])
        // '1' and '2' → codes 1 and 2 → 0x21
        data.append(0x21)
        data.append(contentsOf: [0xFF, 0xFF, 0xF9])
        let text = MeatPackDecoder.decode(data)
        XCTAssertTrue(text.contains("12"), text)
    }

    func testMeatPackSpaceAndNoSpacesMode() {
        XCTAssertEqual(MeatPackDecoder.decode(Data([0xFF, 0xFF, 0xFB, 0x1B])), " 1")
        XCTAssertEqual(MeatPackDecoder.decode(Data([0xFF, 0xFF, 0xFB, 0xFF, 0xFF, 0xF7, 0x1B])), "E1")
    }

    func testGCodeReconstructorFindsExtrusionBox() throws {
        let gcode = """
        G90
        M82
        G1 X0 Y0 Z0.2 F1200
        G1 X10 Y0 E1
        G1 X10 Y10 E2
        G1 X0 Y10 E3
        G1 X0 Y0 E4
        """
        let result = try GCodeToolpathReconstructor.reconstruct(
            gcode: gcode,
            nozzleDiameterMm: 0.4,
            layerHeightMm: 0.2,
            maxCellsPerAxis: 48
        )
        XCTAssertGreaterThan(result.extrusionSegmentCount, 0)
        XCTAssertEqual(result.excludedSupportSegmentCount, 0)
        XCTAssertGreaterThan(result.solid.solidCellCount, 0)
        XCTAssertGreaterThan(result.mesh.triangleCount, 0)
        XCTAssertGreaterThan(result.mesh.boundingBox.length, 5)
    }

    func testFeatureIsSupportParsesSlicerTags() {
        XCTAssertEqual(GCodeToolpathReconstructor.featureIsSupport(fromComment: ";TYPE:Support material"), true)
        XCTAssertEqual(GCodeToolpathReconstructor.featureIsSupport(fromComment: ";TYPE:Support material interface"), true)
        XCTAssertEqual(GCodeToolpathReconstructor.featureIsSupport(fromComment: "; TYPE:SUPPORT"), true)
        XCTAssertEqual(GCodeToolpathReconstructor.featureIsSupport(fromComment: ";FEATURE:Support"), true)
        XCTAssertEqual(GCodeToolpathReconstructor.featureIsSupport(fromComment: ";TYPE:External perimeter"), false)
        XCTAssertEqual(GCodeToolpathReconstructor.featureIsSupport(fromComment: ";TYPE:Overhang perimeter"), false)
        XCTAssertNil(GCodeToolpathReconstructor.featureIsSupport(fromComment: ";LAYER_CHANGE"))
    }

    func testGCodeReconstructorSkipsSupportMaterial() throws {
        let gcode = """
        G90
        M82
        ;TYPE:External perimeter
        G1 X0 Y0 Z0.2 F1200
        G1 X10 Y0 E1
        G1 X10 Y10 E2
        ;TYPE:Support material
        G1 X20 Y0 E3
        G1 X30 Y0 E4
        G1 X30 Y10 E5
        ;TYPE:Solid infill
        G0 X10 Y10
        G1 X0 Y10 E6
        G1 X0 Y0 E7
        """
        let withoutSupport = try GCodeToolpathReconstructor.reconstruct(
            gcode: gcode,
            nozzleDiameterMm: 0.4,
            layerHeightMm: 0.2,
            maxCellsPerAxis: 48,
            excludeSupportMaterial: true
        )
        let withSupport = try GCodeToolpathReconstructor.reconstruct(
            gcode: gcode,
            nozzleDiameterMm: 0.4,
            layerHeightMm: 0.2,
            maxCellsPerAxis: 48,
            excludeSupportMaterial: false
        )
        XCTAssertEqual(withoutSupport.excludedSupportSegmentCount, 3)
        XCTAssertEqual(withoutSupport.extrusionSegmentCount, withSupport.extrusionSegmentCount - 3)
        XCTAssertLessThan(withoutSupport.mesh.boundingBox.length, withSupport.mesh.boundingBox.length)
    }
}
