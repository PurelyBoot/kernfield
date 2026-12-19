//
//  CFDDomainOrientationTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//
//  Flow direction + up direction fix the external-flow domain: inlet behind
//  the flow arrow, outlet in front of its tip, floor/ceiling normal to up and
//  sides normal to the remaining axis, for every flow direction.
//

import XCTest
import SceneKit
import simd
@testable import Kernfield___Open_Engineering_Workbench

final class CFDDomainOrientationTests: XCTestCase {
    /// Body with a different extent along each axis, away from the origin.
    private let body = STLBoundingBox(minX: 100, maxX: 500, minY: -50, maxY: 150, minZ: 20, maxZ: 120)

    private var allPairs: [(CFDFlowDirection, CFDUpDirection)] {
        CFDFlowDirection.allCases.flatMap { flow in CFDUpDirection.options(for: flow).map { (flow, $0) } }
    }

    // MARK: Up direction

    func testUpOptionsAreTheFourDirectionsNormalToTheFlow() {
        for flow in CFDFlowDirection.allCases {
            let options = CFDUpDirection.options(for: flow)
            XCTAssertEqual(options.count, 4, flow.rawValue)
            XCTAssertEqual(options.first, .automatic(for: flow))
            XCTAssertTrue(options.allSatisfy { $0.axis != flow.axis }, flow.rawValue)
        }
        XCTAssertEqual(CFDUpDirection.automatic(for: .plusX), .plusZ)
        XCTAssertEqual(CFDUpDirection.automatic(for: .minusZ), .plusY)
        XCTAssertEqual(CFDUpDirection.plusZ.resolved(for: .plusZ), .plusY)
        XCTAssertEqual(CFDUpDirection.minusY.floorPatch, "ymax")
        XCTAssertEqual(CFDUpDirection.minusY.ceilingPatch, "ymin")
    }

    func testChangingTheFlowKeepsUpNormalToIt() {
        var settings = CFDAnalysisSettings.standard
        settings.upDirection = .plusY
        settings.setFlowDirection(.minusZ)
        XCTAssertEqual(settings.upDirection, .plusY, "still normal to the flow: kept")
        settings.setFlowDirection(.plusY)
        XCTAssertEqual(settings.upDirection, .plusZ, "along the flow: back to the automatic direction")
        // A stale stored value never reaches the domain.
        settings.flowDirection = .plusZ
        XCTAssertEqual(settings.effectiveUpDirection, .plusY)
    }

    // MARK: Domain extents

    func testDomainFollowsFlowAndUpForEveryDirection() {
        var sizing = CFDDomainSizing()
        sizing.upstreamFactor = 2
        sizing.downstreamFactor = 5
        sizing.sideFactor = 1.5
        sizing.verticalFactor = 3
        sizing.groundTopFactor = 4
        let low = [body.minX, body.minY, body.minZ], high = [body.maxX, body.maxY, body.maxZ]
        for (flow, up) in allPairs {
            let frame = CFDFlowFrame(flowDirection: flow, upDirection: up)
            XCTAssertEqual(Set([frame.streamAxis, frame.normalAxis, frame.spanAxis]), [0, 1, 2])
            let label = "\(flow.rawValue) up \(up.rawValue)"
            for ground in CFDGroundMode.allCases {
                let d = DomainCalculator.calculate(for: body, flowDirection: flow, upDirection: up, groundMode: ground, sizing: sizing)
                func lo(_ a: Int) -> Double { d.lower(a) }
                func hi(_ a: Int) -> Double { d.upper(a) }
                func extent(_ a: Int) -> Double { high[a] - low[a] }

                // Inlet behind the arrow, outlet in front of its tip.
                let s = frame.streamAxis
                let inletGap = flow.sign > 0 ? low[s] - lo(s) : hi(s) - high[s]
                let outletGap = flow.sign > 0 ? hi(s) - high[s] : low[s] - lo(s)
                XCTAssertEqual(inletGap, 2 * extent(s), accuracy: 1e-9, label)
                XCTAssertEqual(outletGap, 5 * extent(s), accuracy: 1e-9, label)
                XCTAssertEqual(frame.inletPatch, CFDFlowFrame.patchName(axis: s, isMax: flow.sign < 0))

                // Sides: the width clearance on both sides of the span axis.
                let t = frame.spanAxis
                XCTAssertEqual(low[t] - lo(t), 1.5 * extent(t), accuracy: 1e-9, label)
                XCTAssertEqual(hi(t) - high[t], 1.5 * extent(t), accuracy: 1e-9, label)

                // Up axis: symmetric in free stream, floor at the underside with a ground.
                let n = frame.normalAxis
                let below = up.sign > 0 ? low[n] - lo(n) : hi(n) - high[n]
                let above = up.sign > 0 ? hi(n) - high[n] : low[n] - lo(n)
                if ground == .freeFlow {
                    XCTAssertEqual(below, 3 * extent(n), accuracy: 1e-9, label)
                    XCTAssertEqual(above, 3 * extent(n), accuracy: 1e-9, label)
                } else {
                    XCTAssertEqual(below, 0, accuracy: 1e-9, "\(label): floor at the body's underside")
                    XCTAssertEqual(above, 4 * extent(n), accuracy: 1e-9, label)
                }
            }
        }
    }

    func testDefaultUpKeepsTheEarlierZUpLayout() {
        let domain = DomainCalculator.calculate(for: body, flowDirection: .plusX, groundMode: .fixedGround)
        XCTAssertEqual(domain.minZ, body.minZ)
        XCTAssertEqual(domain.maxZ, body.maxZ + 4 * 100, accuracy: 1e-9)
        XCTAssertEqual(domain.minX, body.minX - 3 * 400, accuracy: 1e-9)
        XCTAssertEqual(domain.maxX, body.maxX + 8 * 400, accuracy: 1e-9)
        XCTAssertEqual(domain, DomainCalculator.calculate(for: body, flowDirection: .plusX, upDirection: .plusZ, groundMode: .fixedGround))
    }

    // MARK: Patches

    func testPatchRolesForEveryFlowAndUp() {
        for (flow, up) in allPairs {
            var settings = CFDAnalysisSettings.standard
            settings.setFlowDirection(flow)
            settings.upDirection = up
            settings.groundMode = .fixedGround
            let roles = Dictionary(uniqueKeysWithValues: settings.domainPatchRoles.map { ($0.patch, $0.role) })
            let frame = CFDFlowFrame(flowDirection: flow, upDirection: up)
            let label = "\(flow.rawValue) up \(up.rawValue)"
            XCTAssertEqual(roles[frame.inletPatch], .inlet, label)
            XCTAssertEqual(roles[frame.outletPatch], .outlet, label)
            XCTAssertEqual(roles[up.floorPatch], .ground, label)
            XCTAssertEqual(roles[up.ceilingPatch], .ceiling, label)
            XCTAssertEqual(roles.values.filter { $0 == .side }.count, 2, label)
            XCTAssertEqual(settings.groundPatchName, up.floorPatch)
            XCTAssertEqual(settings.asSimulationSettings().resolvedUpDirection, up)
            XCTAssertEqual(CaseBuilder().groundPatchName(for: settings.asSimulationSettings()), up.floorPatch, label)

            // Half model: the plane is a side face (parallel to flow and up).
            settings.usesSymmetryPlane = true
            let half = CFDSymmetryPlane.patchName(flowDirection: flow, upDirection: up)
            XCTAssertEqual(half, CFDFlowFrame.patchName(axis: frame.spanAxis, isMax: false), label)
            XCTAssertEqual(settings.domainPatchRoles.first { $0.patch == half }?.role, .symmetry, label)
            XCTAssertTrue(settings.symmetryPatchNames.contains(half), label)
            XCTAssertFalse(settings.symmetryPatchNames.contains(up.floorPatch), label)
        }
    }

    func testFlowAlongZHasAGround() {
        // Earlier versions dropped the ground for flow along Z (zmin was the inlet).
        var settings = CFDAnalysisSettings.standard
        settings.setFlowDirection(.plusZ)
        settings.groundMode = .fixedGround
        XCTAssertEqual(settings.groundPatchName, "ymin")
        XCTAssertEqual(CaseBuilder().groundPatchName(for: settings.asSimulationSettings()), "ymin")
        let domain = DomainCalculator.calculate(for: body, flowDirection: .plusZ, groundMode: .fixedGround)
        XCTAssertEqual(domain.minY, body.minY)
        XCTAssertLessThan(domain.minZ, body.minZ, "the inlet still has its upstream clearance")
    }

    func testForceDirectionsFollowUp() {
        let builder = CaseBuilder()
        var d = builder.forceCoefficientDirections(for: .plusX, up: .plusZ)
        XCTAssertEqual(d.dragDir, "(1 0 0)")
        XCTAssertEqual(d.liftDir, "(0 0 1)")
        XCTAssertEqual(d.pitchAxis, "(0 1 0)")
        d = builder.forceCoefficientDirections(for: .plusX, up: .plusY)
        XCTAssertEqual(d.liftDir, "(0 1 0)")
        XCTAssertEqual(d.pitchAxis, "(0 0 1)")
        d = builder.forceCoefficientDirections(for: .minusZ, up: .minusX)
        XCTAssertEqual(d.dragDir, "(0 0 -1)")
        XCTAssertEqual(d.liftDir, "(-1 0 0)")
        XCTAssertEqual(d.pitchAxis, "(0 1 0)")
        // Default (automatic) up keeps the earlier coefficients.
        d = builder.forceCoefficientDirections(for: .plusZ, up: .automatic(for: .plusZ))
        XCTAssertEqual(d.liftDir, "(0 1 0)")
        XCTAssertEqual(d.pitchAxis, "(1 0 0)")
    }

    func testPlanformAreaIsSeenAlongUp() {
        // Flow +X: planform = length × span; with up +Y the span is Z.
        XCTAssertEqual(ReferenceAreaCalculator.planformArea(for: body, flowDirection: .plusX, upDirection: .plusZ), 0.4 * 0.2, accuracy: 1e-12)
        XCTAssertEqual(ReferenceAreaCalculator.planformArea(for: body, flowDirection: .plusX, upDirection: .plusY), 0.4 * 0.1, accuracy: 1e-12)
    }

    func testGroundContactRaisesTheFloorForAnyUp() throws {
        let domain = DomainCalculator.calculate(for: body, flowDirection: .plusX, upDirection: .minusY, groundMode: .fixedGround)
        XCTAssertEqual(domain.maxY, body.maxY, "floor of a -Y up domain is ymax")
        let contact = try XCTUnwrap(CaseBuilder.groundContactDomain(domain, body: body, up: .minusY, cellSize: 16))
        XCTAssertEqual(contact.depth, 1, accuracy: 1e-12)
        XCTAssertEqual(contact.domain.maxY, body.maxY - 1, accuracy: 1e-12)
        XCTAssertEqual(contact.domain.minY, domain.minY)
        XCTAssertNil(CaseBuilder.groundContactDomain(domain, body: body, up: .plusY, cellSize: 16), "ymin is not on the body")
    }

    // MARK: Case files

    func testYUpVehicleCaseWritesGroundAtYmin() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("kf-orient-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        // A Y-up CAD export: height along Y, width along Z.
        let car = STLBoundingBox(minX: 0, maxX: 4000, minY: 0, maxY: 1400, minZ: -900, maxZ: 900)
        let stl = root.appendingPathComponent("body.stl")
        try CFDSymmetryAndRichardsonTests.boxSTL(car).write(to: stl, atomically: true, encoding: .utf8)
        var settings = CFDAnalysisSettings.standard
        settings.setFlowDirection(.plusX)
        settings.upDirection = .plusY
        settings.groundMode = .fixedGround
        let domain = DomainCalculator.calculate(
            for: car, flowDirection: .plusX, upDirection: .plusY, groundMode: .fixedGround, sizing: settings.domainSizing)
        XCTAssertEqual(domain.minY, car.minY)
        XCTAssertEqual(domain.minZ, car.minZ - 3 * 1800, accuracy: 1e-9, "side factor scales the Z width")
        let caseURL = try CaseBuilder().createCase(
            caseName: "yup", macOpenFOAMPath: root.path, stlPath: stl.path,
            settings: settings.asSimulationSettings(), domain: domain, boundingBox: car)
        func read(_ path: String) throws -> String {
            try String(contentsOf: caseURL.appendingPathComponent(path), encoding: .utf8)
        }
        func entry(_ patch: String, in text: String) throws -> Substring {
            let range = try XCTUnwrap(text.range(of: "\(patch)\n"), patch)
            let rest = text[range.lowerBound...]
            return rest[..<(rest.firstIndex(of: "}") ?? rest.endIndex)]
        }
        let u = try read("0/U")
        XCTAssertTrue(try entry("ymin", in: u).contains("noSlip"), "ground wall at the floor")
        XCTAssertTrue(try entry("zmin", in: u).contains("slip"))
        XCTAssertFalse(try entry("zmin", in: u).contains("noSlip"), "zmin is a side face now")
        let blockMesh = try read("system/blockMeshDict")
        XCTAssertTrue(try entry("ymin", in: blockMesh).contains("wall"))
        let metadata = try XCTUnwrap(OpenFOAMStreamlinesPipeline.loadCaseMetadata(casePath: caseURL.path))
        XCTAssertEqual(metadata.upDirection, "+Y")
        var restored = CFDAnalysisSettings.standard
        restored.applyCaseMetadata(metadata)
        XCTAssertEqual(restored.effectiveUpDirection, .plusY)
    }

    // MARK: Persistence

    func testUpDirectionRoundTripsAndOldProjectsUseTheAutomaticOne() throws {
        var settings = CFDAnalysisSettings.standard
        settings.setFlowDirection(.minusY)
        settings.upDirection = .minusX
        let data = try JSONEncoder().encode(settings)
        XCTAssertEqual(try JSONDecoder().decode(CFDAnalysisSettings.self, from: data).upDirection, .minusX)

        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "upDirection")
        object["flowDirection"] = "+Z"
        let legacy = try JSONDecoder().decode(CFDAnalysisSettings.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertEqual(legacy.upDirection, .plusY)
    }

    // MARK: Preview

    func testPreviewScreenUpIsTheUpDirection() {
        for (flow, up) in allPairs {
            let aligned = PreviewCameraFit.flowAligned(.isometric, flow: flow, up: up)
            let v = up.unitVector
            XCTAssertEqual(aligned.up.x, CGFloat(v.0), accuracy: 1e-6)
            XCTAssertEqual(aligned.up.y, CGFloat(v.1), accuracy: 1e-6)
            XCTAssertEqual(aligned.up.z, CGFloat(v.2), accuracy: 1e-6)
        }
    }
}
