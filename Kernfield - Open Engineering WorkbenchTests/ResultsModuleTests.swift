//
//  ResultsModuleTests.swift
//  Kernfield - Open Engineering WorkbenchTests
//

import simd
import XCTest
@testable import Kernfield___Open_Engineering_Workbench

final class ResultsModuleTests: XCTestCase {
    /// A cube with a linear field and its outer surface.
    private func dataset(_ name: String, n: Int = 5, factor: Float = 1, shift: SIMD3<Float> = .zero, shape: SIMD3<Float>? = nil) -> ResultsDataset {
        var volume = FieldVolumeTests.cube(n) { _ in 0 }
        volume = FieldVolume(points: volume.points.map { $0 + shift }, corners: volume.corners, starts: volume.starts)
        let values = volume.points.map { factor * ($0.x + 2 * $0.y - $0.z) }
        // The six sides of the cube, two triangles each.
        let c = (0..<8).map { SIMD3<Float>(Float($0 & 1), Float($0 >> 1 & 1), Float($0 >> 2)) + shift }
        let indices: [UInt32] = [0, 2, 1, 1, 2, 3, 4, 5, 6, 5, 7, 6, 0, 1, 4, 1, 5, 4, 2, 6, 3, 3, 6, 7, 0, 4, 2, 2, 4, 6, 1, 3, 5, 3, 7, 5]
        var state = ResultsState(name: "A", volumeFields: [ResultsField(id: "f", title: "f", unit: "Pa", values: values)],
                                 surfaceFields: [ResultsField(id: "f", title: "f", unit: "Pa", values: c.map { factor * ($0.x + 2 * $0.y - $0.z) })])
        if let shape {
            state.surfaceShape = c.map { _ in shape }
            state.volumeShape = volume.points.map { _ in shape }
        }
        let source = ResultsSource(kind: .fem, path: "/tmp/\(name)", name: name, modifiedAt: .now)
        return ResultsDataset(source: source, volume: volume, surface: FieldSurface(points: c, indices: indices), states: [state])
    }

    private func input(_ d: ResultsDataset) -> ResultsWorkspace.Input { (UUID(), d.source.name, 0, d) }

    func testSideBySideSharesOneScaleAndOneFrame() throws {
        let a = dataset("a"), b = dataset("b", factor: 3)
        let settings = ResultsSceneSettings(planes: [ResultsPlane(direction: .x), ResultsPlane(direction: .free, turnDegrees: 45, tiltDegrees: 30)])
        let (windows, range) = ResultsWorkspace.windows([input(a), input(b)], settings: settings, fieldID: "f", comparison: .sideBySide, sharesRange: true, fixedRange: nil)
        XCTAssertEqual(windows.count, 2)
        XCTAssertEqual(windows[0].mesh.minScalar, windows[1].mesh.minScalar)
        XCTAssertEqual(windows[0].mesh.maxScalar, windows[1].mesh.maxScalar)
        XCTAssertEqual(range.upperBound, windows[0].mesh.maxScalar)
        XCTAssertGreaterThan(range.upperBound, 6)
        XCTAssertEqual(windows[0].mesh.framingBox, windows[1].mesh.framingBox)
        XCTAssertEqual(windows[0].mesh.overlayMeshes.count, 2)
        // Each on its own, and a fixed scale.
        let own = ResultsWorkspace.windows([input(a), input(b)], settings: settings, fieldID: "f", comparison: .sideBySide, sharesRange: false, fixedRange: nil).0
        XCTAssertLessThan(own[0].mesh.maxScalar, own[1].mesh.maxScalar)
        let fixed = ResultsWorkspace.windows([input(a)], settings: settings, fieldID: "f", comparison: .sideBySide, sharesRange: true, fixedRange: -5...7).0
        XCTAssertEqual(fixed[0].mesh.minScalar, -5)
        XCTAssertEqual(fixed[0].mesh.maxScalar, 7)
    }

    func testDifferenceOfTwoMeshesOfDifferentFineness() throws {
        let a = dataset("a", n: 4), b = dataset("b", n: 7, factor: 2)
        let settings = ResultsSceneSettings(planes: [ResultsPlane(direction: .z, fraction: 0.37)])
        let windows = ResultsWorkspace.windows([input(a), input(b)], settings: settings, fieldID: "f", comparison: .difference, sharesRange: true, fixedRange: nil).0
        XCTAssertEqual(windows.count, 1)
        let slice = try XCTUnwrap(windows[0].mesh.overlayMeshes.first)
        // 2f − f = f
        for (p, v) in zip(slice.vertices, slice.scalars) { XCTAssertEqual(v, p.x + 2 * p.y - p.z, accuracy: 2e-3) }
        for (p, v) in zip(windows[0].mesh.vertices, windows[0].mesh.scalars) { XCTAssertEqual(v, p.x + 2 * p.y - p.z, accuracy: 2e-3) }
        XCTAssertEqual(windows[0].mesh.minScalar, -windows[0].mesh.maxScalar)
    }

    func testDifferenceLeavesPlacesWithoutCounterpartEmpty() throws {
        let a = dataset("a"), b = dataset("b", shift: SIMD3(0.5, 0, 0))
        let settings = ResultsSceneSettings(planes: [ResultsPlane(direction: .y)])
        let slice = try XCTUnwrap(ResultsWorkspace.windows([input(a), input(b)], settings: settings, fieldID: "f", comparison: .difference, sharesRange: true, fixedRange: nil).0[0].mesh.overlayMeshes.first)
        for (p, v) in zip(slice.vertices, slice.scalars) {
            if p.x < 0.45 { XCTAssertTrue(v.isNaN, "\(p)") } else if p.x > 0.52 { XCTAssertEqual(v, 0, accuracy: 1e-3) }
        }
    }

    func testOverlayAddsTheOtherBodies() {
        let windows = ResultsWorkspace.windows([input(dataset("a")), input(dataset("b")), input(dataset("c"))], settings: ResultsSceneSettings(),
                                               fieldID: "f", comparison: .overlay, sharesRange: true, fixedRange: nil).0
        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(windows[0].mesh.overlayMeshes.count, 2)
        XCTAssertTrue(windows[0].mesh.overlayMeshes.allSatisfy { $0.claySurface && $0.shellOpacity < 1 })
        XCTAssertNotEqual(windows[0].mesh.overlayMeshes[0].clayColor, windows[0].mesh.overlayMeshes[1].clayColor)
    }

    func testDeformationMovesSectionsWithTheBodyAndUsesOneFactor() {
        let a = dataset("a", shape: SIMD3(0.001, 0, 0)), b = dataset("b", shape: SIMD3(0.002, 0, 0))
        let settings = ResultsSceneSettings(planes: [ResultsPlane(direction: .x)])
        let windows = ResultsWorkspace.windows([input(a), input(b)], settings: settings, fieldID: "f", comparison: .sideBySide, sharesRange: true, fixedRange: nil).0
        XCTAssertEqual(windows[0].shapeScale, windows[1].shapeScale)
        XCTAssertEqual(windows[0].shapeScale * 0.002, 0.08 * 3.0.squareRoot(), accuracy: 1e-4)
        XCTAssertEqual(windows[0].mesh.overlayMeshes[0].displacements?.first?.x ?? 0, 0.001, accuracy: 1e-7)
    }

    func testProbesInsideOnTheSurfaceAndOutside() {
        let probe = ResultsProbe(dataset("a"), state: 0)
        let v = probe.values(at: [SIMD3(0.31, 0.2, 0.9), SIMD3(1.004, 0.5, 0.5), SIMD3(2, 0, 0)], fieldID: "f", onBody: false)
        XCTAssertEqual(v[0] ?? .nan, 0.31 + 0.4 - 0.9, accuracy: 1e-4)
        XCTAssertEqual(v[1] ?? .nan, 1 + 1 - 0.5, accuracy: 0.02)
        XCTAssertNil(v[2])
    }

    func testLocalExtremesFindSeparatePeaks() {
        // Two bumps of different height on a flat sheet.
        let n = 41
        var points: [SIMD3<Float>] = [], indices: [UInt32] = []
        for y in 0..<n { for x in 0..<n { points.append(SIMD3(Float(x), Float(y), 0) / 40) } }
        for y in 0..<(n - 1) { for x in 0..<(n - 1) { let a = UInt32(x + n * y); indices += [a, a + 1, a + UInt32(n), a + 1, a + UInt32(n) + 1, a + UInt32(n)] } }
        let values = points.map { p in 3 * exp(-80 * simd_length_squared(p - SIMD3(0.25, 0.25, 0))) + 2 * exp(-80 * simd_length_squared(p - SIMD3(0.75, 0.75, 0))) }
        let drawing = ResultsScene.Drawing(sheets: [.init(points: points, indices: indices, values: values)])
        let peaks = ResultsScene.extremes(drawing, count: 2, bodyIsColoured: false).filter { $0.kind == .max }
        XCTAssertEqual(peaks.map(\.value), [3, 2])
        XCTAssertEqual(peaks[1].position, SIMD3(0.75, 0.75, 0))
    }

    func testPlanePassesThroughAPickedPoint() {
        var plane = ResultsPlane(direction: .free, turnDegrees: 20, tiltDegrees: -35)
        let low = SIMD3<Float>(-1, 0, 2), high = SIMD3<Float>(4, 1, 3), point = SIMD3<Float>(2, 0.4, 2.7)
        plane.pass(through: point, low: low, high: high)
        XCTAssertEqual(plane.offset(low: low, high: high), simd_dot(point, plane.normal), accuracy: 1e-4)
    }

    func testVortexFieldsOfASolidRotation() {
        let volume = FieldVolumeTests.cube(6) { _ in 0 }
        let omega: Float = 7
        var state = ResultsState(name: "Flow")
        state.volumeFields = [ResultsField(id: "Ux", title: "", unit: "", values: volume.points.map { -omega * $0.y }),
                              ResultsField(id: "Uy", title: "", unit: "", values: volume.points.map { omega * $0.x }),
                              ResultsField(id: "Uz", title: "", unit: "", values: volume.points.map { _ in 0 })]
        var d = ResultsDataset(source: ResultsSource(kind: .cfd, path: "", name: "", modifiedAt: .now), volume: volume, surface: FieldSurface(points: [], indices: []), states: [state])
        d.addVortexFields()
        let q = d.states[0].volumeFields.first { $0.id == "Q" }, w = d.states[0].volumeFields.first { $0.id == "vorticity" }
        for v in q?.values ?? [0] { XCTAssertEqual(v, omega * omega, accuracy: 0.01) }
        for v in w?.values ?? [0] { XCTAssertEqual(v, 2 * omega, accuracy: 0.002) }
    }

    func testPrincipalStressesInClosedForm() {
        for s in [FEMStress(xx: 3, yy: -1, zz: 2, xy: 0.5, yz: -2, zx: 1), FEMStress(xx: 5, yy: 5, zz: 5), FEMStress(xx: 4), FEMStress(xy: 2)] {
            XCTAssertLessThan(simd_length(s.principalFast - s.principal), 1e-6)
        }
    }

    // MARK: Figures

    private let figure = PlotFigure(title: "p < 1 & \"x\"", xLabel: "Distance [mm]", yLabel: "Cp [–]", series: [
        .init(name: "Run 1", points: (0..<50).map { SIMD2(Double($0), sin(Double($0) / 8)) }),
        .init(name: "Run 2", points: (0..<50).map { SIMD2(Double($0), $0 == 20 ? .nan : cos(Double($0) / 8)) })])

    func testSVGIsWellFormedAndBreaksAtGaps() throws {
        let svg = figure.svg()
        XCTAssertTrue(XMLParser(data: Data(svg.utf8)).parse())
        let blue = PlotFigure.colors[0], orange = PlotFigure.colors[1]
        // One curve and one legend line; the curve with a gap has two parts.
        XCTAssertEqual(svg.components(separatedBy: "stroke=\"\(blue)\"").count - 1, 2)
        XCTAssertEqual(svg.components(separatedBy: "stroke=\"\(orange)\"").count - 1, 3)
        XCTAssertFalse(svg.contains("nan"))
        XCTAssertTrue(XMLParser(data: Data(PlotFigure(title: "Bars", xLabel: "N", yLabel: "", bars: [.init(name: "Front wing", value: -120), .init(name: "Body", value: 30)]).svg().utf8)).parse())
    }

    func testPDFIsOneVectorPage() throws {
        let data = figure.pdf()
        let document = try XCTUnwrap(CGPDFDocument(try XCTUnwrap(CGDataProvider(data: data as CFData))))
        XCTAssertEqual(document.numberOfPages, 1)
        XCTAssertNil(String(decoding: data, as: UTF8.self).range(of: "/Subtype /Image"))
    }

    func testTicksAreRound() {
        XCTAssertEqual(PlotFigure.ticks(0, 10, count: 5), [0, 2, 4, 6, 8, 10])
        XCTAssertEqual(PlotFigure.label(0.25, step: 0.25), "0.25")
        XCTAssertEqual(PlotFigure.label(0.5, step: 0.5), "0.5")
        XCTAssertEqual(PlotFigure.label(40, step: 20), "40")
        XCTAssertEqual(PlotFigure.label(0.30000000000000004, step: 0.1), "0.3")
    }
}
