import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class KernfieldWindowFramesTests: XCTestCase {
    private let laptop = CGRect(x: 0, y: 0, width: 1_512, height: 944)       // 14" MBP minus menu bar
    private let studio = CGRect(x: 0, y: 0, width: 2_560, height: 1_415)
    private let small = CGRect(x: 0, y: 0, width: 1_280, height: 775)
    private let secondary = CGRect(x: 1_512, y: -200, width: 1_920, height: 1_055)

    func testDefaultFrameUsesMinimumOnLaptopAndIsCentred() {
        let frame = KernfieldWindowFrames.defaultFrame(visible: laptop)
        XCTAssertEqual(frame.width, 1_331)   // 88 % of 1512
        XCTAssertEqual(frame.height, 831)    // 88 % of 944
        XCTAssertEqual(frame.midX, laptop.midX, accuracy: 1)
        XCTAssertEqual(frame.midY, laptop.midY, accuracy: 1)
        XCTAssertTrue(laptop.contains(frame))
    }

    func testDefaultFrameScalesOnLargeScreen() {
        let frame = KernfieldWindowFrames.defaultFrame(visible: studio)
        XCTAssertEqual(frame.size, CGSize(width: 2_253, height: 1_245))
        XCTAssertTrue(studio.contains(frame))
    }

    func testDefaultFrameNeverExceedsSmallScreen() {
        let frame = KernfieldWindowFrames.defaultFrame(visible: small)
        XCTAssertEqual(frame.width, 1_280)
        XCTAssertEqual(frame.height, 775)
        XCTAssertEqual(frame, small)
    }

    func testDefaultFrameOnOffsetSecondaryScreen() {
        let frame = KernfieldWindowFrames.defaultFrame(visible: secondary)
        XCTAssertTrue(secondary.contains(frame))
        XCTAssertEqual(frame.midX, secondary.midX, accuracy: 1)
    }

    func testCADFrameGrowsTowardsFullScreenAndNeverShrinks() {
        let current = CGRect(x: 100, y: 80, width: 1_140, height: 760)
        let cad = KernfieldWindowFrames.cadFrame(current: current, visible: laptop)
        XCTAssertEqual(cad.size, CGSize(width: 1_452, height: 906))
        XCTAssertTrue(laptop.contains(cad))

        let alreadyHuge = laptop
        XCTAssertEqual(KernfieldWindowFrames.cadFrame(current: alreadyHuge, visible: laptop).size, laptop.size)
    }

    func testRestoreReturnsExactPreStudioFrame() {
        let pre = CGRect(x: 90, y: 57, width: 1_331, height: 831)
        let applied = KernfieldWindowFrames.cadFrame(current: pre, visible: laptop)
        let restored = KernfieldWindowFrames.restoreFrame(preStudio: pre, applied: applied, current: applied, screens: [laptop])
        XCTAssertEqual(restored, pre)
    }

    func testRestoreSkippedWhenUserResizedDuringStudio() {
        let pre = CGRect(x: 90, y: 57, width: 1_331, height: 831)
        let applied = KernfieldWindowFrames.cadFrame(current: pre, visible: laptop)
        var resized = applied
        resized.size.width -= 200
        XCTAssertNil(KernfieldWindowFrames.restoreFrame(preStudio: pre, applied: applied, current: resized, screens: [laptop]))
        XCTAssertNil(KernfieldWindowFrames.restoreFrame(preStudio: pre, applied: nil, current: applied, screens: [laptop]))
    }

    func testRestoreWithinToleranceStillRestores() {
        let pre = CGRect(x: 90, y: 57, width: 1_331, height: 831)
        let applied = CGRect(x: 30, y: 19, width: 1_452, height: 906)
        let nudged = applied.offsetBy(dx: 2, dy: -1)
        XCTAssertEqual(KernfieldWindowFrames.restoreFrame(preStudio: pre, applied: applied, current: nudged, screens: [laptop]), pre)
    }

    func testRestoreKeepsFrameOnItsOriginalScreen() {
        let pre = CGRect(x: 1_700, y: -100, width: 1_400, height: 900)
        let applied = CGRect(x: 1_550, y: -180, width: 1_843, height: 1_013)
        let restored = KernfieldWindowFrames.restoreFrame(preStudio: pre, applied: applied, current: applied, screens: [secondary, laptop])
        XCTAssertEqual(restored, pre)
    }

    func testRestoreClampsWhenOriginalScreenIsGone() {
        let pre = CGRect(x: 3_000, y: 0, width: 1_400, height: 900)   // screen disconnected
        let applied = CGRect(x: 30, y: 19, width: 1_452, height: 906)
        let restored = KernfieldWindowFrames.restoreFrame(preStudio: pre, applied: applied, current: applied, screens: [laptop])
        XCTAssertNotNil(restored)
        XCTAssertTrue(laptop.contains(restored!))
        XCTAssertEqual(restored?.size, CGSize(width: 1_400, height: 900))
    }

    func testUndersizedDetectsOldCrampedDefault() {
        XCTAssertTrue(KernfieldWindowFrames.isUndersized(CGRect(x: 0, y: 0, width: 1_140, height: 760), visible: laptop))
        XCTAssertFalse(KernfieldWindowFrames.isUndersized(KernfieldWindowFrames.defaultFrame(visible: laptop), visible: laptop))
    }
}
