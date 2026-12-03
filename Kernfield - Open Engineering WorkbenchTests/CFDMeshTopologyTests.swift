//
//  CFDMeshTopologyTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class CFDMeshTopologyTests: XCTestCase {
    /// Wing-like body: 200 mm chord, 20 mm thick, 400 mm span.
    private let wing = STLBoundingBox(minX: 0, maxX: 200, minY: -200, maxY: 200, minZ: -10, maxZ: 10)

    private func input(
        _ topology: CFDMeshTopology,
        flow: CFDFlowDirection = .plusX,
        ground: CFDGroundMode = .freeFlow,
        body: STLBoundingBox? = nil,
        sizing: CFDDomainSizing = .standard,
        cell: Double = 10
    ) -> CFDMeshTopologyBuilder.Input {
        let body = body ?? wing
        let domain = DomainCalculator.calculate(for: body, flowDirection: flow, groundMode: ground, sizing: sizing)
        return .init(topology: topology, domain: domain, body: body, flowDirection: flow, groundMode: ground, cellSize: cell)
    }

    // MARK: Grading

    func testGradedCellsStartAtCellSizeAndGrowAtMostFourfold() {
        let graded = CFDMeshTopologyBuilder.gradedCells(length: 1_000, first: 10)
        XCTAssertLessThanOrEqual(graded.expansion, 4 + 1e-12)
        XCTAssertGreaterThan(graded.expansion, 1)
        let ratio = pow(graded.expansion, 1 / Double(graded.cells - 1))
        XCTAssertLessThanOrEqual(ratio, 1.2 + 1e-9)
        let first = 1_000 * (ratio - 1) / (pow(ratio, Double(graded.cells)) - 1)
        XCTAssertLessThanOrEqual(first, 10 * 1.05)
        XCTAssertLessThan(graded.cells, 100, "Grading must save cells against 100 uniform cells")
    }

    func testShortIntervalStaysUniform() {
        let graded = CFDMeshTopologyBuilder.gradedCells(length: 12, first: 10)
        XCTAssertEqual(graded.expansion, 1)
        XCTAssertEqual(graded.cells, 2)
    }

    // MARK: H-grid

    private var tallSizing: CFDDomainSizing {
        var sizing = CFDDomainSizing.standard
        sizing.verticalFactor = 20
        sizing.groundTopFactor = 30
        return sizing
    }

    func testHGridIsConsistentAndCheaperThanCartesian() throws {
        let h = try CFDMeshTopologyBuilder.build(input(.hGrid, sizing: tallSizing))
        let cartesian = try CFDMeshTopologyBuilder.build(input(.cartesian, sizing: tallSizing))
        XCTAssertEqual(h.validationErrors(), [])
        XCTAssertEqual(h.blocks.count, 27)
        XCTAssertEqual(h.patches.map(\.name), ["xmin", "xmax", "ymin", "ymax", "zmin", "zmax"])
        XCTAssertLessThan(h.cellCount, cartesian.cellCount)
        XCTAssertEqual(cartesian.blocks.count, 1)
        let text = h.blockMeshDictText()
        XCTAssertTrue(text.contains("Kernfield mesh topology: hGrid"))
        XCTAssertEqual(text.components(separatedBy: "hex (").count - 1, 27)
    }

    func testHGridOnGroundDropsBlocksBelowBodyAndKeepsWallPatch() throws {
        var i = input(.hGrid, ground: .fixedGround, sizing: tallSizing)
        i.wallPatches = ["zmin"]
        let layout = try CFDMeshTopologyBuilder.build(i)
        XCTAssertEqual(layout.validationErrors(), [])
        XCTAssertEqual(layout.blocks.count, 18, "No far-field layer below a body standing on the floor")
        let text = layout.blockMeshDictText()
        XCTAssertEqual(text.components(separatedBy: "type wall;").count - 1, 1, "Only the ground is a wall")
    }

    func testHGridRejectsDomainWithoutFarField() {
        var sizing = CFDDomainSizing.standard
        sizing.upstreamFactor = 0.01; sizing.downstreamFactor = 0.01; sizing.sideFactor = 0.01; sizing.verticalFactor = 0.01
        let check = CFDMeshTopologyBuilder.check(input(.hGrid, sizing: sizing))
        XCTAssertFalse(check.isValid)
        XCTAssertTrue(check.errors.first?.contains("H-grid") == true)
        XCTAssertThrowsError(try CFDMeshTopologyBuilder.build(input(.hGrid, sizing: sizing)))
    }

    func testHGridFacesStayOnNamedDomainBoundaries() throws {
        let i = input(.hGrid, sizing: tallSizing)
        let layout = try CFDMeshTopologyBuilder.build(i)
        XCTAssertEqual(layout.validationErrors(), [])
        for patch in layout.patches {
            let name = patch.name.replacingOccurrences(of: "wall:", with: "")
            let axis = ["x": 0, "y": 1, "z": 2][String(name.prefix(1))]!
            let expected = name.hasSuffix("min") ? i.domain.lower(axis) : i.domain.upper(axis)
            for face in patch.faces {
                XCTAssertTrue(face.allSatisfy { abs(layout.vertices[$0][axis] - expected) < 1e-8 }, "\(name) face lies on the wrong side")
            }
        }
    }

    // MARK: C-grid

    func testCGridIsValidForAllFlowDirections() throws {
        let cube = STLBoundingBox(minX: 0, maxX: 100, minY: 0, maxY: 100, minZ: 0, maxZ: 100)
        for flow in CFDFlowDirection.allCases {
            let i = input(.cGrid, flow: flow, body: cube)
            XCTAssertTrue(CFDMeshTopologyBuilder.check(i).isValid, "flow \(flow.rawValue)")
            let layout = try CFDMeshTopologyBuilder.build(i)
            XCTAssertEqual(layout.validationErrors(), [], "flow \(flow.rawValue)")
            XCTAssertEqual(layout.blocks.count, 7)
            XCTAssertEqual(layout.arcs.count, 6)
            let frame = CFDFlowFrame(flowDirection: flow)
            let inlet = try XCTUnwrap(layout.patches.first { $0.name == frame.inletPatch })
            XCTAssertEqual(inlet.faces.count, 3, "Half circle = three arc faces")
            XCTAssertEqual(layout.patches.first { $0.name == frame.outletPatch }?.faces.count, 3)
            for face in try XCTUnwrap(layout.patches.first { $0.name == frame.outletPatch }).faces {
                let expected = frame.streamSign < 0 ? i.domain.lower(frame.streamAxis) : i.domain.upper(frame.streamAxis)
                XCTAssertTrue(face.allSatisfy { abs(layout.vertices[$0][frame.streamAxis] - expected) < 1e-8 })
            }
            for block in layout.blocks {
                XCTAssertGreaterThan(CFDBlockMeshLayout.signedVolume(block.vertices.map { layout.vertices[$0] }), 0)
            }
        }
    }

    func testCGridArcLiesOnHalfCircleUpstream() throws {
        let i = input(.cGrid)
        let layout = try CFDMeshTopologyBuilder.build(i)
        let g = CFDMeshTopologyBuilder.cGeometry(i)
        for arc in layout.arcs {
            let p = arc.through
            XCTAssertEqual(hypot(p.x - g.centre, p.z - g.midNormal), g.radius, accuracy: 1e-6)
            XCTAssertLessThanOrEqual(p.x, g.centre + 1e-9, "+X flow: arcs are upstream of the centre")
        }
        XCTAssertTrue(layout.blockMeshDictText().contains("arc 3 6"))
    }

    func testCGridRejectsGroundWithMessage() {
        let check = CFDMeshTopologyBuilder.check(input(.cGrid, ground: .movingGround))
        XCTAssertFalse(check.isValid)
        XCTAssertTrue(check.errors.contains { $0.contains("free-stream") })
        XCTAssertThrowsError(try CFDMeshTopologyBuilder.build(input(.cGrid, ground: .fixedGround)))
    }

    func testCGridRejectsShortDomain() {
        var sizing = CFDDomainSizing.standard
        sizing.upstreamFactor = 0.1; sizing.downstreamFactor = 0.1; sizing.verticalFactor = 30
        let check = CFDMeshTopologyBuilder.check(input(.cGrid, sizing: sizing))
        XCTAssertTrue(check.errors.contains { $0.contains("too short") })
    }

    func testCGridRejectsBodyOutsideHalfCircle() {
        // Tall body close to the inlet: corners leave the circle.
        var sizing = CFDDomainSizing.standard
        sizing.upstreamFactor = 0.2; sizing.verticalFactor = 0.3
        let block = STLBoundingBox(minX: 0, maxX: 200, minY: -100, maxY: 100, minZ: -100, maxZ: 100)
        let check = CFDMeshTopologyBuilder.check(input(.cGrid, body: block, sizing: sizing))
        XCTAssertTrue(check.errors.contains { $0.contains("half circle") })
    }

    func testCGridWarnsForBluffBody() {
        let cube = STLBoundingBox(minX: 0, maxX: 100, minY: 0, maxY: 100, minZ: 0, maxZ: 100)
        let check = CFDMeshTopologyBuilder.check(input(.cGrid, body: cube))
        XCTAssertTrue(check.isValid, "\(check.errors)")
        XCTAssertFalse(check.warnings.isEmpty)
    }

    func testInvalidNumericInputsAreRejectedBeforeGeneratingCells() {
        for topology in CFDMeshTopology.allCases {
            var invalid = input(topology)
            invalid.cellSize = .nan
            XCTAssertFalse(CFDMeshTopologyBuilder.check(invalid).isValid)
            XCTAssertThrowsError(try CFDMeshTopologyBuilder.build(invalid))

            invalid = input(topology)
            invalid.domain.maxX = .infinity
            XCTAssertTrue(CFDMeshTopologyBuilder.check(invalid).errors.contains { $0.contains("finite") })
            XCTAssertThrowsError(try CFDMeshTopologyBuilder.build(invalid))

            invalid = input(topology)
            invalid.domain.maxX = invalid.domain.minX
            XCTAssertFalse(CFDMeshTopologyBuilder.check(invalid).isValid)
            XCTAssertThrowsError(try CFDMeshTopologyBuilder.build(invalid))

            invalid = input(topology)
            invalid.cellSize = 1e-6
            XCTAssertTrue(CFDMeshTopologyBuilder.check(invalid).errors.contains { $0.contains("10,000") })
            XCTAssertThrowsError(try CFDMeshTopologyBuilder.build(invalid))
        }
    }

    // MARK: Layout validation

    func testValidatorDetectsMismatchedCellCounts() throws {
        var layout = try CFDMeshTopologyBuilder.build(input(.cGrid))
        layout.blocks[0].cells[1] += 1
        XCTAssertTrue(layout.validationErrors().contains { $0.contains("different cell counts") })
    }

    func testValidatorDetectsUnassignedBoundaryFace() throws {
        var layout = try CFDMeshTopologyBuilder.build(input(.hGrid))
        layout.patches.removeLast()
        XCTAssertTrue(layout.validationErrors().contains { $0.contains("not assigned") })
    }

    func testValidatorRejectsInvalidBlockGradingAndDuplicatePatchFace() throws {
        var layout = try CFDMeshTopologyBuilder.build(input(.hGrid))
        layout.blocks[0].grading = [1, .nan]
        XCTAssertTrue(layout.validationErrors().contains { $0.contains("invalid grading") })

        layout = try CFDMeshTopologyBuilder.build(input(.hGrid))
        layout.patches[0].faces.append(layout.patches[0].faces[0])
        XCTAssertTrue(layout.validationErrors().contains { $0.contains("belongs to both") })
    }

    // MARK: Integration

    func testCaseBuilderWritesTopologyAndClampsRaisedFloor() {
        var settings = CFDAnalysisSettings.standard
        settings.meshTopology = .hGrid
        settings.cellSizeMillimetres = 10
        let sim = settings.asSimulationSettings()
        var domain = DomainCalculator.calculate(for: wing, flowDirection: .plusX, groundMode: .freeFlow)
        let builder = CaseBuilder()
        XCTAssertTrue(builder.blockMeshDictText(for: sim, domain: domain, boundingBox: wing).contains("topology: hGrid"))
        // Raised floor cuts the body: clamped body box keeps the layout valid.
        domain.minZ = wing.minZ + 1
        let clamped = builder.topologyInput(settings: sim, domain: domain, body: wing)
        XCTAssertEqual(clamped.body.minZ, domain.minZ)
        XCTAssertTrue(CFDMeshTopologyBuilder.check(clamped).isValid)
    }

    func testCartesianDictUnchangedByDefault() {
        let sim = CFDAnalysisSettings.standard.asSimulationSettings()
        let domain = DomainCalculator.calculate(for: wing, flowDirection: .plusX, groundMode: .freeFlow)
        let text = CaseBuilder().blockMeshDictText(for: sim, domain: domain, boundingBox: wing)
        XCTAssertFalse(text.contains("Kernfield mesh topology"))
        XCTAssertEqual(text.components(separatedBy: "hex (").count - 1, 1)
    }

    func testSettingsPersistTopologyAndDefaultToCartesian() throws {
        var settings = CFDAnalysisSettings.standard
        settings.meshTopology = .cGrid
        settings.evaluationBlend.isEnabled = true
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(CFDAnalysisSettings.self, from: data)
        XCTAssertEqual(decoded.meshTopology, .cGrid)
        XCTAssertTrue(decoded.evaluationBlend.isEnabled)

        let legacy = try JSONDecoder().decode(CFDAnalysisSettings.self, from: Data("{}".utf8))
        XCTAssertEqual(legacy.meshTopology, .cartesian)
        XCTAssertFalse(legacy.evaluationBlend.isEnabled)
    }

    func testCellEstimateUsesBlockLayout() throws {
        let i = input(.hGrid)
        let layout = try CFDMeshTopologyBuilder.build(i)
        let estimate = MeshCellEstimate.estimate(domain: i.domain, cellSizeMillimetres: 10, backgroundLayout: layout)
        XCTAssertEqual(estimate?.total, layout.cellCount)
        XCTAssertEqual(estimate?.blockCount, layout.blocks.count)
    }

    // MARK: UI copy / choice labels

    func testTopologyUILabelsCoverEveryCase() {
        for topology in CFDMeshTopology.allCases {
            XCTAssertFalse(topology.title.isEmpty, topology.rawValue)
            XCTAssertFalse(topology.summary.isEmpty, topology.rawValue)
            XCTAssertFalse(topology.basicDetail.isEmpty, topology.rawValue)
            XCTAssertFalse(topology.systemImage.isEmpty, topology.rawValue)
            XCTAssertFalse(topology.schematicAccessibilityLabel.isEmpty, topology.rawValue)
        }
        XCTAssertEqual(CFDMeshTopology.cartesian.systemImage, "square")
        XCTAssertEqual(CFDMeshTopology.hGrid.systemImage, "square.grid.3x3")
        XCTAssertEqual(CFDMeshTopology.cGrid.systemImage, "circle.lefthalf.filled")
    }
}
