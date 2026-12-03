//
//  BoxChannelEditingTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Boundary editor draft (all six faces, multi-selection, normal speeds,
//  per-face validation) and the geometry behind the 3D box preview.
//

import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

@MainActor
final class BoxChannelEditingTests: XCTestCase {
    // MARK: Draft

    func testDuctInletOpensWithNormalSpeed() {
        let settings = CFDBoxChannelSettings(preset: .duct)
        let draft = CFDBoxBoundaryDraft(settings: settings, faces: [.xMin])
        XCTAssertEqual(draft.boundary.kind, .inlet)
        XCTAssertTrue(draft.usesNormalSpeed)
        XCTAssertEqual(draft.normalSpeed, 1, accuracy: 1e-12)
        XCTAssertFalse(draft.selectionWasMixed)
        XCTAssertTrue(draft.errors(in: settings, faces: [.xMin]).isEmpty)
    }

    func testEveryFaceCanBecomeInletWithItsOwnInwardNormal() {
        let settings = CFDBoxChannelSettings(preset: .duct)
        for face in CFDBoxFace.allCases {
            var draft = CFDBoxBoundaryDraft(settings: settings, faces: [face])
            draft.setKind(.inlet)
            draft.boundary.velocityCondition = .fixedValue
            draft.boundary.pressureCondition = .zeroGradient
            draft.usesNormalSpeed = true
            draft.normalSpeed = 2
            let next = draft.applied(to: settings, faces: [face])
            XCTAssertEqual(next.boundary(face).kind, .inlet, "\(face)")
            XCTAssertEqual(next.boundary(face).velocity, face.inwardNormal.scaled(2), "\(face)")
            XCTAssertTrue(next.validationErrors(for: face).isEmpty, "\(face): \(next.validationErrors(for: face))")
        }
    }

    func testMultiSelectionInletGivesEachFaceItsNormal() {
        let settings = CFDBoxChannelSettings(preset: .duct)
        let faces: Set<CFDBoxFace> = [.xMin, .yMin, .zMax]
        var draft = CFDBoxBoundaryDraft(settings: settings, faces: faces)
        XCTAssertTrue(draft.selectionWasMixed)
        draft.setKind(.inlet)
        draft.normalSpeed = 0.5
        XCTAssertTrue(draft.errors(in: settings, faces: faces).isEmpty)
        let next = draft.applied(to: settings, faces: faces)
        XCTAssertEqual(next.boundary(.xMin).velocity, CFDVector3(x: 0.5))
        XCTAssertEqual(next.boundary(.yMin).velocity, CFDVector3(y: 0.5))
        XCTAssertEqual(next.boundary(.zMax).velocity, CFDVector3(z: -0.5))
        XCTAssertEqual(next.boundary(.xMax), settings.boundary(.xMax), "Unselected faces stay unchanged")
    }

    func testOutletNormalSpeedPointsOutOfTheBox() {
        let settings = CFDBoxChannelSettings(preset: .duct)
        var draft = CFDBoxBoundaryDraft(settings: settings, faces: [.xMax])
        XCTAssertEqual(draft.boundary.kind, .outlet)
        draft.boundary.velocityCondition = .fixedValue
        draft.boundary.pressureCondition = .zeroGradient
        draft.usesNormalSpeed = true
        draft.normalSpeed = 3
        let next = draft.applied(to: settings, faces: [.xMax])
        XCTAssertEqual(next.boundary(.xMax).velocity, CFDVector3(x: 3))
        XCTAssertTrue(next.validationErrors(for: .xMax).isEmpty)
    }

    func testNonNormalVelocityKeepsVectorEditing() {
        var settings = CFDBoxChannelSettings(preset: .duct)
        settings.setBoundary(.velocityInlet(CFDVector3(x: 1, y: 0.2)), for: [.xMin])
        let draft = CFDBoxBoundaryDraft(settings: settings, faces: [.xMin])
        XCTAssertFalse(draft.usesNormalSpeed)
        XCTAssertEqual(draft.boundary(for: .xMin).velocity, CFDVector3(x: 1, y: 0.2))
    }

    func testZeroNormalSpeedIsReported() {
        let settings = CFDBoxChannelSettings(preset: .duct)
        var draft = CFDBoxBoundaryDraft(settings: settings, faces: [.xMin])
        draft.normalSpeed = 0
        XCTAssertFalse(draft.errors(in: settings, faces: [.xMin]).isEmpty)
    }

    func testMovingWallIsValidatedOnEverySelectedFaceNotOnlyTheFirst() {
        let settings = CFDBoxChannelSettings(preset: .duct)
        var draft = CFDBoxBoundaryDraft(settings: settings, faces: [.yMax, .xMax])
        draft.setKind(.movingWall)
        draft.boundary.velocity = CFDVector3(x: 1)
        // Tangential on Y max, but normal to X max (sorted first is X max).
        let errors = draft.errors(in: settings, faces: [.yMax, .xMax])
        XCTAssertEqual(errors.count, 1)
        XCTAssertTrue(errors[0].hasPrefix(CFDBoxFace.xMax.title))
        XCTAssertTrue(draft.errors(in: settings, faces: [.yMax, .zMin]).isEmpty)
    }

    func testModelAppliesDraftAndClosesEditor() {
        let model = WorkbenchModel(computeSettings: ComputeSettings(defaults: UserDefaults(suiteName: "boxEditing-\(UUID().uuidString)")!))
        model.selectCFDCaseKind(.boxChannel)
        model.openBoxChannelEditor()
        XCTAssertFalse(model.cfdBoxChannelEditorPresented, "No selection, no editor")

        model.cfdBoxChannelSelectedFaces = [.xMax, .yMin]
        model.openBoxChannelEditor()
        XCTAssertTrue(model.cfdBoxChannelEditorPresented)
        var draft = CFDBoxBoundaryDraft(settings: model.cfdSettings.boxChannel, faces: model.cfdBoxChannelSelectedFaces)
        draft.setKind(.slip)
        model.applyBoxChannelDraft(draft, to: model.cfdBoxChannelSelectedFaces)
        XCTAssertFalse(model.cfdBoxChannelEditorPresented)
        XCTAssertEqual(model.cfdSettings.boxChannel.boundary(.xMax).kind, .slip)
        XCTAssertEqual(model.cfdSettings.boxChannel.boundary(.yMin).kind, .slip)

        model.openBoxChannelEditor()
        model.selectCFDCaseKind(.externalFlow)
        XCTAssertFalse(model.cfdBoxChannelEditorPresented)
        XCTAssertTrue(model.cfdBoxChannelSelectedFaces.isEmpty)
    }

    // MARK: Selection and scene geometry

    func testToggleAndNodeNamesCoverAllSixFaces() {
        var selection: Set<CFDBoxFace> = []
        for face in CFDBoxFace.allCases {
            XCTAssertEqual(CFDBoxFace(sceneNodeName: face.sceneNodeName), face)
            selection = selection.toggling(face)
        }
        XCTAssertEqual(selection, Set(CFDBoxFace.allCases))
        XCTAssertEqual(selection.toggling(.xMin), Set(CFDBoxFace.allCases).subtracting([.xMin]))
        XCTAssertNil(CFDBoxFace(sceneNodeName: "box-edge.xMin"))
        XCTAssertNil(CFDBoxFace(sceneNodeName: "box-face.nope"))
    }

    func testFaceQuadsLieOnTheirPlaneAndFaceOutwards() {
        var settings = CFDBoxChannelSettings()
        settings.sizeMillimetres = CFDVector3(x: 100, y: 20, z: 10)
        let geometry = CFDBoxSceneGeometry(settings: settings)
        for face in CFDBoxFace.allCases {
            let c = geometry.corners(of: face)
            XCTAssertEqual(c.count, 4)
            let plane = face.isMaxSide ? geometry.size[face.axis] : 0
            for p in c { XCTAssertEqual(p[face.axis], plane, accuracy: 1e-9, "\(face)") }
            let n = SIMD3<Double>(face.outwardNormal.x, face.outwardNormal.y, face.outwardNormal.z)
            XCTAssertGreaterThan(simd_dot(simd_cross(c[1] - c[0], c[2] - c[0]), n), 0, "\(face) winding")
            let centre = geometry.center(of: face)
            XCTAssertGreaterThan(simd_dot(centre - geometry.center, n), 0, "\(face) centre outside")
        }
    }

    func testGridLinesMatchCellCountsAndAreThinned() {
        var settings = CFDBoxChannelSettings()
        settings.sizeMillimetres = CFDVector3(x: 100, y: 20, z: 20)
        let geometry = CFDBoxSceneGeometry(settings: settings)
        XCTAssertEqual(geometry.gridLines(on: .zMin, cells: [50, 10, 10]).count, 49 + 9)
        XCTAssertEqual(geometry.gridLines(on: .xMin, cells: [50, 10, 4]).count, 9 + 3)
        XCTAssertTrue(geometry.gridLines(on: .xMax, cells: [50, 1, 1]).isEmpty)
        let fine = geometry.gridLines(on: .zMax, cells: [2_000, 2_000, 1])
        XCTAssertLessThanOrEqual(fine.count, 2 * CFDBoxSceneGeometry.maximumGridLinesPerAxis)
        XCTAssertGreaterThan(fine.count, 0)
        for (a, b) in geometry.gridLines(on: .yMax, cells: [10, 4, 5]) {
            XCTAssertEqual(a.y, 20, accuracy: 1e-9)
            XCTAssertEqual(b.y, 20, accuracy: 1e-9)
        }
    }
}

@MainActor
final class BoxChannelFacePickTests: XCTestCase {
    func testClickPicksFrontFaceAndOptionClickTheOneBehind() {
        XCTAssertEqual(BoxChannelFacePick.choose(from: [.xMin, .xMin, .xMax], behind: false), .xMin)
        XCTAssertEqual(BoxChannelFacePick.choose(from: [.xMin, .xMin, .xMax], behind: true), .xMax)
        XCTAssertEqual(BoxChannelFacePick.choose(from: [.zMax], behind: true), .zMax)
        XCTAssertNil(BoxChannelFacePick.choose(from: [], behind: false))
    }

    func testHomeViewSeesTheInletEndOfALongDuct() {
        // The home camera looks from the X-min (inlet) side, the front and above.
        let d = simd_normalize(BoxChannelFacePick.homeDirection)
        XCTAssertLessThan(d.x, -0.5)
        XCTAssertLessThan(d.y, 0)
        XCTAssertGreaterThan(d.z, 0)
    }
}
